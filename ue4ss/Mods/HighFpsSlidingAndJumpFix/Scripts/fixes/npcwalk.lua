-- Keeps the listed NPCs' unrounded velocity, and gives one that an edge blocks its time in 30 FPS portions
-- (docs/findings/npc-stalls.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local movement = require("lib.movement")
local util = require("lib.util")

local MOVE_WALKING, MOVE_NAV_WALKING = util.MOVE_WALKING, util.MOVE_NAV_WALKING
local PHASMID_CHARACTER = "/Script/Phasmid.PhasmidCharacter" -- every NPC and enemy derives from this
local MIN_LOGGED_STINT = 0.05                                -- seconds; shorter stretches are not logged
-- The 30 FPS portions, as in fixes/lizard.lua.
local ASKED_BEFORE_JUDGING = 0.1 -- seconds of asking before slow progress counts (2048 reaches 100 in 0.05 s)
local BLOCKED_FRAMES = 3       -- slow frames in a row before the portions start
local SILENT_DILATION = 1e-3   -- time scale for the ticks in between (0 could divide by zero)
local MOVED_SHARE = 0.25       -- share of a 30 FPS move a portion must cover to count as moving
local GOOD_PORTIONS = 2        -- moving portions in a row that give normal time back
local JUDGE_FRAMES = 2         -- frames a portion is given to show up as displacement
local MAX_STEPPING = 10        -- seconds of portions before giving its time back anyway
-- Short enough to see a start inside the 30 FPS frame it falls in.
local IDLE_RECHECK = util.REFERENCE_DT / 4

local fix = { name = "NPC walk fix", enabled = config.FIX_NPC_WALK, failed = false }

-- Classes whose walks are corrected (exact class names).
fix.WALKERS = {
    CNS2140_SergeantTub_C = true, -- Zephyr, walking off the cannon after his first conversation
    -- Stone Hill rams
    BP_CES1015_Ram_C = true,
    -- Gulp
    BP_CBS2002_Gulp_C = true,
    -- Hunter on the skateboard: slides on after braking
    BP_CNS3707_HunterSkater_C = true,
}

local entries = {} -- actor address -> { actor, class, tracked = { x, y, stats } | nil, last = { X, Y, Z } }
local pending = {} -- characters reported by NotifyOnNewObject, resolved on the tick
local VELOCITY = { X = 0, Y = 0, Z = 0 }

local function endStint(e)
    local tracked = e.tracked
    if not tracked then return end
    e.tracked = nil
    local s = tracked.stats
    if s.written + s.followed == 0 or s.time < MIN_LOGGED_STINT then return end
    log("%s: %s walked %.2fs (%d frames, %d moving), %d written, %d followed the engine",
        fix.name, e.class, s.time, s.frames, s.requested, s.written, s.followed)
end

-- The AI requests every frame and frame times differ, so an unchanged request is left over.
local function liveRequest(e, cmc)
    local request = cmc.RequestedVelocity
    local x, y, z = request.X, request.Y, request.Z
    local last = e.last
    local changed = x ~= last.X or y ~= last.Y or z ~= last.Z
    last.X, last.Y, last.Z = x, y, z
    if not changed or (x == 0 and y == 0 and z == 0) then return nil end
    return request
end

local function requestedSpeed(cmc, request)
    local size = math.sqrt(request.X * request.X + request.Y * request.Y)
    return math.min(cmc.MaxWalkSpeed, size)
end

-- What 30 FPS would have reached by now, accelerating from rest.
local function expectedSpeed(asked, cmc, speed)
    return math.min(speed, cmc.MaxAcceleration * math.max(asked, util.REFERENCE_DT))
end

-- Normal time back, if this fix is the one that set it (something else may have taken it over).
local function release(e)
    local s = e.stepping
    if not s then return end
    e.stepping = nil
    if e.actor:IsValid() and e.actor.CustomTimeDilation == s.written then e.actor.CustomTimeDilation = 1 end
    log("%s: %s stepped for %.3fs, %d portions (%d moved), %s", fix.name, e.class, s.time, s.portions,
        s.moved, s.good >= GOOD_PORTIONS and "cleared" or "given up")
end

-- While stepping: judge the last portion, then write the next tick's time scale.
local function step(e, actor, cmc, moved, dt)
    local s = e.stepping
    if actor.CustomTimeDilation ~= s.written then
        s.written = nil -- someone else's now: leave it to them
        return release(e)
    end
    s.time = s.time + dt
    -- The tick after a portion was written spends it.
    if s.judge > 0 then
        if moved >= MOVED_SHARE * util.REFERENCE_DT * cmc.MaxWalkSpeed then
            s.judge, s.good, s.moved = 0, s.good + 1, s.moved + 1
            if s.good >= GOOD_PORTIONS then return release(e) end
        else
            s.judge = s.judge - 1
            if s.judge == 0 then s.good = 0 end
        end
    end
    if s.time > MAX_STEPPING then return release(e) end
    s.owed = s.owed + dt
    local scale = SILENT_DILATION
    if s.owed >= util.REFERENCE_DT - 1e-4 then
        s.owed = math.max(s.owed - util.REFERENCE_DT, 0)
        scale = util.REFERENCE_DT / dt
        s.portions, s.judge = s.portions + 1, JUDGE_FRAMES
        -- A portion from a standstill is too short to clear the edge: start it at the walking speed.
        local rx, ry = e.last.X, e.last.Y
        local size = math.sqrt(rx * rx + ry * ry)
        if size > 0 then
            local speed = expectedSpeed(s.asked + s.time, cmc, math.min(cmc.MaxWalkSpeed, size))
            VELOCITY.X, VELOCITY.Y = rx / size * speed, ry / size * speed
            cmc.Velocity = VELOCITY
        end
    end
    actor.CustomTimeDilation = scale
    -- Read back what the float property kept, so the takeover test compares exactly.
    s.written = actor.CustomTimeDilation
end

-- A streamed-in walker's component can be replaced after its first frame, so it is cached only later.
local CMC_SETTLE = 0.5 -- seconds

local function movementOf(e, realDt)
    local cmc = e.cmc
    if cmc and cmc:IsValid() then return cmc end
    cmc = e.actor.CharacterMovement
    e.age = e.age + realDt
    if e.age >= CMC_SETTLE and cmc:IsValid() and cmc.MovementMode ~= 0 then e.cmc = cmc end
    return cmc
end

-- realDt: the frame's undilated length.
local function correct(e, realDt)
    local actor = e.actor
    local cmc = movementOf(e, realDt)
    local mode = cmc:IsValid() and cmc.MovementMode
    if mode ~= MOVE_WALKING and mode ~= MOVE_NAV_WALKING then
        release(e)
        e.x, e.idleWait = nil, 0
        return endStint(e)
    end
    -- Most walkers stand still: property reads only, before the dearer function calls.
    local request, requestRead = nil, false
    if not e.tracked and not e.stepping and e.blocked == 0 then
        if e.idleWait > 0 then
            e.idleWait = e.idleWait - realDt
            return
        end
        local vel = cmc.Velocity
        if vel.X == 0 and vel.Y == 0 then
            request, requestRead = liveRequest(e, cmc), true
            if not request then
                local accel = cmc.Acceleration
                if accel.X == 0 and accel.Y == 0 then
                    e.asked, e.x = 0, nil
                    -- Counting this frame, so a frame of IDLE_RECHECK or longer looks again next frame.
                    e.idleWait = IDLE_RECHECK - realDt
                    return
                end
            end
        end
    end
    if not cmc:IsComponentTickEnabled() or actor:IsPlayingRootMotion() then
        release(e)
        e.x = nil
        return endStint(e)
    end
    local loc = actor:K2_GetActorLocation()
    local moved = e.x and math.sqrt((loc.X - e.x) ^ 2 + (loc.Y - e.y) ^ 2) or nil
    e.x, e.y = loc.X, loc.Y
    if not requestRead then request = liveRequest(e, cmc) end
    -- How long its AI has been asking it to walk without a break (accelerating from rest is slow at first).
    e.asked = request and e.asked + realDt or 0

    if e.stepping then
        if not util.aboveReferenceFps(realDt) then return release(e) end
        step(e, actor, cmc, moved or 0, realDt)
        if e.stepping then return end
        e.tracked = nil -- carry on from whatever velocity the engine has now
    elseif request and util.aboveReferenceFps(realDt) and actor.CustomTimeDilation == 1 and moved
        and e.asked > ASKED_BEFORE_JUDGING and moved < MOVED_SHARE * expectedSpeed(e.asked, cmc, requestedSpeed(cmc, request)) * realDt then
        -- He may creep along the edge, so any slow frame counts, not only still ones.
        e.blocked = e.blocked + 1
        if e.blocked >= BLOCKED_FRAMES then
            e.blocked = 0
            endStint(e)
            -- It has already lost BLOCKED_FRAMES frames: the first portion is due now.
            e.stepping = { owed = util.REFERENCE_DT, judge = 0, good = 0, portions = 0, moved = 0, time = 0, written = 1,
                asked = e.asked }
            step(e, actor, cmc, 0, realDt)
            return
        end
    else
        e.blocked = 0
    end

    local vel = cmc.Velocity
    local vx, vy, vz = vel.X, vel.Y, vel.Z
    local accel = not request and cmc:GetCurrentAcceleration() or nil
    local ax, ay = accel and accel.X or 0, accel and accel.Y or 0
    if not e.tracked then
        -- Standing still: start from zero, so a move that starts here is predicted from its first frame.
        if vx == 0 and vy == 0 and not request and ax == 0 and ay == 0 then return end
        e.tracked = { x = vx, y = vy, stats = { time = 0, frames = 0, requested = 0, written = 0, followed = 0 } }
        if vx ~= 0 or vy ~= 0 then return end
    end
    local tracked = e.tracked
    local dt = realDt * actor.CustomTimeDilation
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

    local tolerance = movement.quantizationTolerance(actor, dt)
    if math.abs(vx - px) <= tolerance and math.abs(vy - py) <= tolerance and math.abs(vz) <= tolerance then
        if vx ~= px or vy ~= py or vz ~= 0 then
            VELOCITY.X, VELOCITY.Y = px, py
            cmc.Velocity = VELOCITY
            s.written = s.written + 1
        end
        tracked.x, tracked.y = px, py
    else
        -- Something other than rounding changed its velocity (a wall, a script): follow the engine.
        tracked.x, tracked.y = vx, vy
        s.followed = s.followed + 1
    end
    if px == 0 and py == 0 and not request and ax == 0 and ay == 0 then endStint(e) end
end

-- Off the tick: the engine is still building a new actor.
local function resolve()
    for i = #pending, 1, -1 do
        local actor = pending[i]
        pending[i] = nil
        if actor:IsValid() then
            local class = actor:GetClass():GetFName():ToString()
            if fix.WALKERS[class] then
                entries[actor:GetAddress()] = { actor = actor, class = class, last = { X = 0, Y = 0, Z = 0 }, blocked = 0, asked = 0, idleWait = 0, age = 0 }
            end
        end
    end
end

function fix.update(ctx)
    if #pending > 0 then resolve() end
    -- From the controller: a streamed-out walker can stay valid with no time passing.
    local pc = ctx and ctx.pc
    local shared = pc and pc:IsValid() and engine.worldDeltaSeconds(pc) or nil
    for address, e in pairs(entries) do
        -- A level unload frees the actor; IsValid is the only safe question to ask a dead wrapper.
        if e.actor:IsValid() then
            correct(e, shared or engine.worldDeltaSeconds(e.actor))
        else
            entries[address] = nil
        end
    end
end

function fix.disable()
    for _, e in pairs(entries) do pcall(release, e) end
    entries, pending = {}, {}
end

if fix.enabled then
    NotifyOnNewObject(PHASMID_CHARACTER, function(object)
        if not fix.failed then pending[#pending + 1] = object end
    end)
end

return fix
