-- Keeps Sheila's unrounded velocity while she walks Buzz's arena (docs/findings/sheila-buzz-walk.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local movement = require("lib.movement")
local profiler = require("profiler")
local util = require("lib.util")

local MOVE_WALKING, MOVE_NAV_WALKING = util.MOVE_WALKING, util.MOVE_NAV_WALKING

local fix = { name = "Sheila walk fix", enabled = config.FIX_SHEILA_BUZZ_WALK, failed = false }

local hook = {
    class = "BP_Sheila_SP3NPC_Buzz_C",
    path = "/CPS3339_Sheila/Blueprints/BP_Sheila_SP3NPC_Buzz.BP_Sheila_SP3NPC_Buzz_C:ReceiveTick",
    hooked = nil, failures = 0, retryIn = 0, lookups = 1,
}

local tracked = nil      -- { x, y, stats }: unrounded velocity from the previous frame
local handledFrame = nil -- engine.frame of the last correction (pre and post both call the hook)
local lastRequest = { X = 0, Y = 0, Z = 0 } -- RequestedVelocity seen last frame
local MIN_LOGGED_STINT = 0.05              -- seconds; shorter stretches (braking tails) are not logged
local VELOCITY = { X = 0, Y = 0, Z = 0 }

local function endStint()
    if not tracked then return end
    local s = tracked.stats
    tracked = nil
    if s.written + s.followed == 0 or s.time < MIN_LOGGED_STINT then return end
    log("%s: walking %.2fs (%d frames, %d moving), %d written, %d followed the engine",
        fix.name, s.time, s.frames, s.requested, s.written, s.followed)
end

-- Her AI requests every frame and frame times differ, so an unchanged request is left over.
local function liveRequest(cmc)
    local request = cmc.RequestedVelocity
    local x, y, z = request.X, request.Y, request.Z
    local changed = x ~= lastRequest.X or y ~= lastRequest.Y or z ~= lastRequest.Z
    lastRequest.X, lastRequest.Y, lastRequest.Z = x, y, z
    if not changed or (x == 0 and y == 0 and z == 0) then return nil end
    return request
end

local function correct(sheila)
    if handledFrame == engine.frame then return end
    handledFrame = engine.frame
    local cmc = sheila.CharacterMovement
    local mode = cmc:IsValid() and cmc.MovementMode
    if (mode ~= MOVE_WALKING and mode ~= MOVE_NAV_WALKING) or not cmc:IsComponentTickEnabled()
        or sheila:IsPlayingRootMotion() then
        return endStint()
    end
    local vel = cmc.Velocity
    local vx, vy, vz = vel.X, vel.Y, vel.Z
    local request = liveRequest(cmc)
    local accel = not request and cmc:GetCurrentAcceleration() or nil
    local ax, ay = accel and accel.X or 0, accel and accel.Y or 0
    if not tracked then
        -- Standing still: start from zero, so a move that starts here is predicted from its first frame.
        if vx == 0 and vy == 0 and not request and ax == 0 and ay == 0 then return end
        tracked = { x = vx, y = vy, stats = { time = 0, frames = 0, requested = 0, written = 0, followed = 0 } }
        if vx ~= 0 or vy ~= 0 then return end
    end
    local dt = engine.worldDeltaSeconds(sheila) * sheila.CustomTimeDilation
    local s = tracked.stats
    s.time, s.frames = s.time + dt, s.frames + 1
    if request then s.requested = s.requested + 1 end
    if not util.aboveReferenceFps(dt) then
        tracked.x, tracked.y = vx, vy
        return
    end

    local px, py
    if request then px, py = movement.calcRequestedWalkingVelocity(cmc, tracked.x, tracked.y, request, dt) end
    if not px then px, py = movement.calcWalkingVelocity(cmc, tracked.x, tracked.y, ax, ay, dt) end

    local tolerance = movement.quantizationTolerance(sheila, dt)
    if math.abs(vx - px) <= tolerance and math.abs(vy - py) <= tolerance and math.abs(vz) <= tolerance then
        if vx ~= px or vy ~= py or vz ~= 0 then
            VELOCITY.X, VELOCITY.Y = px, py
            cmc.Velocity = VELOCITY
            s.written = s.written + 1
        end
        tracked.x, tracked.y = px, py
    else
        -- Something other than rounding changed her velocity (a wall, a script): follow the engine.
        tracked.x, tracked.y = vx, vy
        s.followed = s.followed + 1
    end
    if px == 0 and py == 0 and not request and ax == 0 and ay == 0 then endStint() end
end

local onTick = profiler.wrapHook("sheila", function(context)
    if fix.failed then return end
    local ok, err = pcall(correct, context:get())
    if not ok then
        fix.failed = true
        log("%s disabled after hook error: %s", fix.name, tostring(err))
    end
end)

function fix.update()
    local result = lookup.hookLevelFunction(hook, onTick, fix.name)
    if result == "hooked" then tracked = nil end
    if result == "failed" then fix.failed = true end
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", hook.class, hook)
end

return fix
