-- Constants and small helpers shared by several fixes.

local util = {}

util.MIN_TICK_TIME = 1e-6   -- the engine's own "did any time pass" threshold (UE 4.19 movement code)
util.REFERENCE_FPS = 30     -- the framerate the game was tuned at; every fix reproduces its behaviour
util.REFERENCE_DT = 1 / 30
util.MOVE_WALKING = 1       -- EMovementMode values we care about
util.MOVE_NAV_WALKING = 2   -- AI walking on the navmesh (Buzz's ChargeRun)
util.MOVE_FALLING = 3
util.MOVE_CUSTOM = 6
-- Charging walks at 458.5 and charge-jumps at 358, running at 268.5.
util.CHARGE_MIN_WALK_SPEED = 350

-- Whether the frame is shorter than a 30 FPS one; others are left as the game runs them.
function util.aboveReferenceFps(dt)
    return dt >= util.MIN_TICK_TIME and dt < util.REFERENCE_DT - 1e-4
end

-- The FInterpTo speed that trails a moving target by the 30 FPS lag at this dt.
function util.referenceInterpSpeed(speed, dt)
    if speed <= 0 then return speed end
    local refDt = util.REFERENCE_DT
    local refStep = math.min(speed * refDt, 1)
    local ratio = (1 - refStep) / refStep * refDt / dt -- (1 - f) / f that gives the 30 FPS lag
    return 1 / ((1 + ratio) * dt)
end

-- A native delay of `d` s counted in whole frames, next action a frame later: its 30 FPS gap.
function util.frameGap30(d)
    return (math.ceil(d * util.REFERENCE_FPS - 1e-4) + 1) * util.REFERENCE_DT
end

-- The delay that gives `gap` at frame time `dt`: ceil(D / dt) * dt + dt lands within half a frame of it.
function util.delayForFrameGap(gap, dt)
    return math.max(0, gap - 1.5 * dt)
end

-- Empties a struct out-param table before every call: UE4SS writes three log lines for a filled one.
function util.clearHit(hit)
    for k in next, hit do hit[k] = nil end
    return hit
end

-- An angle difference folded into (-180, 180].
function util.wrapDegrees(a)
    a = a % 360
    if a > 180 then a = a - 360 end
    return a
end

return util
