-- Walking off from a standstill turns as at 30 FPS (docs/findings/sliding-walking.md): the Blueprint's choice between the
-- 8-way snapped push and the smooth turn is made once per 1/30 s. A run on trails a turning stick as at 30 (camera-follow.md).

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

local SMOOTH_TURN_TIME = 0.3   -- s after the last snapped push: from then on the Blueprint's own smooth turn runs

-- runFrame: engine.frame of the last smooth turn trailed here; charge.lua corrects his path in those frames
local fix = { name = "walk-off turn fix", enabled = config.FIX_WALK_OFF_TURN or config.FIX_WALK_TURN, runFrame = -2 }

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
    slowUntil = 0,     -- clock at the last frame that took or held the snapped push
    speedFrame = -1,   -- engine.frame of the last speed reading
    speed = 0,         -- his 2D speed at that frame's start
    speedRate = nil,   -- its change per second over the frame before (nil: unknown)
    velX = 0, velY = 0,
}
local thresholdLogged = false

local INPUT = { X = 0, Y = 0, Z = 0 }

-- RequestGroundMovement's slow branch: the stick snapped to 8 ways by the signs of its axes, at length |stick|.
local function slowVector(x, y, ctrlYaw)
    local sy = y > 0 and 1 or (y < 0 and -1 or 0)
    local sx = x > 0 and 1 or (x < 0 and -1 or 0)
    local r = math.rad(ctrlYaw)
    local c, sn = math.cos(r), math.sin(r)
    local vx, vy = c * sy - sn * sx, sn * sy + c * sx
    local n = math.sqrt(vx * vx + vy * vy)
    if n < 1e-8 then return 0, 0 end
    local len = math.sqrt(x * x + y * y)
    return vx / n * len, vy / n * len
end

-- The share of the gap to the stick's yaw that one RInterpTo call closes: the Blueprint's, and 30 FPS's spread over dt.
local function blueprintFraction(dt)
    return math.min(math.max(FAST_INTERP_SPEED * dt, 0), 1)
end
local function referenceFraction(dt)
    return 1 - (1 - FAST_INTERP_SPEED * REFERENCE_DT) ^ (dt / REFERENCE_DT)
end
-- The share that trails a steadily turning stick by as much as at 30 FPS: while he runs the camera, and so the stick, turns.
local function trailFraction(dt) return util.referenceInterpSpeed(FAST_INTERP_SPEED, dt) * dt end

-- The fast branch: his yaw turned toward the stick's world yaw by `fraction` of the gap, at length |stick|.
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

-- The choice 30 FPS makes `lead` seconds before this frame: the Blueprint's, unless his speed crosses the threshold between.
-- Keys reach 200.0 of the 201.375 on a 30 FPS frame's start, so a frame 2 ms late would choose differently.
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
    -- The Blueprint's other two tests: moving forward (velocity not normalized) and the stick within ~105 deg of his facing.
    if not readAngles(component, pawn) then return fast end
    local a = math.rad(angles.actorYaw)
    local fx, fy = math.cos(a), math.sin(a)
    if s.velX * fx + s.velY * fy < 0.9 then return false end
    local stick = math.rad(angles.ctrlYaw + math.deg(math.atan(x, y)))
    return math.cos(math.rad(angles.ctrlPitch)) * (math.cos(stick) * fx + math.sin(stick) * fy) >= -0.25
end

-- Swaps the input this request added (`tookFast`: the Blueprint's choice) for the held choice's; share(dt): of the smooth turn.
local function swapInput(component, pawn, x, y, tookFast, wantFast, share)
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
        wx, wy = fastVector(x, y, angles.ctrlYaw, angles.actorYaw, share(dt))
    else
        wx, wy = slowVector(x, y, angles.ctrlYaw)
    end
    INPUT.X, INPUT.Y = wx - tx, wy - ty
    if INPUT.X * INPUT.X + INPUT.Y * INPUT.Y > 1e-10 then pawn:AddMovementInput(INPUT, 1, false) end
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
    if not (fast and s.held) then s.slowUntil = s.clock end
    if s.clock - s.slowUntil <= SMOOTH_TURN_TIME then
        if config.FIX_WALK_OFF_TURN and (fast or s.held) then swapInput(component, pawn, x, y, fast, s.held, referenceFraction) end
    elseif config.FIX_WALK_TURN then
        fix.runFrame = frame
        swapInput(component, pawn, x, y, true, true, trailFraction)
    end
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
