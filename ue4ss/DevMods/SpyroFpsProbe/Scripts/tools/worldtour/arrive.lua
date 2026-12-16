-- Getting onto a stop. Phases: "travel" (a level load), "switch" (another game), "grace" (the level settling), "refresh" (its
-- enemies put back) and "clearing" (a conversation pressed through); play.lua takes it from there ("settle").
local anim = require("lib.anim")
local igc = require("lib.igc")
local levels = require("lib.levels")
local log = require("lib.log")
local subworld = require("lib.subworld")
local gameswap = require("lib.gameswap")
local quicksave = require("tools.quicksave")
local routes = require("tools.routes")
local drive = require("tools.worldtour.drive")
local scripts = require("tools.worldtour.scripts")
local kill = require("tools.worldtour.kill")

local arrive = {}

local TRAVEL_GRACE = 5     -- seconds after a travel arrives before the teleport (the level is still settling)
local SWITCH_TIMEOUT = 300 -- seconds for the swap to land him in the next game before its stops are skipped
local CLEAR_SECONDS = 30.0 -- waiting for a conversation to be pressed through before a teleport
local CLEAR_RETRY = 0.1    -- seconds between checks (lib/dialogue.lua spaces the presses itself)
arrive.LOCKED_STOPS = 2 -- stops in a row that could not move before the level is loaded again
local MAX_RELOADS = 2 -- per level: past that the spots are the problem

-- Before the level goes away: a held reference to a destroyed actor points into freed memory.
local function letGo(run)
    anim.release(run.targetHeld)
    drive.thaw(run.frozen)
    run.targetHeld, run.targetOrigin, run.target, run.frozen = nil, nil, nil, nil
    igc.forget()
end

-- False when the load could not be started.
local function reload(run, pawn, level)
    letGo(run)
    if not quicksave.travel(pawn, level) then return false end
    run.phase = "travel"
    return true
end

-- Travelling straight into another game's level drops him into a void; only the title's game select works.
local function switchGame(game)
    gameswap.begin(game)
    return true
end

-- Seconds after the sublevel reload, for what it spawns.
local REFRESH_SETTLE = 1.0
function arrive.refresh(run, pawn, pc, cmc)
    if quicksave.reloading() then
        run.refreshAt = os.clock()
        return
    end
    if os.clock() - run.refreshAt < REFRESH_SETTLE then return end
    arrive.start(run, pawn, pc, cmc)
end

-- Starts whichever phase the current step's stop needs first, or puts him on the spot.
function arrive.start(run, pawn, pc, cmc)
    local entry = run.step and run.step.entry
    if not entry then return end
    local stop = entry.stop
    if run.skipLevel == stop.level then
        run.phase = "next"
        return
    end
    run.skipLevel = nil
    -- Out of a subworld.
    if run.forceReload then
        run.forceReload = nil
        if levels.current(pawn) == stop.level and reload(run, pawn, stop.level) then return end
    end
    if run.reloadLevel ~= stop.level then
        run.reloadLevel, run.reloads, run.reloadsNoted = stop.level, 0, nil
    end
    local locked = (run.lockedStops or 0) >= arrive.LOCKED_STOPS
    if locked and run.reloads >= MAX_RELOADS then
        run.lockedStops = 0
        if not run.reloadsNoted then
            run.reloadsNoted = true
            log("autotest: %s is still holding the input after %d reloads; giving up on the level "
                .. "rather than playing it with nothing moving", stop.level, MAX_RELOADS)
        end
        run.skipLevel = stop.level
        run.phase = "next" -- arrive.start owes its caller a phase; worldtour.nextStop retires the rest
        return
    elseif locked then
        run.lockedStops, run.reloads = 0, run.reloads + 1
        log("autotest: %d stops in a row could not move, loading %s again to clear it (%d of %d)",
            arrive.LOCKED_STOPS, stop.level, run.reloads, MAX_RELOADS)
        if reload(run, pawn, stop.level) then return end
    end
    local want = tonumber(stop.level:match("^LS(%d)"))
    local have = tonumber(tostring(levels.current(pawn)):match("^LS(%d)"))
    if want and have and want ~= have then
        if run.skipGame == want then
            run.phase = "next"
            return
        end
        letGo(run)
        switchGame(want)
        run.phase, run.switchTo, run.switchStarted = "switch", want, os.clock()
        return
    end
    if levels.current(pawn) ~= stop.level then
        letGo(run)
        if not quicksave.travel(pawn, stop.level) then
            run.skipLevel = stop.level
            log("autotest: %s skipped, travel failed (the rest of the level too)", stop.level)
            run.phase = "next"
            return
        end
        run.phase = "travel"
        return
    end
    -- A hit killed or scattered characters: put them back, or the next pass meets a different level.
    if run.dirty and scripts.approach(stop.script) then
        run.dirty = nil
        letGo(run)
        quicksave.request("reload")
        run.phase, run.refreshAt = "refresh", os.clock()
        log("autotest: putting %s's enemies back before stop %d", stop.level, entry.id)
        return
    end
    if stop.hunt then
        kill.expand(run, pawn, levels, drive)
        run.phase = "next"
        return
    end
    -- A teleport out of a conversation takes its camera and input lock along to the next stop.
    if igc.active(stop.level) then
        local now = os.clock()
        if not run.clearing then
            run.clearing, run.nextClear = now + CLEAR_SECONDS, 0
            log("autotest: a conversation is still running; finishing it before the teleport")
        end
        if now >= run.nextClear then
            run.nextClear = now + CLEAR_RETRY
            igc.close(pc, pawn, stop.level)
        end
        if now < run.clearing then
            run.phase = "clearing"
            return
        end
        log("autotest: the conversation would not finish in %.0f s; teleporting anyway", CLEAR_SECONDS)
    end
    run.clearing, run.nextClear = nil, nil
    local _, origin = levels.current(pawn)
    local x, y = routes.place(stop, origin)
    drive.thaw(run.frozen)
    local bystanders
    run.target, bystanders = drive.findTarget(pawn, stop, x, y)
    run.frozen = scripts.approach(stop.script) and run.target and drive.freeze(bystanders) or nil
    local ok, why, spot = drive.place(pawn, pc, cmc, stop, drive.yawTo(run.target, x, y))
    if not ok then
        log("autotest: %s stop %d skipped, can't place it (%s)", stop.level, entry.id, tostring(why))
        run.phase = "next"
        return
    end
    run.phase, run.settled, run.elapsed, run.samples, run.nextSample = "settle", 0, 0, 0, 0
    run.approached = nil -- play.lua walks him up to the target once per stop
    run.arrived, run.everMoved, run.talking = nil, nil, nil
    run.character, run.inSubworld = subworld.character(pawn), nil
    run.spot = spot
end

-- True while the load is still going.
function arrive.travel(run, pawn)
    if quicksave.travelling() then return true end
    local level = run.step.entry.stop.level
    if levels.current(pawn) ~= level then
        run.skipLevel = level
        log("autotest: %s skipped, never arrived (the rest of the level too)", level)
        run.phase = "next"
    else
        run.phase, run.grace = "grace", TRAVEL_GRACE
    end
    return false
end

-- main.lua runs the swap itself: most of it has no pawn.
function arrive.switch(run, pawn)
    local outcome = gameswap.finished()
    if not outcome then
        if os.clock() - run.switchStarted > SWITCH_TIMEOUT then
            log("autotest: the swap to Spyro %d is still going after %.0f s; skipping its stops",
                run.switchTo, SWITCH_TIMEOUT)
            run.skipGame, run.phase = run.switchTo, "next"
        end
        return
    end
    if outcome == "done" then
        log("autotest: in Spyro %d (%s) after %.0f s",
            run.switchTo, tostring(levels.current(pawn)), os.clock() - run.switchStarted)
        run.phase, run.grace = "grace", TRAVEL_GRACE
    else
        log("autotest: never got into Spyro %d (%s); skipping its stops", run.switchTo, outcome)
        run.skipGame, run.phase = run.switchTo, "next"
    end
end

function arrive.grace(run, pawn, pc, cmc, r)
    run.grace = run.grace - r.dt
    if run.grace <= 0 then arrive.start(run, pawn, pc, cmc) end
end

return arrive
