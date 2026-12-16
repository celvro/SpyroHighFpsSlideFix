-- Usage: a scansweep.txt in the mod folder travels to every level of one game and scans each (tools/scan.lua) into routes.txt;
-- copy the stops into the repo with tools\Sync-Routes.ps1. A run covers the game Spyro is in: for another, put "LS201 1 0"
-- (level, game index, save slot) in resume.txt and run tools\Restart-Game.ps1. Options, one per line or space separated:
--   restart     start from the first level instead of resuming the progress file
--   game=2      only that game's levels (1 = LS1xx, 2 = LS2xx, 3 = LS3xx)
--   level=LS205 only these levels (a comma list is allowed)
--   new         skip levels that already have stops in routes.txt
--   all         include the flight levels and speedways (SKIP)
--   settle=8    seconds in the level before it is scanned
--   range=60000 how far from the checkpoint characters are taken from (under 150000: levels sit on a 300000 grid)
--   switch      try "start game" to reach another game's levels
-- scansweep.stop stops a run; scansweep_progress.txt resumes one with the same options; scansweep_<stamp>.txt has a line per level.
local igc = require("lib.igc")
local levels = require("lib.levels")
local log = require("lib.log")
local paths = require("lib.paths")
local quicksave = require("tools.quicksave")
local routes = require("tools.routes")
local scan = require("tools.scan")
local util = require("lib.util")

local scansweep = {}

local TRIGGER = paths.modDir .. "\\scansweep.txt"
local STOP = paths.modDir .. "\\scansweep.stop"
local PROGRESS = paths.modDir .. "\\scansweep_progress.txt"
local REPORT = string.format("%s\\scansweep_%s.txt", paths.modDir, paths.stamp)

local SETTLE = 8.0          -- seconds in the level before the scan: its characters are still spawning
local SWITCH_TIMEOUT = 180  -- seconds for "start game" to land in the next game before its levels are skipped
local CLEAR_SECONDS = 30.0  -- waiting for an intro cutscene to be pressed through before the scan
local CLEAR_RETRY = 0.1     -- seconds between presses (lib/dialogue.lua spaces its own out)

-- Flight levels and speedways: nothing walks there, a travel never counts as arrived, and a crash screen stops the run.
local SKIP = { LS105 = true, LS111 = true, LS117 = true, LS123 = true, LS129 = true,
               LS209 = true, LS220 = true, LS221 = true, LS228 = true,
               LS307 = true, LS316 = true, LS325 = true, LS334 = true }

local run = nil      -- the run in progress: levels, index, phase, options, counts
local nextPoll = 0
local warnedTouring = false -- the "a tour is running" note, said once rather than every frame

local function readOptions()
    local file = io.open(TRIGGER, "r")
    if not file then return nil end
    local text = util.stripBom(file:read("a") or "")
    file:close()
    os.remove(TRIGGER)
    local options = {}
    for word in text:gmatch("%S+") do
        local key, value = word:match("^(%w+)=(.*)$")
        if key then options[key] = value else options[word] = true end
    end
    return options
end

local function poll()
    if os.clock() < nextPoll then return end
    nextPoll = os.clock() + 1
    if run then
        local file = io.open(STOP, "r")
        if file then
            file:close()
            os.remove(STOP)
            run.stopping = true
        end
        return
    end
    local options = readOptions()
    if options then run = { options = options, phase = "begin" } end
end

-- The progress index counts this run's levels, so it only holds for a run with the same filters.
local function signature(options)
    return string.format("game=%s level=%s all=%s new=%s",
        tostring(options.game), tostring(options.level),
        tostring(options.all or false), tostring(options.new or false))
end

local function saveIndex(index)
    local file = io.open(PROGRESS, "w")
    if not file then return end
    file:write(tostring(index), "\n", run.signature or "", "\n")
    file:close()
end

local function savedIndex(sig)
    local file = io.open(PROGRESS, "r")
    if not file then return nil end
    local index = tonumber(file:read("l") or "")
    local saved = file:read("l")
    file:close()
    if not index then return nil end
    if (saved or "") ~= sig then
        log("scansweep: %s is for a run with other options (%s); starting from the first level",
            PROGRESS, saved or "none recorded")
        return nil
    end
    return index
end

local function report(line)
    local file = io.open(REPORT, "a")
    if not file then return end
    file:write(line, "\n")
    file:close()
end

-- In the game's own table's order.
local function levelList(options)
    local names = quicksave.levelNames()
    if not names or #names == 0 then
        log("scansweep: the level table could not be read; using the fixed list")
        names = levels.fixedNames()
    end
    if not names or #names == 0 then return nil end
    local only = nil
    if options.level then
        only = {}
        for name in tostring(options.level):gmatch("[^,]+") do only[(name:gsub("%s", ""))] = true end
    end
    local game = tonumber(options.game)
    local picked = {}
    for _, name in ipairs(names) do
        local levelGame = tonumber(tostring(name):match("^LS(%d)"))
        local wanted = levelGame ~= nil
            and (not only or only[name])
            and (not game or game == levelGame)
            and (options.all or only or not SKIP[name])
        if wanted then picked[#picked + 1] = name end
    end
    return picked
end

local function coveredLevels()
    local covered = {}
    for _, level in ipairs(routes.levelNames()) do covered[level] = true end
    return covered
end

local function finish(why)
    local elapsed = os.clock() - (run.started or os.clock())
    log("scansweep: %s after %d of %d level(s) in %.0f min: %d stops written, %d level(s) skipped",
        why, run.done or 0, #(run.levels or {}), elapsed / 60, run.written or 0, run.skipped or 0)
    report(string.format("# %s: %d level(s) scanned, %d stops, %d skipped",
        why, run.done or 0, run.written or 0, run.skipped or 0))
    run = nil
end

local function wait(seconds, after)
    run.phase, run.waiting, run.waitFor = "wait", seconds, after
end

local startLevel, scanLevel

-- The progress first: a crash between levels resumes on this one.
local function nextLevel(pawn, pc)
    run.index = run.index + 1
    saveIndex(run.index)
    if run.stopping then
        finish("stopped")
        return
    end
    startLevel(pawn, pc)
end

local function skip(pawn, pc, level, why)
    run.skipped = (run.skipped or 0) + 1
    log("scansweep: %s skipped, %s", level, why)
    report(string.format("%s|skipped|%s", level, why))
    nextLevel(pawn, pc)
end

-- Called again after each step; works out what is left from where Spyro is.
startLevel = function(pawn, pc)
    local level = run.levels[run.index]
    if not level then
        finish("every level done")
        return
    end
    if run.options.new and run.covered[level] then
        run.skipped = (run.skipped or 0) + 1
        log("scansweep: %s already has stops (new)", level)
        nextLevel(pawn, pc)
        return
    end
    local want = tonumber(level:match("^LS(%d)"))
    local have = tonumber(tostring(levels.current(pawn)):match("^LS(%d)"))
    if want and have and want ~= have then
        if run.skipGame == want then
            skip(pawn, pc, level, string.format("Spyro %d could not be reached", want))
            return
        end
        -- "start game" does nothing from inside a level; "switch" tries it anyway.
        if not run.options.switch then
            run.skipGame = want
            skip(pawn, pc, level, string.format(
                "Spyro %d needs its own run: close the game, put \"%s %d 0\" in resume.txt, "
                .. "restart and sweep with game=%d", want, level, want - 1, want))
            return
        end
        igc.forget()
        if quicksave.startGame(pawn, want) then
            run.phase, run.switchTo, run.switchStarted = "switch", want, os.clock()
        else
            run.skipGame = want
            skip(pawn, pc, level, string.format("start game(Spyro %d) failed", want))
        end
        return
    end
    if levels.current(pawn) ~= level then
        igc.forget()
        if not quicksave.travel(pawn, level) then
            skip(pawn, pc, level, "travel could not be started")
            return
        end
        run.phase = "travel"
        return
    end
    wait(run.settle, "scan")
end

scanLevel = function(pawn, pc)
    local level = run.levels[run.index]
    if igc.active(level) then
        local now = os.clock()
        if not run.clearing then
            run.clearing, run.nextClear = now + CLEAR_SECONDS, 0
            log("scansweep: %s is still playing a cutscene; pressing it through before the scan", level)
        end
        if now >= run.nextClear then
            run.nextClear = now + CLEAR_RETRY
            igc.close(pc, pawn, level)
        end
        if now < run.clearing then
            run.phase = "clearing"
            return
        end
        log("scansweep: the cutscene would not finish in %.0f s; scanning anyway", CLEAR_SECONDS)
    end
    run.clearing, run.nextClear = nil, nil
    local found, written = scan.recordNow(pawn, pc, run.range)
    if not found then
        skip(pawn, pc, level, "the scan could not run here")
        return
    end
    run.done = (run.done or 0) + 1
    run.written = (run.written or 0) + (written or 0)
    log("scansweep: %s done (%d of %d): %d character(s), %d new stop(s); %d stops so far",
        level, run.index, #run.levels, found, written or 0, run.written)
    report(string.format("%s|scanned|%d characters|%d stops", level, found, written or 0))
    nextLevel(pawn, pc)
end

local function begin(pawn, pc)
    local options = run.options
    local list = levelList(options)
    if not list then
        log("scansweep: the level table could not be read (travel to a level once first)")
        run = nil
        return
    end
    if #list == 0 then
        log("scansweep: no levels match those options")
        run = nil
        return
    end
    run.signature = signature(options)
    local index = options.restart and 1 or math.max(savedIndex(run.signature) or 1, 1)
    if index > #list then index = 1 end
    run.levels, run.index = list, index
    run.settle = tonumber(options.settle) or SETTLE
    run.range = tonumber(options.range) or scan.RANGE
    run.covered = coveredLevels()
    run.started, run.done, run.written, run.skipped = os.clock(), 0, 0, 0
    if options.restart then saveIndex(index) end
    log("scansweep: %d level(s), starting at %d (%s); %.0f s settle, %.0f range; stops go to routes.txt",
        #list, index, list[index], run.settle, run.range)
    report(string.format("# scansweep %s: %d level(s) from %s, settle %.0f, range %.0f",
        paths.stamp, #list, list[index], run.settle, run.range))
    startLevel(pawn, pc)
end

-- `touring`: the world tour is running; both travel Spyro, so they never run at once.
function scansweep.update(pawn, pc, r, touring)
    poll()
    if not run then
        if touring and not warnedTouring then
            warnedTouring = true
            log("scansweep: a world tour is running; stop it before starting a sweep (both travel Spyro)")
        end
        return
    end
    if touring then
        log("scansweep: a world tour started; stopping this sweep so the two do not fight over travel")
        finish("stopped for a world tour")
        return
    end
    local phase = run.phase
    -- Mid-travel a stop waits for the arrival, or the run's idea of where Spyro is falls behind the game's.
    if run.stopping and phase ~= "begin" and phase ~= "travel" and phase ~= "switch" then
        finish("stopped")
        return
    end
    local ok, err = pcall(function()
        if phase == "begin" then
            begin(pawn, pc)
        elseif phase == "travel" then
            if quicksave.travelling() then return end
            local level = run.levels[run.index]
            if levels.current(pawn) ~= level then
                skip(pawn, pc, level, "never arrived")
            else
                wait(run.settle, "scan")
            end
        elseif phase == "switch" then
            local here = tostring(levels.current(pawn))
            if here:match("^LS" .. run.switchTo) then
                log("scansweep: in Spyro %d (%s) after %.0f s", run.switchTo, here, os.clock() - run.switchStarted)
                wait(run.settle, "start")
            elseif os.clock() - run.switchStarted > SWITCH_TIMEOUT then
                run.skipGame = run.switchTo
                skip(pawn, pc, run.levels[run.index],
                    string.format("never got into Spyro %d (still in %s)", run.switchTo, here))
            end
        elseif phase == "wait" then
            run.waiting = run.waiting - (r.dt or 0)
            if run.waiting <= 0 then
                if run.waitFor == "start" then startLevel(pawn, pc) else scanLevel(pawn, pc) end
            end
        elseif phase == "clearing" then
            scanLevel(pawn, pc)
        end
    end)
    if not ok then
        log("scansweep error: %s", tostring(err))
        if run then finish("gave up after an error") end
    end
end

function scansweep.running()
    return run ~= nil
end

return scansweep
