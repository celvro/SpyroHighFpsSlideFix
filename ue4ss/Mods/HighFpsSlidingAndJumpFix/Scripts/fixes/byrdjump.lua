-- Sgt. Byrd's flappy jump gains 5 units/s per frame: held to the 30 FPS climb (docs/findings/char-byrd.md).
local config = require("config")
local util = require("lib.util")

local fix = { name = "Sgt. Byrd jump ramp fix", enabled = config.FIX_BYRD_JUMP_RAMP }

local BYRD_CLASS = "BP_CPS3341_SgtByrd_C"
local LAUNCH_VZ = 120          -- m_maxAirVelocity: the launch speed and the climb cap
local LAUNCH_MIN_VZ = 90       -- a Walking -> Falling frame at least this fast is the flappy launch
local LAUNCH_GRAVITY = 743.4 -- the launch frame's loss, per second
local LAUNCH_FLOOR = 95.218     -- where the launch frame ends at 30 FPS, and the ramp starts from
local RAMP_STEP = 5 -- vz gained per frame while Space is held (m_thrustParams[3])
local RAMP_RATE = RAMP_STEP * util.REFERENCE_FPS -- the same at 30 FPS, per second
local FALL_GRAVITY = 238.9 -- the climb's gravity once Space is let go
local STEP_TOLERANCE = 0.05
local REF_DT = util.REFERENCE_DT

local isByrd = false
local pawnAddress = nil
local lastMode = nil
local launchT = nil  -- seconds since the launch, while the 30 FPS launch profile applies
local lastVz = nil   -- vz after this fix last frame (what the ability ramps from)
local climbing = false -- a launch or a per-frame ramp step is in progress
local VELOCITY = { X = 0, Y = 0, Z = 0 }
local SPOT = { X = 0, Y = 0, Z = 0 }
local HIT = {}

local function checkPawn(pawn)
    local address = pawn:GetAddress()
    if address ~= pawnAddress then
        pawnAddress = address
        isByrd = pawn:GetClass():GetFName():ToString() == BYRD_CLASS
        lastMode, launchT, lastVz, climbing = nil, nil, nil, false
    end
    return isByrd
end

-- Lowers this frame's climb to `target`, taking back the height gained above it.
local function limit(pawn, cmc, vel, target, dt)
    local excess = (vel.Z - target) * dt
    VELOCITY.X, VELOCITY.Y, VELOCITY.Z = vel.X, vel.Y, target
    cmc.Velocity = VELOCITY
    if excess > 1e-4 then
        local at = pawn:K2_GetActorLocation()
        SPOT.X, SPOT.Y, SPOT.Z = at.X, at.Y, at.Z - excess
        pawn:K2_SetActorLocation(SPOT, true, util.clearHit(HIT), false)
    end
    return target
end

function fix.update(ctx)
    local pawn, cmc, dt, mode = ctx.pawn, ctx.cmc, ctx.dt, ctx.mode
    if not checkPawn(pawn) then return end
    local vel = ctx.vel
    local vz = vel.Z
    local prevMode, prevVz = lastMode, lastVz
    lastMode, lastVz = mode, vz
    if not util.aboveReferenceFps(dt) or mode ~= util.MOVE_FALLING then
        launchT, climbing = nil, false
        return
    end

    -- A frame with neither thrust nor gravity gets gravity, as at 30 FPS; the climb may still go on after it.
    if (launchT or climbing) and prevVz and math.abs(vz - prevVz) < 1e-3 and vz < LAUNCH_VZ - STEP_TOLERANCE then
        if launchT then launchT = launchT + dt end
        local slower = vz - FALL_GRAVITY * dt
        VELOCITY.X, VELOCITY.Y, VELOCITY.Z = vel.X, vel.Y, slower
        cmc.Velocity = VELOCITY
        local at = pawn:K2_GetActorLocation()
        SPOT.X, SPOT.Y, SPOT.Z = at.X, at.Y, at.Z - (vz - slower) * dt * 0.5
        pawn:K2_SetActorLocation(SPOT, true, util.clearHit(HIT), false)
        lastVz = slower
        return
    end

    -- (no faster than LAUNCH_VZ: a jump pad or knockback launching him harder is not the flappy jump)
    if prevMode == util.MOVE_WALKING and vz >= LAUNCH_MIN_VZ and vz <= LAUNCH_VZ + STEP_TOLERANCE then launchT, climbing = 0, true end
    if launchT then
        launchT = launchT + dt
        local released = prevVz and vz < prevVz - STEP_TOLERANCE
        if launchT >= REF_DT and released then
            launchT, climbing = nil, false -- let go: gravity from the speed the climb had reached
            return
        end
        local target = LAUNCH_FLOOR + RAMP_RATE * (launchT - REF_DT)
        if launchT < REF_DT then target = LAUNCH_VZ - LAUNCH_GRAVITY * launchT end
        if target >= LAUNCH_VZ then
            launchT, climbing = nil, false -- at the cap, as 30 FPS is by now
            return
        end
        if vz > target + STEP_TOLERANCE then lastVz = limit(pawn, cmc, vel, target, dt) end
        return
    end

    if not prevVz or vz <= prevVz + STEP_TOLERANCE then
        climbing = false -- released (gravity) or holding at the cap: the ramp is over
        return
    end
    -- A jump straight to the cap is the same step cut short.
    local gain = vz - prevVz
    if math.abs(gain - RAMP_STEP) <= STEP_TOLERANCE then climbing = true end
    if not climbing or vz > LAUNCH_VZ + STEP_TOLERANCE then return end
    local target = prevVz + RAMP_RATE * dt
    if vz > target + STEP_TOLERANCE then lastVz = limit(pawn, cmc, vel, target, dt) end
end

function fix.reset()
    pawnAddress, isByrd, lastMode, launchT, lastVz, climbing = nil, false, nil, nil, nil, false
end

return fix
