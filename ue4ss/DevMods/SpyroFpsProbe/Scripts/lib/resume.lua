-- Getting back into the game by itself after a restart, so a long test run can be driven from outside
-- the game (tools/Restart-Game.ps1 kills it, arms the resume and starts it again).
--
-- The game only writes its own save at an autosave or when it is quit from the menus, so closing it with
-- Alt+F4 (or killing the process) loses which level was loaded. This keeps its own note instead:
-- resume.txt in this mod folder, rewritten every WRITE_INTERVAL seconds with the level, the game index
-- and the save slot the player is in.
--
-- If resume.go exists at startup, the probe drives the title screen itself: it waits for the menu, picks
-- Continue and then the game (lib/frontend.lua; "start game" directly only if the menu never gets
-- there), waits for a pawn, then travels to the noted level. resume.go is deleted as soon as the resume
-- starts, so a crash in the middle doesn't loop.
--
--   "resume" lines  what was noted, and each step of getting back in (or why it gave up)
local UEHelpers = require("UEHelpers")
local controller = require("lib.controller")
local frontend = require("lib.frontend")
local levels = require("lib.levels")
local log = require("lib.log")
local paths = require("lib.paths")
local quicksave = require("tools.quicksave")

local resume = {}

local NOTE = paths.modDir .. "\\resume.txt"
local FLAG = paths.modDir .. "\\resume.go"
local WRITE_INTERVAL = 5 -- seconds between notes
-- The menu is pressed through as soon as each screen says it is ready (UI_Title's and UI_Main's own
-- `active` flag, lib/frontend.lua), checked every MENU_POLL seconds. This used to wait a fixed 8 s at the
-- title first, which was most of the menu's time on every restart (docs/gametest.md, "Where a test's
-- time goes"). FindAllOf walks the object array, so the checks are spaced out, but only while the menu is up.
local MENU_POLL = 0.1
local MENU_PICK_TIMEOUT = 30 -- seconds of menu before falling back to calling "start game" directly
local LOAD_NOTE_EVERY = 5    -- seconds between "still loading" lines while the level loads
local TITLE_STREAM_WAIT = 5  -- seconds Continue waits for the front-end world's sublevels after the title is up
local TIMEOUT = 300      -- seconds before the whole resume gives up
local CLOSE_TRIES = 20   -- checks that the menu has gone from over the loaded level, 0.5 s apart

local nextWrite = 0
local state = nil -- { level, game, slot, phase, started } while resuming
local checked = false

-- Loading faster while nobody plays: the engine spends at most a few ms a frame finishing async-loaded
-- packages and adding streamed actors (s.AsyncLoadingTimeLimit, engine default 5; Falcon's DefaultEngine.ini
-- sets s.LevelStreamingActorsUpdateTimeLimit 15 and s.PriorityAsyncLoadingExtraTime 5). Between the game
-- pick and Spyro standing in the level there is nothing to keep smooth, so the budgets are raised for that
-- stretch and put back to what they were when he is there (or the resume gives up). Experiment 2026-12-13
-- (docs/restart-loop.md): whether Spyro 2's ~25-31 s load is bound by these budgets.
local LOAD_BUDGETS = {
    -- name, raised value, the value to put back when it cannot be read (engine default, DefaultEngine.ini)
    { "s.AsyncLoadingTimeLimit", 200, 5 },
    { "s.LevelStreamingActorsUpdateTimeLimit", 200, 15 },
    { "s.PriorityAsyncLoadingExtraTime", 200, 5 },
}
local savedBudgets = nil

local function console(pc, line)
    pcall(function() UEHelpers.GetKismetSystemLibrary():ExecuteConsoleCommand(pc, line, pc) end)
end

local function boostLoading(pc)
    if savedBudgets or not pc:IsValid() then return end
    savedBudgets = {}
    local ksl = UEHelpers.GetKismetSystemLibrary()
    for _, b in ipairs(LOAD_BUDGETS) do
        local ok, value = pcall(function() return ksl:GetConsoleVariableFloatValue(b[1]) end)
        savedBudgets[#savedBudgets + 1] = { b[1], ok and type(value) == "number" and value or b[3], read = ok and type(value) == "number" }
        console(pc, string.format("%s %g", b[1], b[2]))
    end
    local was = {}
    for _, s in ipairs(savedBudgets) do was[#was + 1] = string.format("%s %s%s", s[1], tostring(s[2]), s.read and "" or " (unreadable: config value)") end
    log("resume: loading budgets raised to 200 ms (were %s)", table.concat(was, ", "))
end

local function restoreLoading(pc)
    if not savedBudgets then return end
    for _, s in ipairs(savedBudgets) do
        if s[2] then console(pc, string.format("%s %g", s[1], s[2])) end
    end
    savedBudgets = nil
    log("resume: loading budgets put back")
end

local function statics()
    return StaticFindObject("/Script/Falcon.Default__FalconGameplayStatics")
end

local function readNote()
    local file = io.open(NOTE, "r")
    if not file then return nil end
    local line = file:read("l") or ""
    file:close()
    -- A note written by hand rather than by writeNote can carry a UTF-8 BOM (PowerShell's -Encoding utf8
    -- writes one), and "\239\187\191LS301" is not a level name: the resume then gets as far as starting
    -- the game, fails the travel, and leaves the title screen sitting over the level it did load.
    line = line:gsub("^\239\187\191", "")
    local level, game, slot = line:match("^(%S+)%s+(%-?%d+)%s+(%-?%d+)")
    if not level then return nil end
    return { level = level, game = tonumber(game), slot = tonumber(slot) }
end

local function writeNote(pawn)
    local level = levels.current(pawn)
    if not (level and level:match("^LS%d+$")) then return end
    local ok, game, slot = pcall(function()
        local s = statics()
        return s:GetActiveGameIndex(pawn), s:GetActiveSaveSlotIndex(pawn)
    end)
    if not ok then return end
    local file = io.open(NOTE, "w")
    if not file then return end
    file:write(string.format("%s %d %d\n", level, game or 0, slot or 0))
    file:close()
end

-- Runs every frame, before the pawn checks: most of a resume happens with no pawn at all.
function resume.update()
    if not checked then
        checked = true
        local flag = io.open(FLAG, "r")
        if flag then
            flag:close()
            os.remove(FLAG)
            local note = readNote()
            if note then
                state = { level = note.level, game = note.game, slot = note.slot,
                          phase = "menu", started = os.clock() }
                log("resume: armed for %s (game %d, slot %d)", note.level, note.game, note.slot)
            else
                log("resume: resume.go is set but resume.txt has no level noted")
            end
        end
    end

    local pc = controller.get() -- every frame, so not UEHelpers' object-array walk
    local pawn = pc:IsValid() and pc.Pawn or nil
    local hasPawn = pawn and pawn:IsValid()

    if not state then
        if hasPawn and os.clock() >= nextWrite then
            nextWrite = os.clock() + WRITE_INTERVAL
            pcall(writeNote, pawn)
        end
        return
    end

    if os.clock() - state.started > TIMEOUT then
        log("resume: gave up after %.0f s in phase %s", os.clock() - state.started, state.phase)
        restoreLoading(pc)
        state = nil
        return
    end
    if state.phase == "menu" then
        -- Through the menu the way a player goes: Continue on the title, then the game on the game
        -- select screen (lib/frontend.lua). Calling "start game" on its own also loads the game but skips
        -- what the menu does around it, and closing what it left behind by hand took the HUD down with it.
        -- The title takes a while to be ready; the world has no pawn yet.
        if not pc:IsValid() or os.clock() < (state.nextMenu or 0) then return end
        state.nextMenu = os.clock() + MENU_POLL
        state.menuStarted = state.menuStarted or os.clock()
        if not state.continued and frontend.title() then
            local pending, total = levels.pending(pc)
            if not state.titleSeen then
                state.titleSeen = os.clock()
                log("resume: title screen up after %.1f s (front-end sublevels pending %s of %s)",
                    os.clock() - state.started, tostring(pending), tostring(total))
            end
            -- Pressed through at 4.2 s instead of 8, a 4 s Spyro 1 load once ended with a front-end screen
            -- still drawn over the level, which then broke the next game swap (2026-12-13, docs/restart-loop.md).
            -- So the front-end world has to be done streaming too, and Continue waits at most
            -- TITLE_STREAM_WAIT for that before going ahead as before.
            if pending ~= 0 and os.clock() - state.titleSeen < TITLE_STREAM_WAIT then return end
            state.continued = frontend.continue()
            if state.continued then
                log("resume: Continue after %.1f s (front-end sublevels pending %s of %s)",
                    os.clock() - state.started, tostring(pending), tostring(total))
            end
            return
        end
        if frontend.pickGame(state.game) then
            log("resume: picked game %d from the menu after %.1f s (shown: %s)", state.game, os.clock() - state.started,
                frontend.describe())
            state.phase, state.startedLoad, state.nextLoadNote = "loading", os.clock(), os.clock() + LOAD_NOTE_EVERY
            boostLoading(pc)
            return
        end
        if os.clock() - state.menuStarted < MENU_PICK_TIMEOUT then return end
        -- The menu never got to the game select: call what it would have called.
        local ok, err = pcall(function()
            local gs = UEHelpers.GetGameplayStatics():GetGameState(pc)
            gs["start game"](gs, state.game, state.slot)
        end)
        if not ok then
            log("resume: start game(%d, %d) failed: %s", state.game, state.slot, tostring(err))
            state = nil
            return
        end
        log("resume: the menu never offered the game select; start game(%d, %d) called", state.game, state.slot)
        state.phase, state.startedLoad = "loading", os.clock()
        boostLoading(pc)
        return
    end
    if state.phase == "loading" then
        if os.clock() >= (state.nextLoadNote or 0) then
            -- What a long load is doing (Spyro 2's take ~31 s against Spyro 1's ~4 s): whether there is a
            -- pawn yet and how many sublevels the world still wants loaded or shown.
            state.nextLoadNote = os.clock() + LOAD_NOTE_EVERY
            local pending, total = levels.pending(pc)
            log("resume: loading %.0f s: pawn=%s sublevels pending %s of %s; shown: %s", os.clock() - state.startedLoad,
                tostring(hasPawn == true), tostring(pending), tostring(total), frontend.describe())
        end
        if not hasPawn then return end
        local here = levels.current(pawn)
        if here == state.level then
            log("resume: back in %s after %.0f s", state.level, os.clock() - state.started)
            state.phase, state.closeTries, state.nextClose = "closing", 0, 0
            return
        end
        -- In the game but in the wrong level (the save's own level): travel the rest of the way.
        if os.clock() - state.startedLoad < 10 then return end
        if quicksave.travel(pawn, state.level) then
            log("resume: travelling from %s to %s", tostring(here), state.level)
            state.phase = "travel"
        else
            log("resume: can't travel to %s from %s; staying in %s",
                state.level, tostring(here), tostring(here))
            state.level = here
            state.phase, state.closeTries, state.nextClose = "closing", 0, 0
        end
        return
    end
    if state.phase == "travel" then
        if quicksave.travelling() then return end
        log("resume: %s after %.0f s (now in %s)",
            levels.current(pawn) == state.level and "arrived" or "travel ended elsewhere",
            os.clock() - state.started, tostring(hasPawn and levels.current(pawn) or "no pawn"))
        state.phase, state.closeTries, state.nextClose = "closing", 0, 0
        return
    end
    -- The menu goes away by itself once the level is in. Nothing is removed by hand (lib/frontend.lua):
    -- this only waits, and says so if it is still up.
    if state.phase == "closing" then
        restoreLoading(pc)
        if os.clock() < state.nextClose then return end
        state.nextClose = os.clock() + 0.5
        state.closeTries = state.closeTries + 1
        if not frontend.open() then
            log("resume: the menu is gone; %s is playable after %.0f s", state.level, os.clock() - state.started)
            state = nil
        elseif state.closeTries >= CLOSE_TRIES then
            log("resume: the menu is still up after %d checks (%s); press through it by hand", state.closeTries,
                frontend.describe())
            state = nil
        end
    end
end

-- True while the probe is still finding its way back in, so a test tool can wait.
function resume.busy()
    return state ~= nil
end

return resume
