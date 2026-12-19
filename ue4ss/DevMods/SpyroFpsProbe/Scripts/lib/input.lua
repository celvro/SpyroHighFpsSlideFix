-- Scripted input through the character's own input events. Axes are sent every frame, buttons when they change.
-- Use: input.hold({ leftY = 1 }), input.press("jump"), input.apply(pawn, pc) once per frame, input.clear(pawn, pc) at the end.
local log = require("lib.log")

local input = {}

-- DefaultInput.ini: FaceBottom = Jump, FaceLeft = ChargeAttack, FaceRight = FireAttack, FaceTop = FreeLook and SkipCutscene.
input.AXES = {
    leftX = "InputAxis_LeftStick_X", leftY = "InputAxis_LeftStick_Y",
    rightX = "InputAxis_RightStick_X", rightY = "InputAxis_RightStick_Y",
    triggerL = "InputAxis_TriggerLeft", triggerR = "InputAxis_TriggerRight",
}
-- The stored axis values, which the charge steering reads instead of the events.
input.AXIS_PROPS = {
    leftX = "InputAxisLeftStickX", leftY = "InputAxisLeftStickY",
    rightX = "InputAxisRightStickX", rightY = "InputAxisRightStickY",
    triggerL = "InputAxisTriggerLeft", triggerR = "InputAxisTriggerRight",
}
local axisPropMissing = {} -- property name -> true once writing it failed, logged once

input.BUTTONS = {
    jump = "InputAction_FaceBottom", charge = "InputAction_FaceLeft", flame = "InputAction_FaceRight",
    shoulderL = "InputAction_ShoulderLeft", shoulderR = "InputAction_ShoulderRight",
    triggerL = "InputAction_TriggerLeft", triggerR = "InputAction_TriggerRight",
    stickL = "InputAction_LeftThumbstickButton", stickR = "InputAction_RightThumbstickButton",
}

local axes = {}        -- axis key -> value held this frame
local buttons = {}     -- button key -> true while held
local sent = {}        -- button key -> what the game was last told
local component = nil  -- { pcAddress, classAddress, object }
local missing = {}     -- event names this character does not have, logged once
local warned = false   -- the "no input component" line is logged once
local searchedAt = nil -- os.clock() of the last fruitless search, so one failure is not one per frame

local SEARCH_AGAIN = 1.0 -- seconds before a search that found nothing is tried again

-- The component is a subobject of the controller, not the pawn; keyed on the pawn's CLASS because pawn addresses get reused.
local function find(pawn, pc)
    local okClass, class = pcall(function() return pawn:GetClass() end)
    local classAddress = (okClass and class and class:IsValid()) and class:GetAddress() or 0
    local controller = pc
    if not (controller and controller:IsValid()) then
        local ok, own = pcall(function() return pawn.Controller end)
        controller = (ok and own and own:IsValid()) and own or nil
    end
    local pcAddress = controller and controller:GetAddress() or 0
    if component and component.pcAddress == pcAddress and component.classAddress == classAddress
       and component.object:IsValid() then
        return component.object
    end
    if searchedAt and os.clock() - searchedAt < SEARCH_AGAIN then return nil end
    local wanted = { [pawn:GetAddress()] = true }
    if pcAddress ~= 0 then wanted[pcAddress] = true end
    if pc and pc:IsValid() then wanted[pc:GetAddress()] = true end
    local others = {}
    for _, c in ipairs(FindAllOf("FalconCharacterInputComponent") or {}) do
        local okValid, valid = pcall(function() return c:IsValid() end)
        if okValid and valid then
            local ok, outer = pcall(function() return c:GetOuter() end)
            if ok and outer and outer:IsValid() then
                if wanted[outer:GetAddress()] then
                    component = { pcAddress = pcAddress, classAddress = classAddress, object = c }
                    searchedAt = nil
                    local named, name = pcall(function() return c:GetClass():GetFName():ToString() end)
                    log("input: driving %s", named and name or "an unnamed input component")
                    return c
                end
                local okName, outerName = pcall(function() return outer:GetFullName() end)
                if okName and #others < 3 then others[#others + 1] = outerName end
            end
        end
    end
    searchedAt = os.clock()
    if not warned then
        warned = true
        log("input: no FalconCharacterInputComponent on the pawn or its controller; found these instead: %s",
            #others > 0 and table.concat(others, ", ") or "none at all")
    end
    return nil
end

local function call(c, event, value)
    if missing[event] then return end
    local ok, err = pcall(function() c[event](c, value) end)
    if not ok then
        missing[event] = true
        log("input: %s unavailable on this character: %s", event, tostring(err))
    end
end

-- Sets the axes held from now on. Axes left out go back to 0.
function input.hold(values)
    axes = {}
    for key, value in pairs(values or {}) do
        if input.AXES[key] then axes[key] = value else log("input: no axis %q", tostring(key)) end
    end
end

function input.press(button)
    if input.BUTTONS[button] then buttons[button] = true else log("input: no button %q", tostring(button)) end
end

function input.release(button)
    buttons[button] = nil
end

function input.held(button)
    return buttons[button] == true
end

local function setProp(c, prop, value)
    if axisPropMissing[prop] then return end
    local ok = pcall(function() c[prop] = value end)
    if not ok then
        axisPropMissing[prop] = true
        log("input: %s not writable on this character; charge/mouse steering from a script may not work", prop)
    end
end

-- Makes the engine consume the same movement as the recording (docs/probe.md): X fires before Y, each adding one
-- vector from both stored axes. Not for a charge, which reads the stored stick during its tick.
function input.sendLeftStick(pawn, pc, x, y, prevY)
    local c = find(pawn, pc)
    if not c then return false end
    setProp(c, input.AXIS_PROPS.leftY, prevY or 0)
    call(c, input.AXES.leftX, x or 0)
    call(c, input.AXES.leftY, y or 0)
    setProp(c, input.AXIS_PROPS.leftX, 0)
    setProp(c, input.AXIS_PROPS.leftY, 0)
    return true
end

-- `skip`: a set of axis keys left alone, for a caller that sends them itself.
-- Buttons go first, as the engine sends a frame's actions before its axes (docs/findings/s3-tour-2026-12.md).
function input.apply(pawn, pc, skip)
    local c = find(pawn, pc)
    if not c then return false end
    for key, event in pairs(input.BUTTONS) do
        local want = buttons[key] == true
        if sent[key] ~= want then
            sent[key] = want
            call(c, event, want)
        end
    end
    for key, event in pairs(input.AXES) do
        if not (skip and skip[key]) then call(c, event, axes[key] or 0) end
    end
    -- After the events, so it wins over a native zero.
    for key, prop in pairs(input.AXIS_PROPS) do
        if skip and skip[key] then
            -- the caller sends this one
        elseif not axisPropMissing[prop] then
            local ok = pcall(function() c[prop] = axes[key] or 0 end)
            if not ok then
                axisPropMissing[prop] = true
                log("input: %s not writable on this character; charge/mouse steering from a script may not work", prop)
            end
        end
    end
    return true
end

-- Releases everything but keeps the component: tools call this every frame.
function input.clear(pawn, pc)
    axes, buttons = {}, {}
    if pawn and pawn:IsValid() then input.apply(pawn, pc) end
    sent = {}
end

function input.component(pawn, pc)
    return find(pawn, pc)
end

function input.forget()
    component, searchedAt, warned = nil, nil, false
end

return input
