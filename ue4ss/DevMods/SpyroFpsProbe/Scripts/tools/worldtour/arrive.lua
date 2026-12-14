-- Getting onto a stop: into its game and its level, out of whatever conversation the last stop left
-- open, and teleported onto the spot facing the character it was recorded in front of. play.lua takes
-- it from there ("settle").
--
-- Phases: "travel" (a level load, tools/quicksave.lua's BP_LoadIntoLevel), "switch" (into another game),
-- "grace" (the level settling after either) and "clearing" (a conversation being pressed through before
-- the teleport).
--
-- Travelling live from LS135 into LS201 sets the game index, streams the level in and then leaves Spyro
-- falling in a black void, because the checkpoint it starts at belongs to the game he was in. So a run
-- that reaches another game's stops leaves the level to the title and comes back in through the game
-- select (switchGame, lib/gameswap.lua), and travels on from wherever that lands him.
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
arrive.LOCKED_STOPS = 2    -- stops in a row that could not move (or a failed check, play.lua) before
                           -- the level is loaded again
local MAX_RELOADS = 2      -- but no more than this per level: past that the spots are the problem

-- Lets go of the stop's character and of the cinematics listed for this level before the level goes
-- away: reloading destroys everything in it, and a held reference to an actor that is being torn down is
-- a pointer into freed memory.
local function letGo(run)
    anim.release(run.targetHeld)
    drive.thaw(run.frozen)
    run.targetHeld, run.targetOrigin, run.target, run.frozen = nil, nil, nil, nil
    igc.forget()
end

-- Loads the level he is in again, which closes whatever had hold of him and always hands the controller
-- back to Spyro. False when the load could not be started.
local function reload(run, pawn, level)
    letGo(run)
    if not quicksave.travel(pawn, level) then return false end
    run.phase = "travel"
    return true
end

-- Into another game (Spyro 1, 2 or 3) the way a player does it: quit to the title and pick the game on
-- the game select (lib/gameswap.lua). Travelling straight into another game's level sets the index but
-- starts him at a checkpoint of the game he was in, falling through a black void, and "start game" on
-- its own -- what this used to call -- does nothing at all from inside a level, which cost a tour every
-- stop of the game it was trying to reach on 2026-11-04.
local function switchGame(game)
    gameswap.begin(game)
    return true
end

-- "refresh": waiting for the sublevel reload asked for below, and a moment more for what it spawned.
local REFRESH_SETTLE = 1.0
function arrive.refresh(run, pawn, pc, cmc)
    if quicksave.reloading() then
        run.refreshAt = os.clock()
        return
    end
    if os.clock() - run.refreshAt < REFRESH_SETTLE then return end
    arrive.start(run, pawn, pc, cmc)
end

-- Starts the current step's stop: whichever of the phases above it needs first, or straight onto the
-- spot when he is already in its level with nothing running.
function arrive.start(run, pawn, pc, cmc)
    local entry = run.step and run.step.entry
    if not entry then return end
    local stop = entry.stop
    if run.skipLevel == stop.level then
        run.phase = "next"
        return
    end
    run.skipLevel = nil
    -- Out of a subworld (play.lua sets forceReload): the level is loaded again, whatever the reload
    -- count. A next stop in another level gets that from the travel below anyway.
    if run.forceReload then
        run.forceReload = nil
        if levels.current(pawn) == stop.level and reload(run, pawn, stop.level) then return end
    end
    -- Several stops in a row that could not move: load the level again, which closes whatever had hold
    -- of him. Travelling to the level he is already in is the cheapest reset available.
    -- but only so many times in one level. A stop teleported hard against a wall never moves from its
    -- first frame, which looks exactly like being held, and reloading does not help it: LS321 spent 13
    -- reloads on an ice wall, a coal pit and a boxing arena. Two is enough to clear a conversation that
    -- really is stuck; past that the level is telling us the spots are the problem, not the game.
    if run.reloadLevel ~= stop.level then
        run.reloadLevel, run.reloads, run.reloadsNoted = stop.level, 0, nil
    end
    local locked = (run.lockedStops or 0) >= arrive.LOCKED_STOPS
    if locked and run.reloads >= MAX_RELOADS then
        -- Out of reloads and still held. Carrying on used to mean playing the rest of the level with
        -- the input gone: every remaining stop waited out a conversation that never ended (25 s each)
        -- and then wrote a standstill into the CSV, which is not a framerate measurement and reads
        -- like one. An LS101 run lost eight and a half minutes and two whole passes that way on
        -- 2026-11-04, after Marco the Balloonist. The level is given up on instead -- its remaining
        -- stops are retired in one pass (worldtour.lua's givenUp) -- and the log says so, so it can be
        -- come back to rather than silently believed.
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
    -- Another game: out to the title and back in through the game select (switchGame), then the travel
    -- below from whatever level that lands him in.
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
    -- A flame or a charge that landed has killed or scattered what it hit, and the level keeps it that
    -- way: the next pass would find that character gone and be sent at the next nearest of its kind,
    -- somewhere else, which is a different stop under the same number (Zephyr, 2026-11-14: the parrot
    -- was hit in pass 1 and never again). So before the next stop aimed at a character the level's
    -- gameplay sublevels are streamed out and in (quicksave's L, about a second), which puts every
    -- enemy back, and each pass meets the level as the first one did.
    if run.dirty and scripts.approach(stop.script) then
        run.dirty = nil
        letGo(run)
        quicksave.request("reload")
        run.phase, run.refreshAt = "refresh", os.clock()
        log("autotest: putting %s's enemies back before stop %d", stop.level, entry.id)
        return
    end
    -- Kill mode's hunt marker (kill.lua): now that the level is loaded and its enemies are back, add a
    -- stop for every living class the route has none for, and go on to the first of them.
    if stop.hunt then
        kill.expand(run, pawn, levels, drive)
        run.phase = "next"
        return
    end
    -- Never teleport out of a conversation. A cinematic holds the camera and the input, and it keeps
    -- holding them wherever he is put next, so the stop after this one is lost as well -- which is how
    -- one NPC used to cost a whole run. Finish it first and only then move him.
    if igc.active(stop.level) then
        local now = os.clock()
        if not run.clearing then
            run.clearing, run.nextClear = now + CLEAR_SECONDS, 0
            log("autotest: a conversation is still running; finishing it before the teleport")
        end
        -- Continue is pressed on its text box until it closes by itself (lib/dialogue.lua spaces the
        -- presses out); a cutscene with no text box is left to end on its own.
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

-- "travel": true while the load is still going. Arriving goes on to "grace" in the same frame; a level
-- that never arrives is given up on, with the rest of its stops.
function arrive.travel(run, pawn)
    if quicksave.travelling() then return true end
    local level = run.step.entry.stop.level
    if levels.current(pawn) ~= level then
        -- A level that can't be travelled to can't be travelled to for any of its stops, and each
        -- attempt costs the whole travel timeout. Give up on the level, not on one stop at a time:
        -- LS201 cost 90 s a stop for every stop in it before this.
        run.skipLevel = level
        log("autotest: %s skipped, never arrived (the rest of the level too)", level)
        run.phase = "next"
    else
        run.phase, run.grace = "grace", TRAVEL_GRACE
    end
    return false
end

-- "switch": waiting for lib/gameswap.lua to take him out to the title and back in through the game
-- select. It runs from main.lua, before the pawn checks, because most of a swap has no pawn at all --
-- so this only reads the result. A swap that fails costs this game's stops, not the run.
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

-- "grace": the level has arrived, but give it a moment before anything is teleported.
function arrive.grace(run, pawn, pc, cmc, r)
    run.grace = run.grace - r.dt
    if run.grace <= 0 then arrive.start(run, pawn, pc, cmc) end
end

return arrive
