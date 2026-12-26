-- Turn slip in a charge and in a run (camera-follow.md), and mouse charge steering (docs/findings/charge-turn-camera.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local spyro = require("lib.spyro")
local util = require("lib.util")
local walkoff = require("fixes.walkoff")

local REFERENCE_FPS = util.REFERENCE_FPS
local MOVE_WALKING = util.MOVE_WALKING
local MOVE_FALLING = util.MOVE_FALLING

local CHARGE_MIN_WALK_SPEED = util.CHARGE_MIN_WALK_SPEED
local CHARGE_MIN_SPEED = 50       -- slower than this, acceleration dominates the turn; leave friction alone
local MOUSE_AXIS_FUNCTION = "/CharacterCommon/Components/CharacterInputComponent/CharacterInputComponent_Spyro.CharacterInputComponent_Spyro_C:InputAxis_RightStick_X"
local MOUSE_HISTORY = 64          -- mouse samples kept; must cover 1/30 s at the highest framerate

local fix = {
    name = "charge fixes",
    enabled = config.FIX_CHARGE_TURN_SLIP or config.FIX_MOUSE_CHARGE_STEERING or config.FIX_WALK_TURN,
}

local slip = nil -- { base, written }: GroundFriction without our override, and the value we wrote
local mouse = {
    values = {}, dts = {}, head = 0, count = 0, -- ring buffer of per-frame mouse X samples
    frame = -1,        -- engine.frame of the newest sample
    active = false,    -- replace the axis value this frame (charging with mouse steering)
    component = nil,   -- CharacterInputComponent_Spyro seen by the hook
    registered = false, failed = false, retryIn = 0, lookups = 1,
}
local chargeQueryErrorLogged = false

-- The friction that leaves velocity behind a turning facing by the 30 FPS angle at this dt.
local function referenceFriction(friction, accel, speed, dt)
    local refDt = util.REFERENCE_DT
    local keepRef = (1 - math.min(friction * refDt, 1)) / (1 + accel * refDt / speed)
    local ratio = keepRef / (1 - keepRef) * refDt / dt -- R / (1 - R) that gives the 30 FPS lag
    local keep = ratio / (1 + ratio)
    return (1 - keep * (1 + accel * dt / speed)) / dt
end

local function fixTurnSlip(cmc, dt, vel, turning)
    local speed = turning and math.sqrt(vel.X * vel.X + vel.Y * vel.Y) or 0
    turning = turning and speed >= CHARGE_MIN_SPEED
    if not turning and not slip then return end

    -- Something else wrote GroundFriction (an effect changing the attribute): that is the new base.
    if slip and cmc.GroundFriction ~= slip.written then slip = nil end
    if not turning then
        if slip then cmc.GroundFriction = slip.base end
        slip = nil
        return
    end
    local base = slip and slip.base or cmc.GroundFriction
    cmc.GroundFriction = math.max(base, referenceFriction(base, cmc.MaxAcceleration, speed, dt))
    slip = slip or { base = base }
    slip.written = cmc.GroundFriction -- read back: the property stores a float
end

-- Mouse movement over the last 1/30 s, the oldest frame in proportion.
local function mouseReferenceValue()
    local window = util.REFERENCE_DT
    local sum, covered = 0, 0
    for i = 0, mouse.count - 1 do
        local index = (mouse.head - i - 1) % MOUSE_HISTORY + 1
        local dt = mouse.dts[index]
        if covered + dt >= window then
            return sum + mouse.values[index] * (window - covered) / dt
        end
        sum, covered = sum + mouse.values[index], covered + dt
    end
    return sum
end

local function onMouseAxis(context, axisValue)
    local raw = axisValue:get()
    if mouse.frame ~= engine.frame then
        mouse.frame = engine.frame
        mouse.head = mouse.head % MOUSE_HISTORY + 1
        mouse.values[mouse.head], mouse.dts[mouse.head] = raw, engine.dt
        mouse.count = math.min(mouse.count + 1, MOUSE_HISTORY)
        mouse.component = context:get()
    end
    if not mouse.active then return end
    local component = context:get()
    -- Only after the Blueprint stored this frame's value (it skips that while right-stick input is disabled).
    if component.InputAxisRightStickX == raw then
        component.InputAxisRightStickX = mouseReferenceValue()
    end
end

local function onMouseAxisGuarded(context, axisValue)
    if mouse.failed then return end
    local ok, err = pcall(onMouseAxis, context, axisValue)
    if not ok then
        mouse.failed = true
        mouse.active = false
        log("mouse charge steering fix disabled after hook error: %s", tostring(err))
    end
end

local function registerMouseHook()
    lookup.registerBlueprintHook(mouse, MOUSE_AXIS_FUNCTION, onMouseAxisGuarded, onMouseAxisGuarded, "mouse charge steering")
end

-- The Blueprint's own test for mouse steering.
local steeringOut = {}
local function readMouseSteering(component)
    local out = steeringOut
    out["Is Using"] = nil -- the reused table must not answer with the last call's value
    local ret = component:IsKeyboardMouseAndUsingMouseCheckingXAxis(out)
    if type(out["Is Using"]) == "boolean" then return out["Is Using"] end
    if type(ret) == "boolean" then return ret end
    error("IsKeyboardMouseAndUsingMouseCheckingXAxis returned no Is Using value")
end

local function usingMouseSteering()
    local component = mouse.component
    if mouse.failed or not (component and component:IsValid()) then return false end
    local ok, result = pcall(readMouseSteering, component)
    if ok then return result end
    mouse.failed = true
    log("mouse charge steering fix disabled: %s", tostring(result))
    return false
end

function fix.update(ctx)
    if config.FIX_MOUSE_CHARGE_STEERING then registerMouseHook() end

    local cmc, dt, mode = ctx.cmc, ctx.dt, ctx.mode
    local charging = (mode == MOVE_WALKING or mode == MOVE_FALLING) and util.aboveReferenceFps(dt)
        and cmc.MaxWalkSpeed >= CHARGE_MIN_WALK_SPEED
    if charging then
        -- Pawns other than Spyro may not implement IGetIsCharging: treat them as not charging.
        local ok, result = pcall(spyro.isCharging, ctx.pawn)
        if not ok and not chargeQueryErrorLogged then
            chargeQueryErrorLogged = true
            log("IGetIsCharging failed (treated as not charging): %s", tostring(result))
        end
        charging = ok and result
    end
    local running = walkoff.runFrame == engine.frame - 1 and util.aboveReferenceFps(dt)
    if config.FIX_CHARGE_TURN_SLIP or config.FIX_WALK_TURN then
        fixTurnSlip(cmc, dt, ctx.vel, mode == MOVE_WALKING and (config.FIX_CHARGE_TURN_SLIP and charging or not charging and running))
    end
    mouse.active = config.FIX_MOUSE_CHARGE_STEERING and charging and usingMouseSteering()
end

function fix.reset()
    slip = nil
    mouse.active = false
end

-- Don't leave friction raised or the mouse axis replaced.
function fix.disable(ctx)
    mouse.active = false
    if slip then pcall(function() ctx.cmc.GroundFriction = slip.base end) end
    slip = nil
end

if config.FIX_MOUSE_CHARGE_STEERING then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", "CharacterInputComponent_Spyro_C", mouse)
end

return fix
