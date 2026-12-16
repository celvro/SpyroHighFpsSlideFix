-- Notes the level in resume.txt and, when resume.go exists at startup, drives the title screen back to it.
local UEHelpers = require("UEHelpers")
local controller = require("lib.controller")
local frontend = require("lib.frontend")
local levels = require("lib.levels")
local log = require("lib.log")
local paths = require("lib.paths")
local quicksave = require("tools.quicksave")
local realkeys = require("lib.realkeys")

local resume = {}

local NOTE = paths.modDir .. "\\resume.txt"
local FLAG = paths.modDir .. "\\resume.go"
local WRITE_INTERVAL = 5 -- seconds between notes
local MENU_POLL = 0.1
local MENU_PICK_TIMEOUT = 30 -- seconds of menu before falling back to calling "start game" directly
local LOAD_NOTE_EVERY = 5    -- seconds between "still loading" lines while the level loads
local TITLE_HOLD = 3         -- seconds the title is drawn before Continue is pressed (it takes presses after ~1)
local TIMEOUT = 300      -- seconds before the whole resume gives up
local CLOSE_TRIES = 20   -- checks that the menu has gone from over the loaded level, 0.5 s apart
local INTRO_SKIP_AFTER = 3 -- seconds of loading with no pawn before Space is pressed (Spyro 1 loads in ~4)
local INTRO_SKIP_EVERY = 1 -- seconds between those presses

local nextWrite = 0
local state = nil -- { level, game, slot, phase, started } while resuming
local checked = false

local function statics()
    return StaticFindObject("/Script/Falcon.Default__FalconGameplayStatics")
end

local function readNote()
    local file = io.open(NOTE, "r")
    if not file then return nil end
    local line = file:read("l") or ""
    file:close()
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
        state = nil
        return
    end
    if state.phase == "menu" then
        -- "start game" on its own skips what the menu does around it.
        if not pc:IsValid() or os.clock() < (state.nextMenu or 0) then return end
        state.nextMenu = os.clock() + MENU_POLL
        state.menuStarted = state.menuStarted or os.clock()
        if not state.continued and frontend.title() then
            if not state.titleSeen then
                state.titleSeen = os.clock()
                log("resume: title screen up after %.1f s", os.clock() - state.started)
            end
            if os.clock() - state.titleSeen < TITLE_HOLD then return end
            state.continued = frontend.continue()
            if state.continued then log("resume: Continue after %.1f s", os.clock() - state.started) end
            return
        end
        if frontend.pickGame(state.game) then
            log("resume: picked game %d from the menu after %.1f s (shown: %s)", state.game, os.clock() - state.started,
                frontend.describe())
            state.phase, state.startedLoad, state.nextLoadNote = "loading", os.clock(), os.clock() + LOAD_NOTE_EVERY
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
        return
    end
    if state.phase == "loading" then
        -- A pad session playing back (tools/padtake.lua) owns everything after the menu: no skips, no travel, no closing.
        local okPad, pad = pcall(require, "tools.padtake")
        if okPad and pad.playing() then
            log("resume: a pad session is playing back; leaving the rest of the way in to it")
            state = nil
            return
        end
        if os.clock() >= (state.nextLoadNote or 0) then
            state.nextLoadNote = os.clock() + LOAD_NOTE_EVERY
            local pending, total = levels.pending(pc)
            log("resume: loading %.0f s: pawn=%s sublevels pending %s of %s; shown: %s", os.clock() - state.startedLoad,
                tostring(hasPawn == true), tostring(pending), tostring(total), frontend.describe())
        end
        if not hasPawn then
            local elapsed = os.clock() - state.startedLoad
            if elapsed >= INTRO_SKIP_AFTER and os.clock() >= (state.nextSkip or 0) then
                state.nextSkip = os.clock() + INTRO_SKIP_EVERY
                realkeys.start()
                if realkeys.ready() and not frontend.open() then
                    realkeys.tap(realkeys.SPACE)
                    state.skips = (state.skips or 0) + 1
                    if state.skips == 1 then log("resume: no Spyro %.0f s into the load; pressing Space (skip) each %.0f s", elapsed, INTRO_SKIP_EVERY) end
                end
            end
            return
        end
        if state.skips then log("resume: Spyro is in after %d skip press(es)", state.skips) end
        local here = levels.current(pawn)
        if here == state.level then
            log("resume: back in %s after %.0f s", state.level, os.clock() - state.started)
            state.phase, state.closeTries, state.nextClose = "closing", 0, 0
            return
        end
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
    if state.phase == "closing" then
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

function resume.busy()
    return state ~= nil
end

return resume
