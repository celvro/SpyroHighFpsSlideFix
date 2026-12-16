-- Leaving another character's minigame through the pause menu's Exit Area button.
local UEHelpers = require("UEHelpers")
local log = require("lib.log")

local subworld = {}

local state = nil -- { step, since } while an exit is in progress
local STEP_SECONDS = 0.5 -- between steps: the menu takes a moment to build itself
local GIVE_UP = 8.0
local PAUSE = "UI_Pause_C"        -- the screen with the Exit Area button (MenuScreens)
local PAUSE_HOST = "UI_PauseMenu_C" -- what GameHud actually creates, which opens that screen

function subworld.character(pawn)
    if not (pawn and pawn:IsValid()) then return nil end
    local name
    pcall(function() name = pawn:GetClass():GetFName():ToString() end)
    return name
end

local function hudOf(pc)
    if not (pc and pc:IsValid()) then return nil end
    local hud
    pcall(function() hud = pc:GetHUD() end)
    if hud and hud:IsValid() then return hud end
    return nil
end

-- Not through GameHud's "pause widget": reading that property gives an object that answers anything and takes no call.
local function pauseWidget()
    for _, widget in ipairs(FindAllOf(PAUSE) or {}) do
        local ok = pcall(function() return widget:IsValid() end)
        if ok and widget:IsValid() and not widget:GetFName():ToString():match("^Default__") then
            local parent
            pcall(function() parent = widget:GetParent() end)
            if parent and parent:IsValid() then return widget end
        end
    end
    return nil
end

-- ShowPauseMenu does nothing unless the game state is 3, the game unpaused and the HUD visible.
function subworld.diagnose(pc)
    local hud = hudOf(pc)
    local hudName = "none"
    if hud then pcall(function() hudName = hud:GetClass():GetFName():ToString() end) end
    local paused
    pcall(function() paused = UEHelpers.GetGameplayStatics():IsGamePaused(pc) end)
    local visible
    pcall(function() visible = hud:GetHudVisibility() end)
    log("subworld: HUD %s, IsGamePaused %s, GetHudVisibility %s (%s)", hudName, tostring(paused),
        tostring(visible), type(visible))
    local gs
    pcall(function() gs = UEHelpers.GetGameplayStatics():GetGameState(pc) end)
    if gs and gs:IsValid() then
        local gsName, st = "?", nil
        pcall(function() gsName = gs:GetClass():GetFName():ToString() end)
        pcall(function() st = gs.theCurrentGameState end)
        log("subworld: GameState %s, theCurrentGameState %s (%s)", gsName, tostring(st), type(st))
    end
    local all = FindAllOf(PAUSE) or {}
    log("subworld: %d %s object(s) exist", #all, PAUSE)
    for i, widget in ipairs(all) do
        if i > 3 then break end
        local name, parent = "?", nil
        pcall(function() name = widget:GetFullName() end)
        pcall(function() parent = widget:GetParent() end)
        log("subworld:   %s (parent %s)", name, parent and parent:IsValid() and "yes" or "no")
    end
end

function subworld.beginExit(pc)
    pcall(subworld.diagnose, pc)
    state = { step = "open", since = os.clock(), started = os.clock() }
end

function subworld.exiting()
    return state ~= nil
end

-- One step per call: nil while going, then "exited" or why it could not.
function subworld.updateExit(pc)
    if not state then return "not started" end
    local now = os.clock()
    if now - state.started > GIVE_UP then
        state = nil
        return "the pause menu never answered"
    end
    if now - state.since < STEP_SECONDS then return nil end
    state.since = now

    local hud = hudOf(pc)
    if not hud then state = nil; return "no HUD" end

    if state.step == "open" then
        -- A minigame's HUD clears this, and ShowPauseMenu then silently builds nothing.
        pcall(function() hud:SetHudVisibility(true) end)
        local ok = pcall(function() hud:ShowPauseMenu(true) end)
        if not ok then state = nil; return "could not open the pause menu" end
        state.step = "take"
        return nil
    end

    if state.step == "take" then
        local widget = pauseWidget()
        if not widget then
            -- The host only pauses the game; the screen with Exit Area opens from its ShowScreen.
            if not state.shown then
                state.shown = true
                for _, host in ipairs(FindAllOf(PAUSE_HOST) or {}) do
                    local ok = pcall(function() return host:IsValid() end)
                    if ok and host:IsValid() and not host:GetFName():ToString():match("^Default__") then
                        local shown = pcall(function() host:ShowScreen() end)
                        log("subworld: asked %s to show its screen: %s", PAUSE_HOST, tostring(shown))
                    end
                end
            end
            if not state.looked then
                state.looked = true
                local visible
                pcall(function() visible = hud:GetHudVisibility() end)
                log("subworld: after ShowPauseMenu -- %d %s, %d %s, GetHudVisibility %s",
                    #(FindAllOf(PAUSE_HOST) or {}), PAUSE_HOST, #(FindAllOf(PAUSE) or {}), PAUSE,
                    tostring(visible))
            end
            return nil -- still building; GIVE_UP catches a menu that never comes
        end
        -- Logged, not trusted: it reads 0 inside a minigame.
        local area
        pcall(function() area = widget["exit area"] end)
        log("subworld: pause menu up, exit area = %s (%s); pressing Exit Area", tostring(area), type(area))
        state.pressed = pcall(function() widget["area quit"](widget) end)
        state.step = "confirm"
        return nil
    end

    if state.step == "confirm" then
        local widget = pauseWidget()
        if not widget then state = nil; return "the pause menu went away" end
        -- Button 0 of the confirmation is yes.
        local answered = pcall(function() widget["question menu - response"](widget, 0) end)
        log("subworld: Exit Area pressed=%s, confirmed=%s", tostring(state.pressed), tostring(answered))
        if not (state.pressed and answered) then
            pcall(function() hud:ShowPauseMenu(false) end)
            state = nil
            return "the menu would not take the exit"
        end
        state.step = "close"
        return nil
    end

    if state.step == "close" then
        pcall(function() hud:ShowPauseMenu(false) end)
        state = nil
        return "exited"
    end
    state = nil
    return "lost track of the exit"
end

return subworld
