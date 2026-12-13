-- Walk-off turn fix (FIX_WALK_OFF_TURN)
--
-- On the ground, each left stick event calls CharacterInputComponent_Spyro.RequestGroundMovement
-- (Ubergraph 29530-32320), which picks one of two ways to turn the stick into movement input:
--   * fast: moving forward at 0.75 x MaxWalkSpeed (201) or more, with the stick within ~105 deg of
--     his facing: MoveAlongActorForwardVector pushes along his facing turned toward the stick with
--     RInterpTo at speed 5.
--   * slow: anything else: AddMovementInput(Normal(fwd * sign(Y) + right * sign(X)), |stick|), the
--     stick snapped to 8 ways by the signs of its axes.
-- Both only add input; his facing follows the acceleration (bOrientRotationToMovement). The choice is
-- made per frame from the velocity at the frame's start, so at 30 FPS a frame that starts at 190 u/s
-- pushes along the snapped diagonal for a whole 33 ms, while above 30 FPS the switch comes within a few
-- ms of crossing 201, and walking off from a standstill turns differently (14 deg apart within one
-- 30 FPS frame in take LS102_20261116_233040, docs/findings/sliding-walking.md).
--
-- Above 30 FPS this samples the choice the way 30 FPS does: the Blueprint's own choice on the first
-- frame of each 1/30 s window (counted from the frame the stick leaves the dead zone) is held for the
-- rest of the window, and a later frame whose Blueprint chose the other way has its input swapped for
-- the held way's (the same vector the Blueprint would have added). At 30 FPS or lower it changes nothing.

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local util = require("lib.util")

local COMPONENT = "/CharacterCommon/Components/CharacterInputComponent/CharacterInputComponent_Spyro.CharacterInputComponent_Spyro_C"
local REQUEST_FUNCTION = COMPONENT .. ":RequestGroundMovement"
local MOVE_FUNCTION = COMPONENT .. ":MoveAlongActorForwardVector"
local REFERENCE_DT = util.REFERENCE_DT
local STICK_DEAD_ZONE = 0.1  -- the slow branch adds nothing unless |X| or |Y| is above this
local FAST_INTERP_SPEED = 5  -- RequestGroundMovement's MoveAlongActorForwardVector(X, Y, 0, 5, ctrl, false)

local fix = { name = "walk-off turn fix", enabled = config.FIX_WALK_OFF_TURN }

-- One lookup state per hooked function (lookup.registerBlueprintHook keeps its bookkeeping on it).
local requestHook = { registered = false, failed = false, retryIn = 0, lookups = 1 }
local moveHook = { registered = false, failed = false, retryIn = 0, lookups = 1 }

local s = {
    on = false,        -- above 30 FPS this frame (set by update)
    clock = 0,         -- game seconds, advanced by update
    fastSeen = false,  -- the ground request's MoveAlongActorForwardVector ran since the last request
    lastFrame = -1,    -- engine.frame of the last request with the stick out of the dead zone
    windowFrame = -1,  -- engine.frame that opened the current 1/30 s window
    windowStart = 0,   -- clock at that frame
    held = nil,        -- the window's choice: true fast, false slow
}

local INPUT = { X = 0, Y = 0, Z = 0 }

-- RequestGroundMovement's slow-branch vector (already scaled by |stick|).
local function slowVector(x, y, ctrlYaw)
    local sy = y > 0 and 1 or (y < 0 and -1 or 0)
    local sx = x > 0 and 1 or (x < 0 and -1 or 0)
    local r = math.rad(ctrlYaw)
    local c, sn = math.cos(r), math.sin(r)
    -- forward (c, sn) * sign(Y) + right (-sn, c) * sign(X)
    local vx, vy = c * sy - sn * sx, sn * sy + c * sx
    local n = math.sqrt(vx * vx + vy * vy)
    if n < 1e-8 then return 0, 0 end
    local len = math.sqrt(x * x + y * y)
    return vx / n * len, vy / n * len
end

-- MoveAlongActorForwardVector's vector (CheckForGeo false, Ubergraph 9740): his yaw RInterpTo'd toward
-- the stick's world yaw, at length |stick|.
local function fastVector(x, y, ctrlYaw, actorYaw, dt)
    local target = ctrlYaw + math.deg(math.atan(x, y))
    local delta = util.wrapDegrees(target - actorYaw)
    local yaw = target
    if dt <= 0 then
        yaw = actorYaw
    elseif math.abs(delta) > 1e-4 then
        yaw = actorYaw + delta * math.min(math.max(FAST_INTERP_SPEED * dt, 0), 1)
    end
    local r = math.rad(yaw)
    local len = math.sqrt(x * x + y * y)
    return math.cos(r) * len, math.sin(r) * len
end

-- Swaps the input this request added for the held choice's.
local function swapInput(component, x, y, wantFast)
    local pawn, pc = component.ControlledPawn, component.PlayerController
    if not (pawn:IsValid() and pc:IsValid()) then return end
    local ctrlYaw = pc:GetControlRotation().Yaw
    local sx, sy = slowVector(x, y, ctrlYaw)
    local fx, fy = fastVector(x, y, ctrlYaw, pawn:K2_GetActorRotation().Yaw, component.DeltaSeconds)
    local sign = wantFast and 1 or -1
    INPUT.X, INPUT.Y = (fx - sx) * sign, (fy - sy) * sign
    pawn:AddMovementInput(INPUT, 1, false)
    pawn:INotifyForwardVectorMovement(wantFast) -- the turn anims follow the held choice too
end

local function onMove(context, inputX, inputY, scaleOverride, interpSpeed, referenceRotation, checkForGeo)
    if not s.on then return end
    -- Only the ground request's call: scale 0, speed 5, no geo check (the charge and glide calls differ).
    if scaleOverride:get() == 0 and interpSpeed:get() == FAST_INTERP_SPEED and checkForGeo:get() == false then
        s.fastSeen = true
    end
end

local function onRequest(context)
    local fast = s.fastSeen
    s.fastSeen = false
    if not s.on then return end
    local component = context:get()
    local x, y = component.InputAxisLeftStickX, component.InputAxisLeftStickY
    if math.abs(x) <= STICK_DEAD_ZONE and math.abs(y) <= STICK_DEAD_ZONE then return end

    local frame = engine.frame
    if frame ~= s.lastFrame then
        if s.lastFrame ~= frame - 1 or s.held == nil then
            -- The stick just left the dead zone (or ground movement just resumed): a new window.
            s.windowFrame, s.windowStart = frame, s.clock
        elseif s.clock - s.windowStart >= REFERENCE_DT - 0.5 * engine.dt then
            -- This frame starts nearest the next 30 FPS frame's start: the Blueprint decides again.
            s.windowStart = s.windowStart + REFERENCE_DT
            if s.clock - s.windowStart >= REFERENCE_DT then s.windowStart = s.clock end
            s.windowFrame = frame
        end
        s.lastFrame = frame
    end
    if frame == s.windowFrame then
        s.held = fast -- the window's first frame runs as the Blueprint decides
        return
    end
    if fast ~= s.held then swapInput(component, x, y, s.held) end
end

-- A hook error would repeat every frame, so the first one turns the fix off.
local function guard(callback)
    return function(...)
        if fix.failed then return end
        local ok, err = pcall(callback, ...)
        if not ok then
            fix.failed = true
            s.on = false
            log("walk-off turn fix disabled after hook error: %s", tostring(err))
        end
    end
end

local onMoveGuarded = guard(onMove)
local onRequestGuarded = guard(onRequest)

function fix.update(ctx)
    -- Registered as both pre and post: with this UE4SS build a Blueprint hook's pre runs after the body.
    lookup.registerBlueprintHook(moveHook, MOVE_FUNCTION, onMoveGuarded, onMoveGuarded, "walk-off turn (move)")
    lookup.registerBlueprintHook(requestHook, REQUEST_FUNCTION, onRequestGuarded, onRequestGuarded, "walk-off turn")
    if moveHook.failed or requestHook.failed then
        s.on = false
        return
    end
    s.on = util.aboveReferenceFps(ctx.dt)
    if s.on then
        s.clock = s.clock + ctx.dt
    else
        s.held, s.lastFrame = nil, -1
    end
end

function fix.reset()
    s.on, s.held, s.lastFrame, s.fastSeen = false, nil, -1, false
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", "CharacterInputComponent_Spyro_C", requestHook)
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", "CharacterInputComponent_Spyro_C", moveHook)
end

return fix
