-- Walking velocity fix (sliding and acceleration)
--
-- Levels sit ~300,000 units from the world origin, where float32 positions have a 1/32 unit
-- spacing. UE 4.19's PhysWalking resets Velocity to (actual displacement / dt) after every
-- move, so velocity is quantized to multiples of (1/32)/dt: 4.5 at 144 FPS, 0.94 at 30.
--   * braking: above ~80 FPS a frame's braking removes less than half of that step, the
--     rounded move restores the old speed, and Spyro slides forever at a constant low speed.
--   * accelerating: a frame's 1000 * dt (6.9 at 144 FPS) of acceleration lands on 4.5 or 9, so
--     speeding up (e.g. starting a charge) runs at ~650 or ~1300 per second instead of 1000.
--   * scripted walks: path following (SimpleMoveToLocation, e.g. walking Spyro up to a freed
--     dragon) accelerates him through RequestedVelocity with no input. At ~500 FPS its first step
--     rounds to nothing and the walk starts late, then crawls at 100-200 instead of 268.
-- While walking without root motion, this keeps the unquantized velocity (same formula as
-- UCharacterMovementComponent::CalcVelocity, including ApplyRequestedMove while the controller's
-- PathFollowingComponent is moving) and writes it back whenever the engine's value only differs
-- by quantization. At low framerates the difference is negligible.
--
-- Braking like 30 FPS (FIX_BRAKING_30FPS)
--
-- The braking itself, rounding aside, depends on the framerate. ApplyVelocityBraking steps at most 1/33 s,
-- so a 30 FPS frame brakes in two 1/60 s steps of v * (1 - friction / 60) - deceleration / 60, harsher than
-- the near-continuous decay of a high framerate: from full speed Spyro stops in 8.9 units at 30 FPS and
-- 14.3 at 320, Sheila in 10.3 and 16.5 (docs/findings/braking.md). So above 30 FPS, while braking without
-- input, the velocity follows the 30 FPS frames: each 1/30 s step's velocity is the engine's braking over
-- 1/30 s from the last, and the velocity written back is the one that the engine's own braking next frame
-- turns into it (movement.unbrake). The frame that braking starts in, and each frame that crosses a step's
-- end, went partly at the wrong step's speed; the next step is shortened by that extra distance. A
-- collision (the engine's velocity off by more than rounding) or new input hands back to the engine.
--
-- Wall slide (FIX_WALL_SLIDE)
--
-- Sliding along a wall at high FPS, a frame's move is under a unit, and rounding it to the 1/32
-- lattice can leave the move and its slide both pointing into the wall: every sweep blocks at the
-- start, the displacement is 0, and PhysWalking sets Velocity to 0. From 0, each move is too short to
-- get anywhere, so Spyro stalls or locks against the wall until he turns away (charging, 2.3-35% of
-- wall frames at 320 FPS, none at 30). At 30 FPS the same move slides along the wall and keeps the
-- velocity's component along it. So above 30 FPS, when the engine leaves him slower than the predicted
-- velocity projected along the walls he hit this frame (from a ReceiveHit hook), that projection is
-- written instead.
--
-- Step-up onto bevelled edges (FIX_STEP_UP)
--
-- UE 4.19's StepUp lifts the capsule by MaxStepHeight (16), moves it forward by what is left of the
-- frame's move, then sweeps down, and reverts the whole step when that lands on an unwalkable surface
-- facing it. A step whose top edge is bevelled (Cloud Temples' ramp beam: a ~2.5 unit chamfer with
-- normal z 0.71, under WalkableFloorZ 0.819) is only climbed when the forward move carries the capsule
-- past the bevel: 3 units or more lands on the flat top, 2 or less lands on the bevel. At 30 FPS a
-- charge frame moves 15; above ~180 FPS it moves under 2.5, every step is reverted, the slide along
-- the edge leaves nothing, and Spyro stands charging against a lip half his capsule's radius high
-- (docs/findings/charge-wall-stall.md). So above 30 FPS, when a walking move heads into an unwalkable
-- surface it hit low enough to step onto, the step is tried again with forward moves doubling from this
-- frame's up to a 30 FPS frame's, and the first that lands on walkable floor is kept, as the 30 FPS move
-- would have. Nothing it lands on is kept: a failed retry puts him back where the engine left him.

local config = require("config")
local log = require("lib.log")
local lookup = require("lib.lookup")
local movement = require("lib.movement")
local util = require("lib.util")

local MIN_TICK_TIME = util.MIN_TICK_TIME
local MOVE_WALKING = util.MOVE_WALKING
local REFERENCE_DT = util.REFERENCE_DT
local HIT_FUNCTION = "/CharacterCommon/BaseClasses/BP_Base_Playable.BP_Base_Playable_C:ReceiveHit"
local MAX_WALL_HITS = 8     -- wall normals kept per frame
local WALL_MAX_NZ = 0.7     -- steeper than this counts as a wall (walkable floors are nz >= ~0.71)

local fix = { name = "walking velocity fix", enabled = true }

-- Walls Spyro's own moves hit since the last update: 2D unit normals, as flat x1, y1, x2, y2, ...
local walls = {
    normals = {}, count = 0,
    pawn = nil,        -- address of the pawn being fixed; hits on other actors are ignored
    registered = false, failed = false, retryIn = 0, lookups = 1,
}

-- Unwalkable surfaces the same moves hit, for the step-up: like `walls`, but up to WalkableFloorZ
-- (0.819 for Spyro) rather than WALL_MAX_NZ, since a bevelled edge is often between the two (0.707 on
-- Cloud Temples' beam), plus the lowest impact point among them.
local steps = { normals = {}, count = 0, lowestZ = math.huge, walkableZ = 0.7 }

-- The unquantized velocity carried from the previous frame, as scalars: this is set every frame
-- Spyro moves, and a table per frame is garbage for the collector to sweep up later. `tracked` is
-- false while there is nothing carried over (including after a move that ended at a standstill);
-- standing still ready to move is tracked at zero.
local tracked, tx, ty, tz = false, 0, 0, 0
-- Braking like 30 FPS (FIX_BRAKING_30FPS): the velocity of the current 1/30 s braking step and the time
-- left in it. `on` only while every frame since braking began followed the model.
local b30 = { on = false, x = 0, y = 0, left = 0 }
-- Written into by-value struct properties and out-params; reused for the same reason.
local VELOCITY = { X = 0, Y = 0, Z = 0 }
local REQUEST = { X = 0, Y = 0, Z = 0 }

local function setVelocity(cmc, x, y, z)
    VELOCITY.X, VELOCITY.Y, VELOCITY.Z = x, y, z
    cmc.Velocity = VELOCITY
end

local function track(x, y, z)
    tracked, tx, ty, tz = true, x, y, z
end

-- Path following (scripted walks): the controller's PathFollowingComponent and its class, whether a move
-- was active last frame (for the log), and failed after an error.
local path = { component = nil, class = nil, active = false, failed = false }

-- RequestedVelocity while the player controller's path following is moving Spyro (SimpleMoveToLocation,
-- e.g. walking him up to a freed dragon), else nil. The engine leaves RequestedVelocity set after the
-- move ends, so the path status decides; it's only queried while RequestedVelocity is nonzero.
-- Asking the status first instead was tried on 2026-09-19 to save the struct read on every walking
-- frame, and measured no better: a UFunction call costs about what a struct read does (see
-- docs/ue4ss.md), so the cheap nonzero test stays in front.
local function readPathRequest(pc, cmc)
    local request = cmc.RequestedVelocity
    if request.X == 0 and request.Y == 0 and request.Z == 0 then return nil end
    if not (path.component and path.component:IsValid()) then
        path.class = path.class or StaticFindObject("/Script/AIModule.PathFollowingComponent")
        local component = pc:GetComponentByClass(path.class)
        path.component = (component and component:IsValid()) and component or nil
    end
    -- EPathFollowingAction: 0 Error, 1 NoMove (idle), 2 DirectMove, 3 PartialPath, 4 PathToGoal.
    if not path.component or path.component:GetPathActionType() < 2 then return nil end
    -- Copied out of the engine's struct into a table of ours: the prediction reads it after other
    -- engine calls, and the reused table keeps that copy free of garbage.
    REQUEST.X, REQUEST.Y, REQUEST.Z = request.X, request.Y, request.Z
    return REQUEST
end

local function pathRequest(pc, cmc)
    if path.failed then return nil end
    -- Called every frame without input (including standing still), so no closure per call.
    local ok, result = pcall(readPathRequest, pc, cmc)
    if not ok then
        path.failed = true
        log("path following moves aren't predicted after error: %s", tostring(result))
        return nil
    end
    if (result ~= nil) ~= path.active then
        path.active = result ~= nil
        log("walking fix: path following move %s", path.active and "started" or "ended")
    end
    return result
end

-- Hooked on BP_Base_Playable's ReceiveHit, which the engine calls for every blocking hit of a move
-- (the move itself, step-up and slide sweeps). Only records normals (and the step-up's lowest impact
-- point); the update uses them.
local function onHit(context, myComp, other, otherComp, selfMoved, hitLocation, hitNormal)
    if not selfMoved:get() then return end
    if context:get():GetAddress() ~= walls.pawn then return end
    local n = hitNormal:get()
    local nx, ny, nz = n.X, n.Y, n.Z
    if nz >= steps.walkableZ then return end
    local size = math.sqrt(nx * nx + ny * ny)
    if size < 1e-3 then return end
    nx, ny = nx / size, ny / size
    if config.FIX_STEP_UP and steps.count < MAX_WALL_HITS then
        local i = steps.count * 2
        steps.normals[i + 1], steps.normals[i + 2] = nx, ny
        steps.count = steps.count + 1
        local z = hitLocation:get().Z -- ReceiveHit's HitLocation is the impact point
        if z < steps.lowestZ then steps.lowestZ = z end
    end
    if nz >= WALL_MAX_NZ or walls.count >= MAX_WALL_HITS then return end
    local i = walls.count * 2
    walls.normals[i + 1], walls.normals[i + 2] = nx, ny
    walls.count = walls.count + 1
end

-- A hook error would repeat every frame, so the first one turns the wall slide off.
local function onHitGuarded(...)
    if walls.failed then return end
    local ok, err = pcall(onHit, ...)
    if not ok then
        walls.failed = true
        walls.count = 0
        log("wall slide disabled after hook error: %s", tostring(err))
    end
end

-- The predicted velocity with its component into each wall hit this frame removed, the way
-- SlideAlongSurface redirects a move. Still into an earlier wall afterwards means a corner: 0.
local function slideAlongWalls(vx, vy, count)
    local normals = walls.normals
    for i = 1, count * 2, 2 do
        local into = vx * normals[i] + vy * normals[i + 1]
        if into < 0 then vx, vy = vx - into * normals[i], vy - into * normals[i + 1] end
    end
    for i = 1, count * 2, 2 do
        if vx * normals[i] + vy * normals[i + 1] < -1e-3 then return 0, 0 end
    end
    return vx, vy
end

-- Step-up retry (FIX_STEP_UP). Reused tables: a struct out-param must be emptied before every call.
local STEP_EDGE_REJECT = 0.15  -- SWEEP_EDGE_REJECT_DISTANCE: a landing this close to the capsule's rim is refused
local STEP_DOWN_EXTRA = 4.8    -- MAX_FLOOR_DIST * 2, added to the step-down sweep as StepUp does
local STEP_MIN_SPEED = 30      -- slower than this there is no step worth retrying
local STEP_INTO = 0.5          -- the move heads into the edge at least this much (cosine against its normal)
local STEP_HIT = {}
local STEP_TO = { X = 0, Y = 0, Z = 0 }
local capsule = { pawn = nil, radius = 0, halfHeight = 0 }

local function sweepTo(pawn, x, y, z, sweep)
    STEP_TO.X, STEP_TO.Y, STEP_TO.Z = x, y, z
    pawn:K2_SetActorLocation(STEP_TO, sweep, util.clearHit(STEP_HIT), false)
    return STEP_HIT
end

-- Tries StepUp's lift, forward move and step-down with forward moves doubling from `first` to `last`
-- along (dx, dy), for hits whose lowest impact point was at height `lowest`. Keeps the first that lands
-- on walkable floor within MaxStepHeight and returns true; otherwise puts him back and returns false.
local function retryStepUp(pawn, cmc, dx, dy, first, last, lowest)
    local address = pawn:GetAddress()
    if capsule.pawn ~= address then
        local component = pawn.CapsuleComponent
        capsule.pawn, capsule.radius, capsule.halfHeight = address, component.CapsuleRadius, component.CapsuleHalfHeight
    end
    local stepHeight, walkableZ = cmc.MaxStepHeight, cmc.WalkableFloorZ
    local loc = pawn:K2_GetActorLocation()
    local x0, y0, z0 = loc.X, loc.Y, loc.Z
    local floorZ = z0 - capsule.halfHeight
    -- Only a lip he could step onto: above his feet, below MaxStepHeight.
    if lowest <= floorZ or lowest - floorZ > stepHeight then return false end
    local rim = math.max(capsule.radius - STEP_EDGE_REJECT, STEP_EDGE_REJECT)
    -- Sweep results are judged by Time, not the flags: bBlockingHit and bStartPenetrating are one-bit
    -- fields sharing a byte, and this UE4SS build reads each as the whole byte, so any blocking hit also
    -- reads as penetrating. Time is 1 for a clear sweep and 0 for one that starts inside something.
    local d = first
    while true do
        local up = sweepTo(pawn, x0, y0, z0 + stepHeight, true)
        if up.Time == 0 then break end -- stuck under something
        local lifted = pawn:K2_GetActorLocation()
        local ux, uy, uz = lifted.X, lifted.Y, lifted.Z
        local fwd = sweepTo(pawn, ux + dx * d, uy + dy * d, uz, true)
        if fwd.Time == 1 then
            local down = sweepTo(pawn, ux + dx * d, uy + dy * d, uz - stepHeight - STEP_DOWN_EXTRA, true)
            if down.Time > 0 and down.Time < 1 then
                local impact, normal = down.ImpactPoint, down.ImpactNormal
                local at = pawn:K2_GetActorLocation()
                local ox, oy = impact.X - at.X, impact.Y - at.Y
                -- StepUp's own tests: walkable, no higher than MaxStepHeight, not on the capsule's rim.
                if normal.Z >= walkableZ and impact.Z > floorZ and impact.Z - floorZ <= stepHeight
                    and ox * ox + oy * oy <= rim * rim then
                    return true
                end
            end
        end
        sweepTo(pawn, x0, y0, z0, false)
        if d >= last then break end
        d = math.min(d * 2, last)
    end
    sweepTo(pawn, x0, y0, z0, false)
    return false
end

local stepFailed = false

-- Whether (dx, dy) heads into any unwalkable surface hit this frame, rather than along it.
local function headingInto(dx, dy, count)
    local normals = steps.normals
    for i = 1, count * 2, 2 do
        if dx * normals[i] + dy * normals[i + 1] < -STEP_INTO then return true end
    end
    return false
end

function fix.update(ctx)
    local pawn, cmc, dt = ctx.pawn, ctx.cmc, ctx.dt
    -- Hits since the last update belong to the move that produced ctx.vel; start collecting afresh.
    local wallCount, stepCount = walls.count, steps.count
    local lowestStepZ = steps.lowestZ
    walls.count, steps.count, steps.lowestZ = 0, 0, math.huge
    local address = pawn:GetAddress()
    if walls.pawn ~= address then
        walls.pawn = address
        steps.walkableZ = math.max(cmc.WalkableFloorZ, WALL_MAX_NZ)
    end
    if config.FIX_WALL_SLIDE or config.FIX_STEP_UP then
        -- Registered as both the pre and the post callback: this UE4SS build only calls one for Blueprints.
        lookup.registerBlueprintHook(walls, HIT_FUNCTION, onHitGuarded, onHitGuarded, "wall slide")
    end
    local brakingOn = b30.on -- each path below that keeps the model on says so again
    b30.on = false
    if ctx.mode ~= MOVE_WALKING then tracked = false return end
    local vel = ctx.vel
    local vx, vy, vz = vel.X, vel.Y, vel.Z
    local stopped = vx == 0 and vy == 0 and vz == 0
    -- Standing still without input: skip the engine calls below. A move that starts here is predicted from zero.
    if stopped and not config.FIX_WALKING_ACCELERATION then
        tracked = false
        return
    end
    local accel = cmc:GetCurrentAcceleration()
    local braking = accel.X == 0 and accel.Y == 0 and accel.Z == 0
    -- Path following moves Spyro through RequestedVelocity with zero input acceleration, which isn't braking:
    -- predicting braking held him in place (at 144 FPS the first step is 4.5 per axis, within the tolerance
    -- of 0). The engine's own path move breaks down at high FPS too: at ~550 FPS its first step rounds to
    -- nothing and its velocity locks to the position lattice, so predict it like input acceleration.
    local request = braking and config.FIX_WALKING_ACCELERATION and pathRequest(ctx.pc, cmc) or nil
    -- Zero velocity with input still has to be predicted: above ~250 FPS the first frame's move
    -- (MaxAcceleration * dt^2) rounds to nothing, the engine resets velocity to 0, and Spyro never starts moving.
    if stopped and braking and not request then
        track(0, 0, 0)
        return
    end
    local handled = (braking or config.FIX_WALKING_ACCELERATION) and not pawn:IsPlayingRootMotion()

    if not handled or not tracked or dt < MIN_TICK_TIME then
        if handled then track(vx, vy, vz) else tracked = false end
        return
    end

    local px, py = tx, ty -- the carried velocity the prediction starts from
    local bx, by
    if request then
        bx, by = movement.calcRequestedWalkingVelocity(cmc, px, py, request, dt)
    end
    if not bx then
        bx, by = movement.calcWalkingVelocity(cmc, px, py, accel.X, accel.Y, dt)
    end
    local bz = 0

    local tolerance = movement.quantizationTolerance(pawn, dt)

    -- Blocked by a low edge above 30 FPS: step onto it the way a 30 FPS frame's longer move would.
    if stepCount > 0 and config.FIX_STEP_UP and not stepFailed and util.aboveReferenceFps(dt) then
        local speed = math.sqrt(bx * bx + by * by)
        if speed >= STEP_MIN_SPEED and headingInto(bx / speed, by / speed, stepCount) then
            local ok, stepped = pcall(retryStepUp, pawn, cmc, bx / speed, by / speed, speed * dt, speed * util.REFERENCE_DT, lowestStepZ)
            if not ok then
                stepFailed = true
                log("step-up retry disabled after error: %s", tostring(stepped))
            elseif stepped then
                setVelocity(cmc, bx, by, 0)
                track(bx, by, 0)
                return
            end
        end
    end

    -- Hit a wall above 30 FPS: slide the prediction along it, and keep that unless the engine's
    -- velocity is already faster (a hit late in the frame, which moved him most of the way).
    if wallCount > 0 and config.FIX_WALL_SLIDE and util.aboveReferenceFps(dt) then
        local sx, sy = slideAlongWalls(bx, by, wallCount)
        local slower = vx * vx + vy * vy < sx * sx + sy * sy
        if slower or (math.abs(vx - sx) <= tolerance and math.abs(vy - sy) <= tolerance and math.abs(vz) <= tolerance) then
            if vx ~= sx or vy ~= sy or vz ~= 0 then
                setVelocity(cmc, sx, sy, 0)
            end
            if sx == 0 and sy == 0 then tracked = false else track(sx, sy, 0) end
            return
        end
    end

    local quantized = math.abs(vx - bx) <= tolerance and math.abs(vy - by) <= tolerance and math.abs(vz - bz) <= tolerance

    -- Braking above 30 FPS: move at the velocity a 30 FPS frame would have for this 1/30 s step, and write
    -- back what the engine's own braking next frame turns into that velocity.
    -- Only for frames the engine brakes in one step (1/33 s or shorter): unbrake inverts a single step.
    -- Between 30 and 33 FPS the stop differs from 30 FPS by under half a unit; the engine keeps those.
    if config.FIX_BRAKING_30FPS and quantized and braking and not request and wallCount == 0
        and util.aboveReferenceFps(dt) and dt <= movement.MAX_BRAKING_STEP then
        if not brakingOn then
            -- Braking began this frame (from the carried velocity): the first 1/30 s step. This frame already
            -- moved at the engine's barely braked velocity, so the step is cut short by the extra distance.
            b30.x, b30.y = movement.brake(cmc, px, py, REFERENCE_DT)
            b30.left = REFERENCE_DT
            local first = math.sqrt(b30.x * b30.x + b30.y * b30.y)
            if first > 0 then
                b30.left = b30.left - (math.sqrt(bx * bx + by * by) / first - 1) * dt
            end
        end
        b30.left = b30.left - dt
        while b30.left <= 0 and (b30.x ~= 0 or b30.y ~= 0) do
            -- The part of this frame past the step's end went at the old step's speed: the new step is cut
            -- short by that extra distance, so the stop covers what 30 FPS frames do.
            local over = -b30.left
            local old = math.sqrt(b30.x * b30.x + b30.y * b30.y)
            b30.x, b30.y = movement.brake(cmc, b30.x, b30.y, REFERENCE_DT)
            b30.left = b30.left + REFERENCE_DT
            local new = math.sqrt(b30.x * b30.x + b30.y * b30.y)
            if new > 0 then b30.left = b30.left - (old - new) * over / new end
        end
        if b30.x == 0 and b30.y == 0 then
            if vx ~= 0 or vy ~= 0 or vz ~= 0 then setVelocity(cmc, 0, 0, 0) end
            track(0, 0, 0)
            return
        end
        local wx, wy = movement.unbrake(cmc, b30.x, b30.y, dt)
        setVelocity(cmc, wx, wy, 0)
        track(wx, wy, 0)
        b30.on = true
        return
    end

    if quantized then
        if vx ~= bx or vy ~= by or vz ~= bz then
            setVelocity(cmc, bx, by, bz)
        end
        if bx == 0 and by == 0 and bz == 0 then tracked = false else track(bx, by, bz) end
    else
        -- Something other than quantization changed the velocity (collision, script): follow the engine.
        track(vx, vy, vz)
    end
end

function fix.reset()
    tracked = false
end

return fix
