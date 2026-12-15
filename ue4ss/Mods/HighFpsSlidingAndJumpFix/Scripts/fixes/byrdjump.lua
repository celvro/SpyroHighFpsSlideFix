-- Sgt. Byrd's flappy-jump climb (Spyro 3): the climb speed ramps per frame, so a tap jump goes higher at
-- high FPS. docs/findings/char-byrd.md (measured 2026-12-14, LS315).
--
-- Byrd's jump is the native FlappyJump ability of his SP3_CharacterComponent. Measured per frame with Space
-- held from a standstill:
--   * the launch frame: vz is 120 (m_maxAirVelocity) less one frame of gravity at ~743/s, so 95.2 at 30 FPS
--     but 117.2 at 293;
--   * then, while Space is held, vz rises by exactly 5 per frame (m_thrustParams' third value) with no
--     gravity, up to 120: 0.17 s at 30 FPS, one frame at 293;
--   * on release, gravity of ~239/s (0.325 x GravityScale 0.75 x 980) takes over.
-- A tap (the game sees Space for 0.1 s) therefore peaks at 33.6 at 30 FPS and 42.1 at 293 (+25%); a long
-- hold gains ~3.7% more height. The game was tuned at 30 FPS.
--
-- The fix, above 30 FPS only, after each frame's native tick (the velocity read here is the one that frame
-- moved with):
--   * from the launch (Walking -> Falling at vz > LAUNCH_MIN_VZ) the climb speed may not exceed the 30 FPS
--     profile: LAUNCH_VZ - LAUNCH_GRAVITY * t for the first 1/30 s (the launch frame's gravity, spread over
--     the frame it took at 30 FPS), then a ramp of RAMP_STEP per 1/30 s;
--   * any later frame that rose by the ability's step (RAMP_STEP, or up to the cap) is limited to
--     RAMP_STEP * 30 per second from the previous frame's speed, which covers re-presses in the air.
-- Where the speed is lowered, the height that frame gained beyond it is taken back with a swept move, so the
-- path matches 30 FPS and not only the speed. Nothing is touched at 30 FPS, once the climb is at the cap, or
-- when Byrd is falling.
--
-- Letting go also differs: above 30 FPS the frame after the last thrust frame keeps its speed (no thrust, no
-- gravity yet; 105.22 twice at 120, 105.84 twice at 293), while at 30 FPS gravity starts on that frame. On a
-- 0.1 s tap that coast frame alone is ~vz x dt higher (+2% at 120). The fix applies the climb's gravity on it.
local config = require("config")
local util = require("lib.util")

local fix = { name = "Sgt. Byrd jump ramp fix", enabled = config.FIX_BYRD_JUMP_RAMP }

local BYRD_CLASS = "BP_CPS3341_SgtByrd_C"
local LAUNCH_VZ = 120          -- m_maxAirVelocity: the launch speed and the climb cap
local LAUNCH_MIN_VZ = 90       -- a Walking -> Falling frame at least this fast is the flappy launch
local LAUNCH_GRAVITY = 743.4   -- the launch frame's loss, per second (120 - 95.218 in 1/30 s, measured)
local LAUNCH_FLOOR = 95.218     -- where the launch frame ends at 30 FPS, and the ramp starts from
local RAMP_STEP = 5            -- vz gained per frame while Space is held (measured; m_thrustParams[3])
local RAMP_RATE = RAMP_STEP * util.REFERENCE_FPS -- the same at 30 FPS, per second
local FALL_GRAVITY = 238.9     -- the climb's gravity once Space is let go (7.963 per 1/30 s frame, measured)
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

    -- a frame with no thrust and no gravity during a climb: gravity on it, as at 30 FPS (the move took vz x dt; the
    -- mean of vz and the slower speed is what a gravity frame moves at). It is the coast after the last thrust, or
    -- (at ~300 FPS, measured) a frame the ability skipped mid-climb, so the climb is not ended here: the next frame
    -- shows which (gravity ends it below; thrust resumes the profile).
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
        -- a launch follows the 30 FPS profile until Space is let go or the profile reaches the cap: the launch
        -- frame's loss spread over its 1/30 s, then the ramp from where that frame ends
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
    -- a rise by the ability's per-frame step starts or continues a climb (a re-press in the air too); once
    -- climbing, a jump straight to the cap is the same ramp cut short by the clamp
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
