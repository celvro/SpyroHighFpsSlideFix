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
-- the held way's (the same vector the Blueprint would have added). The window's first frame starts up to
-- half a frame off the 30 FPS frame's start, and walking off on keys reaches 200.0 u/s after six 30 FPS
-- frames, 1.4 short of 201.375: a frame starting 1.4 ms late already sees the fast branch where 30 FPS
-- pushes along the snap for one more frame (a reversal on S then ends 17 deg apart). So the speed test
-- is redone at the 30 FPS frame's start, the speed extrapolated by its rate over the last frame.
--
-- The fast branch's RInterpTo is per call too: 30 FPS closes 1/6 of the gap to the stick each frame
-- (~5.5/s), high FPS 5 x dt a frame (5/s), so he also turns toward the stick a little later. Its vector
-- is replaced with one that closes 1 - (5/6)^(30 dt), 30 FPS's rate. In a model of both branches and the
-- walking physics (tools/tests/walkoff_test.lua) walk-offs end 1-20 deg from 30 FPS within 0.5 s unfixed,
-- and within 1.7 deg at 144 FPS, 0.6 at 320 fixed. At 30 FPS or lower it changes nothing.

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
    speedFrame = -1,   -- engine.frame of the last speed reading
    speed = 0,         -- his 2D speed at that frame's start
    speedRate = nil,   -- its change per second over the frame before (nil: unknown)
    velX = 0, velY = 0,
}
local thresholdLogged = false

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

-- The share of the gap to the stick's yaw that RInterpTo closes in one call: the Blueprint's (speed 5 x dt),
-- and what 30 FPS closes, spread over a frame of dt (1/6 per 1/30 s frame, compounded).
local function blueprintFraction(dt)
    return math.min(math.max(FAST_INTERP_SPEED * dt, 0), 1)
end
local function referenceFraction(dt)
    return 1 - (1 - FAST_INTERP_SPEED * REFERENCE_DT) ^ (dt / REFERENCE_DT)
end

-- MoveAlongActorForwardVector's vector (CheckForGeo false, Ubergraph 9740): his yaw RInterpTo'd toward
-- the stick's world yaw by `fraction` of the gap, at length |stick|.
local function fastVector(x, y, ctrlYaw, actorYaw, fraction)
    local target = ctrlYaw + math.deg(math.atan(x, y))
    local delta = util.wrapDegrees(target - actorYaw)
    local yaw = math.abs(delta) > 1e-4 and actorYaw + delta * fraction or target
    local r = math.rad(yaw)
    local len = math.sqrt(x * x + y * y)
    return math.cos(r) * len, math.sin(r) * len
end

-- Control and actor rotation, read once a frame: both stick events of a frame see the same.
local angles = { frame = -1, ctrlYaw = 0, ctrlPitch = 0, actorYaw = 0 }

local function readAngles(component, pawn)
    if angles.frame == engine.frame then return true end
    local pc = component.PlayerController
    if not pc:IsValid() then return false end
    local ctrl = pc:GetControlRotation()
    angles.frame, angles.ctrlYaw, angles.ctrlPitch, angles.actorYaw = engine.frame, ctrl.Yaw, ctrl.Pitch, pawn:K2_GetActorRotation().Yaw
    return true
end

-- His 2D speed as the frame starts (the velocity the Blueprint reads), once a frame, and its rate.
local function readSpeed(pawn)
    local frame = engine.frame
    if s.speedFrame == frame then return end
    local v = pawn:GetVelocity()
    local speed = math.sqrt(v.X * v.X + v.Y * v.Y)
    s.speedRate = (s.speedFrame == frame - 1 and engine.dt > 0) and (speed - s.speed) / engine.dt or nil
    s.speedFrame, s.speed, s.velX, s.velY = frame, speed, v.X, v.Y
end

-- The choice 30 FPS makes at the start of its frame, `lead` seconds before this frame starts: the
-- Blueprint's, unless his speed crosses 0.75 x MaxWalkSpeed in between.
local function sampledChoice(component, pawn, x, y, fast, lead)
    if lead == 0 or s.speedRate == nil then return fast end
    local threshold = 0.75 * pawn.CharacterMovement.MaxWalkSpeed
    if not thresholdLogged then
        thresholdLogged = true
        log("walk-off turn: fast branch from %.3f u/s", threshold)
    end
    local atStart = s.speed - s.speedRate * lead
    if fast then return atStart >= threshold end
    if s.speed >= threshold or atStart < threshold then return false end
    -- Crossed by the 30 FPS frame's start: the Blueprint's other two tests, moving forward (velocity
    -- dot facing >= 0.9, the velocity not normalized) and the stick within ~105 deg of his facing.
    if not readAngles(component, pawn) then return fast end
    local a = math.rad(angles.actorYaw)
    local fx, fy = math.cos(a), math.sin(a)
    if s.velX * fx + s.velY * fy < 0.9 then return false end
    local stick = math.rad(angles.ctrlYaw + math.deg(math.atan(x, y)))
    return math.cos(math.rad(angles.ctrlPitch)) * (math.cos(stick) * fx + math.sin(stick) * fy) >= -0.25
end

-- Swaps the input this request added (`tookFast`: the Blueprint's choice) for the held choice's, with the
-- fast branch's turn at the 30 FPS rate.
local function swapInput(component, pawn, x, y, tookFast, wantFast)
    if not readAngles(component, pawn) then return end
    local dt = component.DeltaSeconds
    if dt <= 0 then return end
    local tx, ty, wx, wy
    if tookFast then
        tx, ty = fastVector(x, y, angles.ctrlYaw, angles.actorYaw, blueprintFraction(dt))
    else
        tx, ty = slowVector(x, y, angles.ctrlYaw)
    end
    if wantFast then
        wx, wy = fastVector(x, y, angles.ctrlYaw, angles.actorYaw, referenceFraction(dt))
    else
        wx, wy = slowVector(x, y, angles.ctrlYaw)
    end
    INPUT.X, INPUT.Y = wx - tx, wy - ty
    pawn:AddMovementInput(INPUT, 1, false)
    -- The turn anims follow the held choice too.
    if tookFast ~= wantFast then pawn:INotifyForwardVectorMovement(wantFast) end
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

    local pawn = component.ControlledPawn
    if not pawn:IsValid() then return end
    readSpeed(pawn)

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
    -- The window's first frame takes the choice 30 FPS makes; the rest of the window keeps it.
    if frame == s.windowFrame then s.held = sampledChoice(component, pawn, x, y, fast, s.clock - s.windowStart) end
    if fast or s.held then swapInput(component, pawn, x, y, fast, s.held) end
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
    s.on, s.held, s.lastFrame, s.fastSeen, s.speedFrame = false, nil, -1, false, -1
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", "CharacterInputComponent_Spyro_C", requestHook)
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", "CharacterInputComponent_Spyro_C", moveHook)
end

return fix
