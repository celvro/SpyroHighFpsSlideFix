-- Keeps Spyro's unrounded velocity and the ground it covers; also 30 FPS braking, sliding along walls and stepping onto
-- bevelled edges (docs/findings/sliding-walking.md, braking.md, charge-wall-stall.md, char-bentley.md).

local config = require("config")
local lattice = require("lib.lattice")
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

-- As `walls`, up to WalkableFloorZ: a bevelled edge is too steep to walk on but no wall.
local steps = { normals = {}, count = 0, lowestZ = math.huge, walkableZ = 0.7 }

-- The unrounded velocity of the previous frame.
local tracked, tx, ty, tz = false, 0, 0, 0
-- The current 1/30 s braking step: its velocity and the time left in it.
local b30 = { on = false, x = 0, y = 0, left = 0 }
-- While the stick is held, the 1/30 s step a 30 FPS frame would be in: its velocity and the time left in it.
local s30 = { on = false, x = 0, y = 0, left = 0 }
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

-- The controller's PathFollowingComponent.
local path = { component = nil, class = nil, active = false, failed = false }

-- RequestedVelocity while path following moves him, else nil. It stays set after the move, so the status decides.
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

-- Called for every blocking hit of a move, step-up and slide sweeps included.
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

-- Still into an earlier wall afterwards is a corner: 0.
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

-- StepUp with forward moves doubling from `first` to `last`; keeps the first that lands on walkable floor, else puts him back.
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
    -- Judged by Time: this UE4SS build reads bBlockingHit and bStartPenetrating as the whole byte.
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
-- Ground a 30 FPS frame covers beyond this frame's move: it moves at the velocity it ends with, so a start leads.
local function startLead(cmc, accel, px, py, bx, by, dt, continuing)
    if not continuing then s30.x, s30.y, s30.left = px, py, 0 end
    s30.on = true
    local lx, ly, t = 0, 0, 0
    while s30.left <= dt do
        local part = s30.left - t
        lx, ly = lx + (s30.x - bx) * part, ly + (s30.y - by) * part
        t = s30.left
        s30.x, s30.y = movement.calcWalkingVelocity(cmc, s30.x, s30.y, accel.X, accel.Y, REFERENCE_DT)
        s30.left = s30.left + REFERENCE_DT
    end
    s30.left = s30.left - dt
    return lx + (s30.x - bx) * (dt - t), ly + (s30.y - by) * (dt - t)
end

local function headingInto(dx, dy, count)
    local normals = steps.normals
    for i = 1, count * 2, 2 do
        if dx * normals[i] + dy * normals[i + 1] < -STEP_INTO then return true end
    end
    return false
end

-- Returns the velocity this frame's move used when the model followed it exactly, for the grid carry,
-- and while the stick is held the ground a 30 FPS frame would have covered beyond it.
local function step(ctx)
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
    local brakingOn, leading = b30.on, s30.on -- each path below that keeps a model on says so again
    b30.on, s30.on = false, false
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
    -- Path following has no input acceleration, but isn't braking.
    local request = braking and config.FIX_WALKING_ACCELERATION and pathRequest(ctx.pc, cmc) or nil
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

    -- Keep the engine's velocity when it is already faster: a hit late in the frame.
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

    -- unbrake inverts a single engine braking step, so longer frames are left to the engine.
    if config.FIX_BRAKING_30FPS and quantized and braking and not request and wallCount == 0
        and util.aboveReferenceFps(dt) and dt <= movement.MAX_BRAKING_STEP then
        if not brakingOn then
            -- This frame already moved at the engine's speed: cut the step short by the extra distance.
            b30.x, b30.y = movement.brake(cmc, px, py, REFERENCE_DT)
            b30.left = REFERENCE_DT
            local first = math.sqrt(b30.x * b30.x + b30.y * b30.y)
            if first > 0 then
                b30.left = b30.left - (math.sqrt(bx * bx + by * by) / first - 1) * dt
            end
        end
        b30.left = b30.left - dt
        while b30.left <= 0 and (b30.x ~= 0 or b30.y ~= 0) do
            -- The part of this frame past the step's end went at the old speed.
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
        return bx, by
    end

    if quantized then
        if vx ~= bx or vy ~= by or vz ~= bz then
            setVelocity(cmc, bx, by, bz)
        end
        if bx == 0 and by == 0 and bz == 0 then tracked = false else track(bx, by, bz) end
        if config.FIX_WALK_START_30FPS and not braking and util.aboveReferenceFps(dt) then
            return bx, by, startLead(cmc, accel, px, py, bx, by, dt, leading)
        end
        return bx, by
    else
        -- Something other than quantization changed the velocity (collision, script): follow the engine.
        track(vx, vy, vz)
    end
end

local carry = lattice.new()

function fix.update(ctx)
    local mx, my, lx, ly = step(ctx)
    if mx and (config.FIX_WALK_LATTICE or lx) and util.aboveReferenceFps(ctx.dt) then
        lattice.carry(carry, ctx.pawn, mx, my, ctx.dt, lx, ly, config.FIX_WALK_LATTICE)
    else
        lattice.reset(carry)
    end
end

function fix.reset()
    tracked, s30.on = false, false
    lattice.reset(carry)
end

return fix
