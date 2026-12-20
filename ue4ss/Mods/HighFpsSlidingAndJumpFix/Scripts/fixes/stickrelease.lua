-- Letting go of the stick pushes Spyro for 1/30 s more, as at 30 FPS (docs/findings/sliding-walking.md, "Stick release"):
-- the X event's request still sees last frame's Y, so a release frame adds input; above 30 FPS that frame is shorter.

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local util = require("lib.util")

local COMPONENT = "/CharacterCommon/Components/CharacterInputComponent/CharacterInputComponent_Spyro.CharacterInputComponent_Spyro_C"
local REQUEST_FUNCTION = COMPONENT .. ":RequestGroundMovement"
local REFERENCE_DT = util.REFERENCE_DT
local STICK_DEAD_ZONE = 0.1 -- RequestGroundMovement adds nothing unless |X| or |Y| is above this

local fix = { name = "stick release fix", enabled = config.FIX_STICK_RELEASE }

local requestHook = { registered = false, failed = false, retryIn = 0, lookups = 1 }

local s = {
    on = false,      -- above 30 FPS this frame (set by update)
    frame = -1,      -- engine.frame of the last request
    outThisFrame = false, -- a request this frame had the stick out of the dead zone
    left = 0,        -- seconds of the release frame's push still owed
}
local PUSH = { X = 0, Y = 0, Z = 0 } -- that push

local function onRequest(context)
    if not s.on then return end
    local component = context:get()
    local x, y = component.InputAxisLeftStickX, component.InputAxisLeftStickY
    local out = math.abs(x) > STICK_DEAD_ZONE or math.abs(y) > STICK_DEAD_ZONE
    local frame = engine.frame
    local dt = component.DeltaSeconds
    if frame ~= s.frame then
        local follows = s.frame == frame - 1
        s.frame, s.outThisFrame = frame, false
        -- A frame's first request: push on while the release frame's 1/30 s lasts, to the nearest frame.
        if s.left > 0 and follows and not out and dt > 0 and s.left >= 0.5 * dt then
            local pawn = component.ControlledPawn
            if pawn:IsValid() then pawn:AddMovementInput(PUSH, 1, false) end
            s.left = s.left - dt
        else
            s.left = 0
        end
    end
    if out then
        s.outThisFrame, s.left = true, 0
    elseif s.outThisFrame then
        -- Released this frame: an earlier request added a push from the stale axis, for this frame only.
        s.outThisFrame = false
        local pawn = component.ControlledPawn
        if not pawn:IsValid() or dt <= 0 then return end
        local push = pawn:GetPendingMovementInputVector()
        PUSH.X, PUSH.Y, PUSH.Z = push.X, push.Y, push.Z
        if PUSH.X ~= 0 or PUSH.Y ~= 0 then s.left = REFERENCE_DT - dt end
    end
end

-- A hook error would repeat every frame, so the first one turns the fix off.
local function onRequestGuarded(...)
    if fix.failed then return end
    local ok, err = pcall(onRequest, ...)
    if not ok then
        fix.failed, s.on = true, false
        log("stick release fix disabled after hook error: %s", tostring(err))
    end
end

function fix.update(ctx)
    -- Registered as both pre and post: with this UE4SS build a Blueprint hook's pre runs after the body.
    lookup.registerBlueprintHook(requestHook, REQUEST_FUNCTION, onRequestGuarded, onRequestGuarded, "stick release")
    s.on = not requestHook.failed and util.aboveReferenceFps(ctx.dt)
    if not s.on then s.left = 0 end
end

function fix.reset()
    s.on, s.left, s.frame, s.outThisFrame = false, 0, -1, false
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", "CharacterInputComponent_Spyro_C", requestHook)
end

return fix
