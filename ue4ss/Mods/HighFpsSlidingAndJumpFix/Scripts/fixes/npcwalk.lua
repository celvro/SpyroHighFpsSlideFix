-- Keeps the unrounded velocity of every NPC whose moves from rest round away at this framerate, and gives one that an
-- edge blocks its time in 30 FPS portions (docs/findings/npc-stalls.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local movement = require("lib.movement")
local util = require("lib.util")

local MOVE_WALKING, MOVE_NAV_WALKING = util.MOVE_WALKING, util.MOVE_NAV_WALKING
local PHASMID_CHARACTER = "/Script/Phasmid.PhasmidCharacter" -- every NPC and enemy derives from this
local MIN_LOGGED_STINT = 0.05  -- seconds; shorter stretches are not logged
local LOGGED_STINTS = 2        -- stints logged per class (then only the 30 FPS portions are)
-- At risk: the first frame from rest moves under this many position steps, or rounding can shift the moment it
-- reaches its speed by more than half a 30 FPS frame.
local RISK_STEPS = 2
local MAX_START_ERROR = util.REFERENCE_DT / 2
local RISK_RECHECK = 0.25      -- seconds between looks at a walker that is not at risk at this framerate
-- Between looks at an idle or cruising walker; shorter doubles the cost without starting any walk sooner than 30 FPS.
local IDLE_RECHECK = util.REFERENCE_DT
local HELD_WATCH = 0.25        -- seconds a walker below its cap is watched every frame once something seems to hold it
local CRUISE_SHARE = 0.98      -- share of the asked speed that counts as walking at it
local CRUISE_DROP = 0.75       -- a cruising walker that slows under this share of its speed is checked again
local COAST_MAX = 3            -- seconds; a walker still moving unasked after this is carried, not braking
-- The 30 FPS portions, as in fixes/lizard.lua.
local ASKED_BEFORE_JUDGING = 0.1 -- seconds of asking before slow progress counts (2048 reaches 100 in 0.05 s)
local BLOCKED_FRAMES = 3       -- slow frames in a row before the portions start
local SILENT_DILATION = 1e-3   -- time scale for the ticks in between (0 could divide by zero)
local MOVED_SHARE = 0.25       -- share of a 30 FPS move a portion must cover to count as moving
local GOOD_PORTIONS = 2        -- moving portions in a row that give normal time back
local JUDGE_FRAMES = 2         -- frames a portion is given to show up as displacement
local MAX_STEPPING = 3         -- seconds of portions before giving its time back anyway
local MAX_STUCK = 1            -- seconds without a moving portion: 30 FPS would not get past this either
local SAME_WAY = 0.87          -- cosine of the turn (30 deg) after which a walker given up on is tried again

local fix = { name = "NPC walk fix", enabled = config.FIX_NPC_WALK, failed = false }

-- Classes another fix module corrects.
fix.OWNED_ELSEWHERE = {
    BP_Sheila_SP3NPC_Buzz_C = "sheila.lua",
    BP_CBS3002_Buzz2_C = "buzz.lua",
    BP_CBS3002_Buzz2_LS326_C = "buzz.lua",
    BP_LavaLizard_C = "lizard.lua",
}

local classes = {} -- class name -> { name, skip, stints, logged }
local entries = {} -- actor address -> per-walker state (resolve() builds it)
local pending = {} -- characters reported by NotifyOnNewObject, resolved on the tick
local now = 0      -- sum of the frames' world deltas, for each walker's time since it was last looked at
local VELOCITY = { X = 0, Y = 0, Z = 0 }

local function endStint(e)
    local tracked = e.tracked
    if not tracked then return end
    e.tracked = nil
    local s = tracked.stats
    if s.written + s.followed == 0 or s.time < MIN_LOGGED_STINT then return end
    local cls = e.cls
    cls.stints = cls.stints + 1
    if cls.stints > LOGGED_STINTS then return end
    log("%s: %s walked %.2fs (%d frames, %d moving), %d written, %d followed the engine%s",
        fix.name, cls.name, s.time, s.frames, s.requested, s.written, s.followed,
        cls.stints == LOGGED_STINTS and " (no more lines for this class)" or "")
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

-- The frame time below which rounding spoils this walker's moves from rest. Read again at every look: Blueprints
-- change both values.
local function updateRisk(e, cmc)
    local accel = cmc.MaxAcceleration
    if accel <= 0 then
        e.riskDt = 0
        return
    end
    -- Each frame's gain is rounded by up to half a step, always the same way.
    local steps = math.max(RISK_STEPS, cmc.MaxWalkSpeed / (2 * accel * MAX_START_ERROR))
    e.riskDt = math.sqrt(steps * e.step / accel)
end

local function logRisk(e, cmc)
    if e.cls.logged then return end
    e.cls.logged = true
    if e.riskDt > 0 then
        log("%s: %s (acceleration %.0f, step 1/%.0f) corrected above %.0f FPS", fix.name, e.cls.name, cmc.MaxAcceleration,
            1 / e.step, math.max(1 / e.riskDt, 30))
    else
        log("%s: %s has no acceleration (moved some other way): never corrected", fix.name, e.cls.name)
    end
end

-- Already given up on, and still asked to go the same way.
local function refused(e, request)
    local way = e.noStep
    if not way then return false end
    if request then
        local x, y = request.X, request.Y
        if way.X * x + way.Y * y > SAME_WAY * math.sqrt((way.X * way.X + way.Y * way.Y) * (x * x + y * y)) then return true end
    end
    e.noStep = nil
    return false
end

-- Asked to walk and hardly moving. Rounding can't do that below the cap, but an edge can.
local function held(e, cmc, request)
    if refused(e, request) or not request then return false end
    local vel = cmc.Velocity
    return math.sqrt(vel.X * vel.X + vel.Y * vel.Y) < MOVED_SHARE * requestedSpeed(cmc, request)
end

-- Normal time back, if this fix is the one that set it (something else may have taken it over).
local function release(e)
    local s = e.stepping
    if not s then return end
    e.stepping = nil
    local cleared = s.good >= GOOD_PORTIONS
    if not cleared then e.noStep = s.way end -- not again until its AI stops asking or turns
    if e.actor:IsValid() and e.actor.CustomTimeDilation == s.written then e.actor.CustomTimeDilation = 1 end
    log("%s: %s stepped for %.3fs, %d portions (%d moved), %s", fix.name, e.cls.name, s.time, s.portions,
        s.moved, cleared and "cleared" or "given up")
end

-- While stepping: judge the last portion, then write the next tick's time scale.
local function step(e, actor, cmc, moved, dt)
    local s = e.stepping
    if actor.CustomTimeDilation ~= s.written then
        s.written = nil -- someone else's now: leave it to them
        return release(e)
    end
    s.time, s.stuck = s.time + dt, s.stuck + dt
    -- The tick after a portion was written spends it.
    if s.judge > 0 then
        if moved >= MOVED_SHARE * util.REFERENCE_DT * cmc.MaxWalkSpeed then
            s.judge, s.good, s.moved = 0, s.good + 1, s.moved + 1
            s.stuck, s.way.X, s.way.Y = 0, e.last.X, e.last.Y
            if s.good >= GOOD_PORTIONS then return release(e) end
        else
            s.judge = s.judge - 1
            if s.judge == 0 then s.good = 0 end
        end
    end
    if s.time > MAX_STEPPING or s.stuck > MAX_STUCK then return release(e) end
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

local function movementOf(e, elapsed)
    local cmc = e.cmc
    if cmc and cmc:IsValid() then return cmc end
    cmc = e.actor.CharacterMovement
    e.age = e.age + elapsed
    if e.age >= CMC_SETTLE and cmc:IsValid() and cmc.MovementMode ~= 0 then e.cmc = cmc end
    return cmc
end

-- AnalogInputModifier is a float; reading the Acceleration struct allocates.
local useModifier = nil -- decided on the first call
local function noInput(cmc)
    if useModifier == nil then
        local ok, value = pcall(function() return cmc.AnalogInputModifier end)
        useModifier = ok and type(value) == "number"
        log("%s: idle test reads %s", fix.name, useModifier and "AnalogInputModifier" or "Acceleration")
    end
    if useModifier then return cmc.AnalogInputModifier == 0 end
    local accel = cmc.Acceleration
    return accel.X == 0 and accel.Y == 0
end

-- Drop whatever was going on and look again after `wait`.
local function rest(e, wait)
    release(e)
    endStint(e)
    e.x, e.cruise, e.heldFor, e.blocked, e.asked = nil, nil, nil, 0, 0
    e.wait = wait
end

-- realDt: the frame's undilated length. elapsed: time since this walker's last look.
local function correct(e, realDt, elapsed)
    local actor = e.actor
    local cmc = movementOf(e, elapsed)
    if not cmc:IsValid() then return rest(e, IDLE_RECHECK) end
    if not util.aboveReferenceFps(realDt) then return rest(e, RISK_RECHECK) end
    local request, requestRead = nil, false
    if e.riskDt and not e.tracked and not e.stepping then updateRisk(e, cmc) end
    if e.riskDt and realDt >= e.riskDt and not e.stepping then
        if not e.heldFor then
            request, requestRead = liveRequest(e, cmc), true
            if e.riskDt == 0 or not held(e, cmc, request) then return rest(e, RISK_RECHECK) end
            e.heldFor = 0
        end
        e.heldFor = e.heldFor + realDt
        if e.heldFor > HELD_WATCH then return rest(e, RISK_RECHECK) end
    end
    local mode
    if e.offMode then
        mode = cmc.MovementMode
        if mode ~= MOVE_WALKING and mode ~= MOVE_NAV_WALKING then return rest(e, IDLE_RECHECK) end
        e.offMode = nil
    end

    -- Most walkers stand still or cruise: property reads only, before the dearer function calls.
    if not e.tracked and not e.stepping and e.blocked == 0 and e.riskDt then
        if e.cruise then
            local vel = cmc.Velocity
            -- A Blueprint that raises MaxWalkSpeed (Gulp's charge) makes it accelerate again.
            if vel.X * vel.X + vel.Y * vel.Y >= (CRUISE_DROP * e.cruise) ^ 2 and cmc.MaxWalkSpeed <= e.cruiseMax then
                e.wait = IDLE_RECHECK - realDt
                return
            end
            e.cruise, e.x = nil, nil -- slowing down: watch it every frame again
        else
            if not requestRead then request, requestRead = liveRequest(e, cmc), true end
            if not request and noInput(cmc) then
                -- Unasked but moving: braking rounds away like a start from rest.
                local vel = cmc.Velocity
                local still = vel.X == 0 and vel.Y == 0
                if still or e.coasted then
                    if still then e.coasted = nil end
                    e.asked, e.x, e.noStep = 0, nil, nil
                    -- Counting this frame, so a frame of IDLE_RECHECK or longer looks again next frame.
                    e.wait = IDLE_RECHECK - realDt
                    return
                end
            else
                e.coasted = nil
            end
        end
    end
    if not mode then
        mode = cmc.MovementMode
        if mode ~= MOVE_WALKING and mode ~= MOVE_NAV_WALKING then
            e.offMode = true
            return rest(e, IDLE_RECHECK)
        end
    end
    if not cmc:IsComponentTickEnabled() or actor:IsPlayingRootMotion() then return rest(e, IDLE_RECHECK) end
    local loc = actor:K2_GetActorLocation()
    if not e.tracked and not e.stepping then
        e.step = math.max(movement.floatSpacing(loc.X), movement.floatSpacing(loc.Y))
        updateRisk(e, cmc)
        logRisk(e, cmc)
        if realDt >= e.riskDt and not e.heldFor then return rest(e, RISK_RECHECK) end
    end
    local moved = e.x and math.sqrt((loc.X - e.x) ^ 2 + (loc.Y - e.y) ^ 2) or nil
    e.x, e.y = loc.X, loc.Y
    if not requestRead then request = liveRequest(e, cmc) end
    e.asked = request and e.asked + realDt or 0
    local noStep = refused(e, request)

    if e.stepping then
        step(e, actor, cmc, moved or 0, realDt)
        if e.stepping then return end
        e.tracked = nil -- carry on from whatever velocity the engine has now
    elseif request and not noStep and actor.CustomTimeDilation == 1 and moved
        and e.asked > ASKED_BEFORE_JUDGING and moved < MOVED_SHARE * expectedSpeed(e.asked, cmc, requestedSpeed(cmc, request)) * realDt then
        -- It may creep along the edge, so any slow frame counts, not only still ones.
        e.blocked = e.blocked + 1
        if e.blocked >= BLOCKED_FRAMES then
            e.blocked = 0
            endStint(e)
            -- It has already lost BLOCKED_FRAMES frames: the first portion is due now.
            e.stepping = { owed = util.REFERENCE_DT, judge = 0, good = 0, portions = 0, moved = 0, time = 0, stuck = 0, written = 1,
                asked = e.asked, way = { X = request.X, Y = request.Y } }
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
        if vx == 0 and vy == 0 and not request and ax == 0 and ay == 0 then
            e.wait = IDLE_RECHECK - realDt
            return
        end
        e.tracked = { x = vx, y = vy, stats = { time = 0, frames = 0, requested = 0, written = 0, followed = 0 } }
        if vx ~= 0 or vy ~= 0 then return end
    end
    local tracked = e.tracked
    local dt = realDt * actor.CustomTimeDilation
    local s = tracked.stats
    s.time, s.frames = s.time + dt, s.frames + 1
    if request then s.requested = s.requested + 1 end
    if request or ax ~= 0 or ay ~= 0 then
        tracked.coast = 0
    else
        tracked.coast = (tracked.coast or 0) + dt
        if tracked.coast > COAST_MAX then
            e.coasted = true
            endStint(e)
            e.wait = IDLE_RECHECK - realDt
            return
        end
    end
    if not util.aboveReferenceFps(dt) then
        tracked.x, tracked.y = vx, vy
        return
    end

    local px, py
    if request then px, py = movement.calcRequestedWalkingVelocity(cmc, tracked.x, tracked.y, request, dt) end
    if not px then px, py = movement.calcWalkingVelocity(cmc, tracked.x, tracked.y, ax, ay, dt) end

    local spacing = movement.floatSpacing
    local tolerance = math.max(spacing(loc.X), spacing(loc.Y), spacing(loc.Z)) / dt * 1.01
    if math.abs(vx - px) <= tolerance and math.abs(vy - py) <= tolerance and math.abs(vz) <= tolerance then
        if vx ~= px or vy ~= py or vz ~= 0 then
            VELOCITY.X, VELOCITY.Y = px, py
            cmc.Velocity = VELOCITY
            s.written = s.written + 1
        end
        tracked.x, tracked.y = px, py
        -- A slower accelerator would lock a few units under its speed, so it stays tracked.
        if request and cmc.MaxAcceleration * dt * dt >= e.step / 2 then
            local speed = requestedSpeed(cmc, request)
            if speed > 0 and px * px + py * py >= (CRUISE_SHARE * speed) ^ 2 then
                endStint(e)
                e.cruise, e.cruiseMax = speed, cmc.MaxWalkSpeed
                e.wait = IDLE_RECHECK - realDt
                return
            end
        end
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
            local name = actor:GetClass():GetFName():ToString()
            local cls = classes[name]
            if not cls then
                cls = { name = name, skip = fix.OWNED_ELSEWHERE[name], stints = 0 }
                classes[name] = cls
            end
            if not cls.skip then
                entries[actor:GetAddress()] = { actor = actor, cls = cls, last = { X = 0, Y = 0, Z = 0 },
                    blocked = 0, asked = 0, wait = 0, age = 0, seen = now }
            end
        end
    end
end

function fix.update(ctx)
    if #pending > 0 then resolve() end
    -- From the controller: a streamed-out walker can stay valid with no time passing.
    local pc = ctx and ctx.pc
    local shared = pc and pc:IsValid() and engine.worldDeltaSeconds(pc) or nil
    now = now + (shared or 0)
    -- The possessed pawn is walking.lua's.
    local pawn = ctx and ctx.pawn
    local pawnAddress = pawn and pawn:IsValid() and pawn:GetAddress() or nil
    for address, e in pairs(entries) do
        local wait = e.wait
        if shared and wait > 0 then
            e.wait = wait - shared
        elseif not e.actor:IsValid() then
            -- A level unload frees the actor; IsValid is the only safe question to ask a dead wrapper.
            entries[address] = nil
        elseif address == pawnAddress then
            rest(e, RISK_RECHECK)
        else
            local dt = shared or engine.worldDeltaSeconds(e.actor)
            local elapsed = shared and (now - e.seen) or dt
            e.seen = now
            correct(e, dt, elapsed)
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
