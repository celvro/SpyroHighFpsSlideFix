-- NPC walk fix (every walking NPC and enemy: moves from rest)
--
-- The cause (docs/findings/npc-stalls.md): in Walking and NavWalking UE 4.19 resets Velocity to
-- displacement / dt after each move, and levels stream onto the 300,000 grid, where a position moves in
-- steps of 1/32. A character starting from rest moves MaxAcceleration * dt^2 on its first frame; at high
-- FPS that is a fraction of a step, so it rounds to nothing (or to a step, a slow start), its velocity is
-- reset, and the next frame starts from rest again. Low-acceleration walkers are hit from ~150 FPS (the
-- Stone Hill rams, 512: 90% of walking speed in 0.44-0.46 s at ~250 FPS against 0.33 s at 30; Gulp, 500:
-- never charges at ~400), the default 2048 from ~300 (tools/Predict-Stalls.ps1 gives every class's cap,
-- docs/findings/stall-prediction.md).
--
-- Which characters: every PhasmidCharacter (all NPCs and enemies), decided per character from its own
-- movement values and position, with no class list. A walker is "at risk" at this frame's dt when its
-- first frame from rest moves less than RISK_STEPS position steps (MaxAcceleration * dt^2 < RISK_STEPS *
-- step, step being the float spacing of its coarser horizontal coordinate): below that, rounding takes a
-- quarter or more of each frame's gain. With step 1/32 that is above sqrt(16 * a) FPS: rams and Gulp from
-- ~90, sheep (1200) from 139, the default 2048 from 181 (the predictor's onset, where the first step rounds
-- to nothing, is sqrt(45 * a): this starts earlier, as the slow start does, and covers Tub's edge, measured
-- from 220 FPS). Below its cap a walker costs one comparison every RISK_RECHECK. Only classes owned by another fix
-- (Sheila in Buzz's fight, Buzz, the lava lizard) and the possessed pawn (walking.lua) are left out.
--
-- What it does, per at-risk walker, from the mod's tick:
--   rounding  While it starts walking, or brakes from speed with nothing asking it to move (Lost Fleet's
--             Hunter, MaxAcceleration 650 and braking 150, crept on at 14 units/s after a push at 320 FPS
--             where 30 FPS stopped him in 4.7 units, 2026-12-13), this keeps its unrounded velocity with the walking fix's model
--             (the requested move while its AI requests one, else input acceleration or braking) and
--             writes it back whenever the engine's velocity differs only by rounding, as the walking fix
--             does for Spyro. Once it walks at the asked speed it is "cruising": at speed a frame's
--             rounding is a few percent of the move and the acceleration wins it back, so it is only
--             looked at every IDLE_RECHECK until it slows to CRUISE_DROP of that speed.
--   the edge  Zephyr's Sergeant Tub (2026-11-18, 320 FPS): after one 4.4-unit move he sat at exactly the
--             same position for 720 frames with his AI requesting the move all along, the front of his
--             34-unit capsule at the edge of the turret's top. Every 0.03-unit move was blocked; a 30 FPS
--             move of 2-3 units carries him over it. So once a walker that has been asked to walk for
--             0.1 s covers under a quarter of the speed 30 FPS would have by now for a few frames in a
--             row, its time is given in 30 FPS portions -- the Skelos Badlands lizard's fix
--             (fixes/lizard.lua): CustomTimeDilation gives one tick in every 1/30 s a whole 30 FPS frame
--             of time and the ticks in between almost none, so it asks for the 30 FPS move, and the total
--             time it gets is unchanged. Each portion starts at the speed 30 FPS would have, as 30 FPS
--             arrives at the edge already walking. Normal time comes back as soon as its portions move it,
--             or after MAX_STEPPING; a walker that gave up (a wall it keeps walking into, which 30 FPS
--             does not pass either) is not stepped again until its AI stops asking.
-- Frames of 1/30 s or longer are left alone.
--
-- Cost (docs/findings/frame-rate-ceiling.md): an idle walker is touched every IDLE_RECHECK only (one
-- two struct reads, RequestedVelocity and Velocity, and a float, AnalogInputModifier); a cruising one Velocity;
-- only a walker that is starting, blocked or stopping runs the full check every frame.

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local movement = require("lib.movement")
local util = require("lib.util")

local MOVE_WALKING, MOVE_NAV_WALKING = util.MOVE_WALKING, util.MOVE_NAV_WALKING
local PHASMID_CHARACTER = "/Script/Phasmid.PhasmidCharacter" -- every NPC and enemy derives from this
local MIN_LOGGED_STINT = 0.05  -- seconds; shorter stretches are not logged
local LOGGED_STINTS = 2        -- stints logged per class (then only the 30 FPS portions are)
-- At risk: the first frame from rest moves under this many position steps.
local RISK_STEPS = 2
local RISK_RECHECK = 0.25      -- seconds between looks at a walker that is not at risk at this framerate
-- How long an idle or cruising walker goes between looks: one 30 FPS frame. 30 FPS itself only starts a
-- move on the frame after the AI decides, half a frame late on average, and so does a look every 1/30 s.
-- Each look reads one struct (~260 B of garbage); half a frame doubled the cost for nothing (Zephyr, ~40
-- walkers: 2.1 KB and ~0.06 ms a frame against 0.5 KB for the old class list, 2026-12-13).
local IDLE_RECHECK = util.REFERENCE_DT
local CRUISE_SHARE = 0.98      -- share of the asked speed that counts as walking at it
local CRUISE_DROP = 0.75       -- a cruising walker that slows under this share of its speed is checked again
-- A walker left with speed and nothing asking it to move brakes (Hunter's creep); one that has not come to rest
-- after this long is not braking (held against something, carried) and is left alone until it stops or is asked.
local COAST_MAX = 3            -- seconds
-- The 30 FPS portions, as in fixes/lizard.lua.
local ASKED_BEFORE_JUDGING = 0.1 -- seconds of asking before slow progress counts (2048 reaches 100 in 0.05 s)
local BLOCKED_FRAMES = 3       -- slow frames in a row before the portions start
local SILENT_DILATION = 1e-3   -- time scale for the ticks in between (0 could divide by zero)
local MOVED_SHARE = 0.25       -- share of a 30 FPS move a portion must cover to count as moving
local GOOD_PORTIONS = 2        -- moving portions in a row that give normal time back
local JUDGE_FRAMES = 2         -- frames a portion is given to show up as displacement
local MAX_STEPPING = 3         -- seconds of portions before giving its time back (Tub needed 0.04-0.31)

local fix = { name = "NPC walk fix", enabled = config.FIX_NPC_WALK, failed = false }

-- Classes another fix module owns (they would be corrected twice).
fix.OWNED_ELSEWHERE = {
    BP_Sheila_SP3NPC_Buzz_C = "sheila.lua",
    BP_CBS3002_Buzz2_C = "buzz.lua",
    BP_CBS3002_Buzz2_LS326_C = "buzz.lua",
    BP_LavaLizard_C = "lizard.lua",
}

local classes = {} -- class name -> { name, skip, stints, logged }
local entries = {} -- actor address -> per-walker state (see track())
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

-- RequestedVelocity while the NPC's AI is moving it, else nil. The AI requests the move every frame,
-- aimed to reach the next path point in one frame, so a live request changes every frame; a request
-- equal to the last one read is left over.
local function liveRequest(e, cmc)
    local request = cmc.RequestedVelocity
    local x, y, z = request.X, request.Y, request.Z
    local last = e.last
    local changed = x ~= last.X or y ~= last.Y or z ~= last.Z
    last.X, last.Y, last.Z = x, y, z
    if not changed or (x == 0 and y == 0 and z == 0) then return nil end
    return request
end

-- The speed a requested move asks for: MaxWalkSpeed, or less when the request itself is shorter
-- (UE 4.19 ApplyRequestedMove without bRequestedMoveWithMaxSpeed).
local function requestedSpeed(cmc, request)
    local size = math.sqrt(request.X * request.X + request.Y * request.Y)
    return math.min(cmc.MaxWalkSpeed, size)
end

-- The speed 30 FPS would have reached by now: the asked speed, or less while it is still accelerating
-- from rest at MaxAcceleration. Both the "blocked" test and a portion's starting speed use it. Without the
-- cap, Gulp (500 / 530, ~1 s to full speed) counted as blocked on every start, since after 0.1 s he is
-- meant to be at only 50, and each portion then launched him at full speed: 530-600 from the first frame
-- against 30 FPS's 0.4-1.0 s to 200-440 (2026-11-19). Tub (2048 / 100) is at full speed by 0.05 s, so the
-- cap never bites for him.
local function expectedSpeed(asked, cmc, speed)
    return math.min(speed, cmc.MaxAcceleration * math.max(asked, util.REFERENCE_DT))
end

-- The frame time below which this walker is at risk (see the header), from its acceleration and the
-- position step where it stands.
local function updateRisk(e, cmc, loc)
    local accel = cmc.MaxAcceleration
    local step = math.max(movement.floatSpacing(loc.X), movement.floatSpacing(loc.Y))
    local riskDt = accel > 0 and math.sqrt(RISK_STEPS * step / accel) or 0
    if not e.cls.logged then
        e.cls.logged = true
        if riskDt > 0 then
            log("%s: %s (acceleration %.0f, step 1/%.0f) corrected above %.0f FPS", fix.name, e.cls.name, accel,
                1 / step, 1 / riskDt)
        else
            log("%s: %s has no acceleration (moved some other way): never corrected", fix.name, e.cls.name)
        end
    end
    e.riskDt, e.step = riskDt, step
end

-- Normal time back, if this fix is the one that set it (something else may have taken it over).
local function release(e)
    local s = e.stepping
    if not s then return end
    e.stepping = nil
    local cleared = s.good >= GOOD_PORTIONS
    if not cleared then e.noStep = true end -- not again until its AI stops asking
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
    s.time = s.time + dt
    -- It is the tick after a portion was written that spends it, so the displacement is looked for over
    -- the next JUDGE_FRAMES frames.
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
        -- A portion from a standstill covers only MaxAcceleration * (1/30)^2 (2.3 units for Tub), while
        -- 30 FPS reaches the obstacle already walking (3.3): a run whose 211 portions all started from 0
        -- never got past the turret's edge (2026-11-18). So each portion starts at the asked speed, in
        -- the direction of the AI's last request, which is what 30 FPS carries there.
        local rx, ry = e.last.X, e.last.Y
        local size = math.sqrt(rx * rx + ry * ry)
        if size > 0 then
            -- Asked time from when the portions began, plus the time since: on the near-frozen ticks in
            -- between, the AI's request can look unchanged, which resets e.asked.
            local speed = expectedSpeed(s.asked + s.time, cmc, math.min(cmc.MaxWalkSpeed, size))
            VELOCITY.X, VELOCITY.Y = rx / size * speed, ry / size * speed
            cmc.Velocity = VELOCITY
        end
    end
    actor.CustomTimeDilation = scale
    -- Read back what the float property kept, so the takeover test compares exactly.
    s.written = actor.CustomTimeDilation
end

-- The walker's CharacterMovement, kept once it is settled: the object property read costs ~1 us and
-- some garbage per walker per look. Not from the first look: a Tub streamed back in by a probe reset
-- had his component replaced after he was registered, and the one read on his first frame stayed valid
-- at mode 0 with no velocity, so he looked idle for good and never left the cannon (2026-11-19). So the
-- property is read on every look until the walker has existed for CMC_SETTLE and the component has a
-- movement mode.
local CMC_SETTLE = 0.5 -- seconds

local function movementOf(e, elapsed)
    local cmc = e.cmc
    if cmc and cmc:IsValid() then return cmc end
    cmc = e.actor.CharacterMovement
    e.age = e.age + elapsed
    if e.age >= CMC_SETTLE and cmc:IsValid() and cmc.MovementMode ~= 0 then e.cmc = cmc end
    return cmc
end

-- No input acceleration: AnalogInputModifier, a float the engine sets from it every frame (no struct to
-- allocate), falling back to the Acceleration struct if this build does not expose the float.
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

-- Not walking, not at risk or not looked after: drop whatever was going on and look again after `wait`.
local function rest(e, wait)
    release(e)
    endStint(e)
    e.x, e.cruise, e.blocked, e.asked = nil, nil, 0, 0
    e.wait = wait
end

-- One NPC, when its wait is over. realDt is the frame's world delta, read once for every walker (they
-- share the world); elapsed is the time since it was last looked at.
local function correct(e, realDt, elapsed)
    local actor = e.actor
    local cmc = movementOf(e, elapsed)
    if not cmc:IsValid() then return rest(e, IDLE_RECHECK) end
    if not util.aboveReferenceFps(realDt) then return rest(e, RISK_RECHECK) end
    if e.riskDt and realDt >= e.riskDt then return rest(e, RISK_RECHECK) end
    -- A walker last seen in another movement mode (swimming, flying, custom) is asked for its mode first;
    -- a walking one only once it is doing something.
    local mode
    if e.offMode then
        mode = cmc.MovementMode
        if mode ~= MOVE_WALKING and mode ~= MOVE_NAV_WALKING then return rest(e, IDLE_RECHECK) end
        e.offMode = nil
    end

    -- Standing still or cruising with nothing going on, which is most walkers most of the time: property
    -- reads only (a UFunction call is 5-12 us), one struct among them.
    local request, requestRead = nil, false
    if not e.tracked and not e.stepping and e.blocked == 0 and e.riskDt then
        if e.cruise then
            local vel = cmc.Velocity
            -- Back to every frame when it slows, or when its Blueprint raises its speed (Gulp ramps
            -- MaxWalkSpeed from 530 toward ~800 during a charge), which it would have to accelerate to.
            if vel.X * vel.X + vel.Y * vel.Y >= (CRUISE_DROP * e.cruise) ^ 2 and cmc.MaxWalkSpeed <= e.cruiseMax then
                e.wait = IDLE_RECHECK - realDt
                return
            end
            e.cruise, e.x = nil, nil -- slowing down: watch it every frame again
        else
            request, requestRead = liveRequest(e, cmc), true
            if not request and noInput(cmc) then
                -- Nothing asks it to move, but it may still be moving: pushed, or left with speed when a
                -- move ended. Braking from there rounds like a start from rest (Lost Fleet's Hunter crept on
                -- one 1/32 step a frame at 320 FPS, 2026-12-13), so a moving walker gets the full check.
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
        -- A move starts (or the first look): the acceleration and the step where it stands decide whether
        -- it is at risk at all.
        updateRisk(e, cmc, loc)
        if realDt >= e.riskDt then return rest(e, RISK_RECHECK) end
    end
    local moved = e.x and math.sqrt((loc.X - e.x) ^ 2 + (loc.Y - e.y) ^ 2) or nil
    e.x, e.y = loc.X, loc.Y
    if not requestRead then request = liveRequest(e, cmc) end
    -- How long its AI has been asking it to walk without a break (accelerating from rest is slow at first).
    e.asked = request and e.asked + realDt or 0
    if not request then e.noStep = nil end

    if e.stepping then
        step(e, actor, cmc, moved or 0, realDt)
        if e.stepping then return end
        e.tracked = nil -- carry on from whatever velocity the engine has now
    elseif request and not e.noStep and actor.CustomTimeDilation == 1 and moved
        and e.asked > ASKED_BEFORE_JUDGING and moved < MOVED_SHARE * expectedSpeed(e.asked, cmc, requestedSpeed(cmc, request)) * realDt then
        -- Asked to walk for a while, and covering under a quarter of the asked speed: count it; a few
        -- in a row start the portions. Not "no displacement at all": at the turret's edge he crept
        -- sideways one 1/32 step a frame (vy -9) until his Move state timed out (2026-11-18).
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

    -- Largest velocity error a rounded move can make this frame (movement.quantizationTolerance, from the
    -- location already read).
    local spacing = movement.floatSpacing
    local tolerance = math.max(spacing(loc.X), spacing(loc.Y), spacing(loc.Z)) / dt * 1.01
    if math.abs(vx - px) <= tolerance and math.abs(vy - py) <= tolerance and math.abs(vz) <= tolerance then
        if vx ~= px or vy ~= py or vz ~= 0 then
            VELOCITY.X, VELOCITY.Y = px, py
            cmc.Velocity = VELOCITY
            s.written = s.written + 1
        end
        tracked.x, tracked.y = px, py
        -- Walking at the asked speed, with an acceleration that wins a frame's rounding back within the
        -- frame (MaxAcceleration * dt^2 at least half a step): nothing left to round away. A slower
        -- accelerator (the rams at 320 FPS) would lock a few units under its speed, so it stays tracked.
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

-- New characters are only queued by the notification (the engine is still building them); the class
-- is looked up on the tick, once per character, and decided once per class.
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
    -- The frame's world delta, read once from the player controller, which lives in the persistent
    -- level. Not from the first walker: after a probe reset the streamed-out Tub stayed valid for a
    -- while with a world delta of 0, and sharing that 0 held the new Tub's idle wait for good, so he
    -- never left the cannon (2026-11-19). Without a controller, each walker reads its own.
    local pc = ctx and ctx.pc
    local shared = pc and pc:IsValid() and engine.worldDeltaSeconds(pc) or nil
    now = now + (shared or 0)
    -- The possessed pawn is walking.lua's (playing as Sheila, Bentley or Agent 9).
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

-- Velocity writes need no undoing (the engine recomputes it every frame), but a time scale does. The
-- NPCs are dropped so a disabled fix stops holding them.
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
