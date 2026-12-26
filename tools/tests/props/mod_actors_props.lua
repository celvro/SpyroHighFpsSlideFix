-- The fixes for NPCs, enemies and level objects: docs/findings/npc-stalls.md, sheila-buzz-walk.md, buzz-charge-run.md,
-- skelos-badlands.md, bamboo-barrels.md, balloon-camera.md, frozen-altars-lasers.md, gem-thief-anim.md, dino-mines-rocks.md
local H = require("harness")
local M = require("engine_model")
local NPC, LIZARD, LASER = "mod:fixes/npcwalk.lua", "mod:fixes/lizard.lua", "mod:fixes/rooflaser.lua"
local ROCK = "mod:fixes/rockfall.lua"
local PHASMID = "/Script/Phasmid.PhasmidCharacter"

local function highFps(r) return r:int(60, 500) end

-- The AI asks for the velocity that reaches a far point in one frame; frame times are never quite equal.
local function request(body, cmc, angle, dt)
    local far = 2000
    body.asks = (body.asks or 0) + 1
    dt = dt * (1 + 1e-4 * (body.asks % 7))
    body.goal = body.goal or { X = body.pos.X + math.cos(angle) * far, Y = body.pos.Y + math.sin(angle) * far }
    cmc.RequestedVelocity = M.vec((body.goal.X - body.pos.X) / dt, (body.goal.Y - body.pos.Y) / dt)
end

local WALKERS = {
    { class = "CNS2140_SergeantTub_C", MaxWalkSpeed = 100, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048 },
    { class = "BP_CES1015_Ram_C", MaxWalkSpeed = 180, MaxAcceleration = 512, BrakingDecelerationWalking = 2048 },
    { class = "BP_CBS2002_Gulp_C", MaxWalkSpeed = 530, MaxAcceleration = 500, BrakingDecelerationWalking = 2048 },
    { class = "BP_CNS3707_HunterSkater_C", MaxWalkSpeed = 600, MaxAcceleration = 650, BrakingDecelerationWalking = 150 },
    { class = "BP_CFS3339_DivingDuck_C", MaxWalkSpeed = 67, MaxAcceleration = 100, BrakingDecelerationWalking = 2048 },
    { class = "BP_Any_Walker_C", MaxWalkSpeed = 300, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048 },
}

local function npc(w, params)
    M.mod(w)
    local fix = w.require("fixes.npcwalk")
    local numbers = {}
    for k, v in pairs(params) do if k ~= "class" then numbers[k] = v end end
    local body, cmc = M.walker(w, numbers, M.FAR, params.class)
    w.created[PHASMID](body)
    local pc = M.object {}
    local function frame(dt)
        w.frame(dt)
        body:step(dt)
        fix.update { pc = pc }
    end
    return { body = body, cmc = cmc, frame = frame, fix = fix, pc = pc }
end

H.property {
    name = "every walking NPC, with no class list, reaches 90% speed from rest as soon as at 30 FPS, at normal time",
    world = "mod", cases = 120,
    gen = function(r) return { fps = r:bool() and highFps(r) or r:int(60, 100), angle = r:float(0, 6.28), who = r:int(1, #WALKERS), idle = r:float(0, 0.6) } end,
    check = function(w, c)
        local params = WALKERS[c.who]
        local p, dt = npc(w, params), 1 / c.fps
        for _ = 1, math.floor(c.idle * c.fps) do p.frame(dt) end
        local expected, t = 0.9 * params.MaxWalkSpeed / params.MaxAcceleration, 0
        while M.speed(p.cmc) < 0.9 * params.MaxWalkSpeed do
            request(p.body, p.cmc, c.angle, dt)
            p.frame(dt)
            t = t + dt
            assert(p.body.CustomTimeDilation == 1, "still accelerating, but taken for blocked")
            assert(t < expected + 0.5, "never got going")
        end
        H.near(t, expected, 0.05, "time to 90% speed")
    end,
    breaks = {
        { file = NPC, old = "if vx ~= px or vy ~= py or vz ~= 0 then", new = "if false then" },
        { file = NPC, old = "return math.min(speed, cmc.MaxAcceleration * math.max(asked, util.REFERENCE_DT))", new = "return speed" },
        { file = NPC, old = "if not cls.skip then", new = "if name == 'CNS2140_SergeantTub_C' then" },
        { file = NPC, old = "math.max(RISK_STEPS, cmc.MaxWalkSpeed / (2 * accel * MAX_START_ERROR))", new = "RISK_STEPS" },
    },
}

H.property {
    name = "an NPC whose AI stopped asking comes to rest, though the old request is still set",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), angle = r:float(0, 6.28), who = r:int(1, #WALKERS) } end,
    check = function(w, c)
        local p, dt = npc(w, WALKERS[c.who]), 1 / c.fps
        for _ = 1, 2 * c.fps do request(p.body, p.cmc, c.angle, dt) p.frame(dt) end
        p.body.idle = true
        for _ = 1, c.fps do p.frame(dt) end
        assert(M.speed(p.cmc) == 0, "still sliding after 1 s at " .. M.speed(p.cmc))
    end,
    breaks = {
        { file = NPC, old = "if not changed or (x == 0", new = "if (x == 0" },
    },
}

H.property {
    name = "an NPC pushed while it stands idle brakes to rest as soon as at 30 FPS",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), angle = r:float(0, 6.28), push = r:float(30, 300) } end,
    check = function(w, c)
        local p, dt = npc(w, WALKERS[4]), 1 / c.fps
        for _ = 1, c.fps do p.frame(dt) end
        p.cmc.Velocity = M.vec(math.cos(c.angle) * c.push, math.sin(c.angle) * c.push)
        for _ = 1, c.fps do p.frame(dt) end
        assert(M.speed(p.cmc) == 0, "still sliding after 1 s at " .. M.speed(p.cmc))
    end,
    breaks = { { file = NPC, old = "if still or e.coasted then", new = "if true then" } },
}

H.property {
    name = "an edge that only a 30 FPS move clears does not hold an NPC, and it gets its normal time back",
    world = "mod", cases = 40,
    gen = function(r) return { fps = r:int(100, 500), drift = r:bool() } end,
    check = function(w, c)
        local p, dt = npc(w, WALKERS[1]), 1 / c.fps
        local edge = M.FAR + 5
        p.body.blocks = function(body, dx)
            local held = body.pos.X >= edge and body.pos.X < edge + 1 and dx < 2.5
            if held and c.drift then body.pos.Y = body.pos.Y + 1 / 32 end
            return held
        end
        for _ = 1, 2 * c.fps do request(p.body, p.cmc, 0, dt) p.frame(dt) end
        assert(p.body.pos.X > edge + 50, "held at the edge")
        assert(p.body.CustomTimeDilation == 1, "left on a changed time scale")
    end,
    breaks = {
        { file = NPC, old = "VELOCITY.X, VELOCITY.Y = rx / size * speed, ry / size * speed", new = "VELOCITY.X, VELOCITY.Y = 0, 0" },
        { file = NPC, old = "moved < MOVED_SHARE * expectedSpeed(e.asked, cmc, requestedSpeed(cmc, request)) * realDt then", new = "moved == 0 then" },
        { file = NPC, old = "if s.good >= GOOD_PORTIONS then return release(e) end", new = "" },
        { file = NPC, old = "if e.riskDt == 0 or not held(e, cmc, request) then", new = "if true then" },
    },
}

H.property {
    name = "an NPC walking into a wall gets its normal time back after a second, and an edge it meets after turning away still lets it by",
    world = "mod", cases = 30,
    gen = function(r) return { fps = r:int(200, 500) } end,
    check = function(w, c)
        local p, dt = npc(w, WALKERS[1]), 1 / c.fps
        local edge = M.FAR + 5
        p.body.blocks = function(body, dx, dy)
            return dx > 0.5 * math.abs(dy) and dx > 0 or body.pos.Y >= edge and body.pos.Y < edge + 1 and dy < 2.5
        end
        local stepped = 0
        for _ = 1, 4 * c.fps do
            request(p.body, p.cmc, 0, dt)
            p.frame(dt)
            if p.body.CustomTimeDilation ~= 1 then stepped = stepped + dt end
        end
        assert(stepped > 0.5 and stepped < 1.2, string.format("stepped for %.2f s of 4 against a wall", stepped))
        p.body.goal = nil
        for _ = 1, 3 * c.fps do request(p.body, p.cmc, math.pi / 2, dt) p.frame(dt) end
        assert(p.body.pos.Y > edge + 50, "held at the edge")
        assert(p.body.CustomTimeDilation == 1, "left on a changed time scale")
    end,
    breaks = {
        { file = NPC, old = " or s.stuck > MAX_STUCK then", new = " then" },
        { file = NPC, old = "    e.noStep = nil\n    return false", new = "    if not request then e.noStep = nil end\n    return e.noStep ~= nil" },
    },
}

H.property {
    name = "at 30 FPS and below no NPC is written to, and neither is the possessed one or one another fix corrects at any framerate",
    world = "mod", cases = 60,
    gen = function(r)
        return { why = r:pick { "slow", "pawn", "owned" }, fps = r:int(15, 30), high = highFps(r), angle = r:float(0, 6.28), who = r:int(1, #WALKERS),
            owned = r:pick { "BP_Sheila_SP3NPC_Buzz_C", "BP_CBS3002_Buzz2_C", "BP_CBS3002_Buzz2_LS326_C", "BP_LavaLizard_C" } }
    end,
    check = function(w, c)
        local params = {}
        for k, v in pairs(WALKERS[c.who]) do params[k] = v end
        if c.why == "owned" then params.class = c.owned end
        local p, fps = npc(w, params), c.why == "slow" and c.fps or c.high
        for i = 1, 2 * fps do
            if i < fps then request(p.body, p.cmc, c.angle, 1 / fps) else p.body.idle = true end
            w.frame(1 / fps)
            p.body:step(1 / fps)
            local engine = p.cmc.Velocity
            p.fix.update { pc = p.pc, pawn = c.why == "pawn" and p.body or nil }
            assert(p.cmc.Velocity == engine, "its velocity was written")
            assert(p.body.CustomTimeDilation == 1, "its time scale was written")
        end
    end,
    breaks = {
        { file = "mod:lib/util.lua", old = "and dt < util.REFERENCE_DT - 1e-4", new = "" },
        { file = NPC, old = "elseif address == pawnAddress then", new = "elseif false then" },
        { file = NPC, old = "if not cls.skip then", new = "if true then" },
    },
}

H.property {
    name = "no NPC gets ahead of its 30 FPS self, whatever its speed, acceleration and walk length",
    world = "mod", cases = 80,
    gen = function(r)
        return { fps = highFps(r), angle = r:float(0, 6.28), speed = r:int(40, 700), accel = r:pick { 100, 512, 1200, 2048, 4096 }, walk = r:float(0.1, 2) }
    end,
    check = function(w, c)
        local params = { class = "BP_Any_Walker_C", MaxWalkSpeed = c.speed, MaxAcceleration = c.accel, BrakingDecelerationWalking = 2048 }
        local p, dt, t = npc(w, params), 1 / c.fps, 0
        local x, y = p.body.pos.X, p.body.pos.Y
        while t < c.walk do
            request(p.body, p.cmc, c.angle, dt)
            p.frame(dt)
            t = t + dt
            -- 30 FPS gains a whole frame's speed before it moves: that is the farthest it can be.
            local t30 = t + 1 / 30
            local ramp = math.min(t30, c.speed / c.accel)
            local most = c.accel * ramp * ramp / 2 + c.speed * (t30 - ramp)
            local went = math.sqrt((p.body.pos.X - x) ^ 2 + (p.body.pos.Y - y) ^ 2)
            assert(went <= most * 1.05 + 1, string.format("%.1f units after %.2f s, 30 FPS at most %.1f", went, t, most))
            assert(M.speed(p.cmc) <= c.speed * 1.02 + 1 / 32 / dt, "faster than its walk speed: " .. M.speed(p.cmc))
        end
    end,
    breaks = {
        { file = NPC, old = "return math.min(speed, cmc.MaxAcceleration * math.max(asked, util.REFERENCE_DT))", new = "return speed * 1.5" },
        { file = NPC, old = "tracked.x, tracked.y = px, py\n", new = "tracked.x, tracked.y = px * 1.02, py * 1.02\n" },
    },
}

H.property {
    name = "an NPC whose Blueprint changes its speed or acceleration after it was judged safe is judged again",
    world = "mod", cases = 30,
    gen = function(r) return { fps = r:int(100, 170), angle = r:float(0, 6.28) } end,
    check = function(w, c)
        local p, dt = npc(w, { class = "BP_Any_Walker_C", MaxWalkSpeed = 60, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048 }), 1 / c.fps
        for _ = 1, c.fps do p.frame(dt) end
        p.cmc.MaxAcceleration = 60
        for _ = 1, c.fps do p.frame(dt) end
        local t = 0
        while M.speed(p.cmc) < 54 do
            request(p.body, p.cmc, c.angle, dt)
            p.frame(dt)
            t = t + dt
            assert(t < 1.2, "never got going")
        end
        H.near(t, 0.9, 0.06, "time to 90% speed")
    end,
    breaks = { { file = NPC, old = "if e.riskDt and not e.tracked and not e.stepping then updateRisk(e, cmc) end", new = "" } },
}

H.property {
    name = "an NPC streamed back in still walks: its component is replaced after its first frames (a sublevel reload reuses the freed one's address), and the old NPC lingers with no time passing",
    world = "mod", cases = 30,
    gen = function(r) return { fps = highFps(r), lingering = r:int(1, 4) } end,
    check = function(w, c)
        local p, dt = npc(w, WALKERS[1]), 1 / c.fps
        for _ = 1, c.lingering do
            local old = M.walker(w, { MaxWalkSpeed = 100, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048 }, M.FAR, WALKERS[1].class)
            old.worldDelta = 0
            w.created[PHASMID](old)
        end
        local first = p.body.CharacterMovement
        p.frame(dt)
        local copy = {}
        for k, v in pairs(first) do copy[k] = v end
        -- The old wrapper now shows some other object: still valid, its properties not numbers.
        for k, v in pairs(first) do if type(v) ~= "function" then first[k] = {} end end
        first.valid = true
        p.body.CharacterMovement, p.cmc = copy, copy
        local t = 0
        while M.speed(copy) < 90 do
            request(p.body, copy, 0, dt)
            w.frame(dt)
            local vx, vy = w.require("lib.movement").calcRequestedWalkingVelocity(copy, copy.Velocity.X, copy.Velocity.Y, copy.RequestedVelocity, dt)
            local x, y = H.f32(p.body.pos.X + vx * dt), H.f32(p.body.pos.Y + vy * dt)
            copy.Velocity = M.vec((x - p.body.pos.X) / dt, (y - p.body.pos.Y) / dt)
            p.body.pos = M.vec(x, y)
            p.fix.update { pc = p.pc }
            t = t + dt
            assert(t < 0.1, "never got going")
        end
    end,
    breaks = {
        { file = NPC, old = "local cmc = actor.CharacterMovement", new = "e.cmc = e.cmc or actor.CharacterMovement local cmc = e.cmc" },
        { file = NPC, old = "local shared = pc and pc:IsValid() and engine.worldDeltaSeconds(pc) or nil",
          new = "local _, any = next(entries) local shared = any and engine.worldDeltaSeconds(any.actor)" },
    },
}

-- What UE4SS hands back for a property the object's class does not have.
local NO_PROPERTY = { IsValid = function() return false end }

H.property {
    name = "an NPC freed by a level unload, its memory taken by other objects before the next look, neither stops the fix nor is written to",
    world = "mod", cases = 60,
    gen = function(r)
        return { fps = highFps(r), who = r:int(1, #WALKERS), before = r:float(0, 2), asked = r:bool(),
            actor = r:pick { "same", "object", "owned" } }
    end,
    check = function(w, c)
        local p, dt = npc(w, WALKERS[c.who]), 1 / c.fps
        local other = M.walker(w, { MaxWalkSpeed = 100, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048 }, M.FAR, WALKERS[1].class)
        w.created[PHASMID](other)
        for _ = 1, math.floor(c.before * c.fps) do
            if c.asked then request(p.body, p.cmc, 0, dt) end
            p.frame(dt)
        end
        -- The wrappers the fix may have kept now answer for whatever lives at their addresses.
        local written = {}
        local function reuse(object)
            for k in pairs(object) do
                if k ~= "IsValid" and k ~= "GetAddress" then object[k] = nil end
            end
            object.valid = nil
            object.IsValid = function() return true end
            setmetatable(object, { __index = function() return NO_PROPERTY end, __newindex = function(_, k) written[#written + 1] = k end })
        end
        reuse(p.cmc)
        local new
        if c.actor == "same" then
            p.body.CharacterMovement = NO_PROPERTY
        else
            reuse(p.body)
        end
        if c.actor == "owned" then -- by a character another fix corrects
            new = M.walker(w, WALKERS[1], M.FAR, "BP_LavaLizard_C")
            local address = p.body:GetAddress()
            function new:GetAddress() return address end
            setmetatable(p.body, { __index = new, __newindex = new })
            w.created[PHASMID](new)
        end
        local t, from = 0, other.pos.X
        while t < 0.6 do
            request(other, other.CharacterMovement, 0, dt)
            w.frame(dt)
            other:step(dt)
            local engine
            if new then
                request(new, new.CharacterMovement, 0, dt)
                new:step(dt)
                engine = new.CharacterMovement.Velocity
            end
            p.fix.update { pc = p.pc }
            assert(not new or new.CharacterMovement.Velocity == engine, "corrected a character another fix owns")
            t = t + dt
        end
        assert(#written == 0, "wrote " .. tostring(written[1]) .. " to an object that is not the NPC's")
        assert(other.pos.X - from > 30, string.format("the other NPC lost its fix: %.1f units", other.pos.X - from))
    end,
    breaks = {
        { file = NPC, old = "local cmc = actor.CharacterMovement", new = "if not (e.cmc and e.cmc:IsValid()) then e.cmc = actor.CharacterMovement end local cmc = e.cmc" },
        { file = NPC, old = "entries[address] = nil -- a", new = "-- a" },
    },
}

H.property {
    name = "Sheila reaches her speed around Buzz's arena as soon as at 30 FPS, and stops when her AI does",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), angle = r:float(0, 6.28) } end,
    check = function(w, c)
        M.mod(w)
        local fix = w.require("fixes.sheila")
        fix.update()
        local body, cmc = M.walker(w, { MaxWalkSpeed = 400, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048 }, -M.FAR)
        local dt, t = 1 / c.fps, 0
        local function frame()
            w.frame(dt)
            body:step(dt)
            w.callHook(body, dt)
            w.callHook(body, dt)
        end
        while M.speed(cmc) < 360 do
            request(body, cmc, c.angle, dt)
            frame()
            t = t + dt
            assert(t < 0.5, "never got going")
        end
        H.near(t, 360 / 2048, 1 / 30, "time to 90% speed")
        body.idle = true
        for _ = 1, c.fps do frame() end
        assert(M.speed(cmc) == 0, "still sliding")
    end,
    breaks = {
        { file = "mod:fixes/sheila.lua", old = "if vx ~= px or vy ~= py or vz ~= 0 then", new = "if false then" },
        { file = "mod:fixes/sheila.lua", old = "if not changed or (x == 0", new = "if (x == 0" },
        { file = "mod:fixes/sheila.lua", old = "if handledFrame == engine.frame then return end", new = "" },
    },
}

H.property {
    name = "Buzz's charge run gets going like at 30 FPS and follows his facing, and he stops after a roll",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), yaw = r:float(-180, 180), turn = r:float(-90, 90) } end,
    check = function(w, c)
        M.mod(w)
        local fix = w.require("fixes.buzz")
        fix.update()
        local body, cmc = M.walker(w, { MaxWalkSpeed = 600, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048, GroundFriction = 8 }, -M.FAR)
        cmc.bEnableCarMovement, cmc.bHasRequestedVelocity = true, false
        local yaw, before, dt = c.yaw, c.yaw, 1 / c.fps
        function body:K2_GetActorRotation() return { Yaw = yaw } end
        local brakingStep = body.step
        local function frame()
            w.frame(dt)
            if cmc.bEnableCarMovement then
                local turn, v = math.rad(yaw - before), cmc.Velocity
                local vx = v.X * math.cos(turn) - v.Y * math.sin(turn) + 2048 * dt * math.cos(math.rad(yaw))
                local vy = v.X * math.sin(turn) + v.Y * math.cos(turn) + 2048 * dt * math.sin(math.rad(yaw))
                local scale = math.min(1, 600 / math.sqrt(vx * vx + vy * vy))
                local x, y = H.f32(body.pos.X + vx * scale * dt), H.f32(body.pos.Y + vy * scale * dt)
                cmc.Velocity = M.vec((x - body.pos.X) / dt, (y - body.pos.Y) / dt)
                body.pos = M.vec(x, y)
            else
                brakingStep(body, dt)
            end
            before = yaw
            w.callHook(body, dt)
            w.callHook(body, dt)
        end
        for _ = 1, math.ceil(0.35 * c.fps) do frame() end
        H.near(M.speed(cmc), 600, 5, "speed after 0.35 s")
        for _ = 1, c.fps do yaw = yaw + c.turn * dt frame() end
        H.near(math.cos(math.atan(cmc.Velocity.Y, cmc.Velocity.X) - math.rad(yaw)), 1, 0.01, "running where he faces")
        cmc.bEnableCarMovement = false
        for _ = 1, c.fps do frame() end
        assert(M.speed(cmc) == 0, "still sliding after the roll")
    end,
    breaks = {
        { file = "mod:fixes/buzz.lua", old = "if vx ~= px or vy ~= py or vz ~= 0 then", new = "if false then" },
        { file = "mod:fixes/buzz.lua", old = "        if not t and vx == 0 and vy == 0 then return end", new = "        if true then return endStint(address, t) end" },
    },
}

local function lizard(w, fps, state)
    M.mod(w)
    local fix = w.require("fixes.lizard")
    local cmc = M.object { MovementMode = 6, MaxWalkSpeed = 143, Velocity = M.vec() }
    local body = M.object({ CharacterMovement = cmc, CustomTimeDilation = 1, x = 0 }, "BP_LavaLizard_C")
    body.FalconEnemy = { BP_GetCurrentStateName = function() return { ToString = function() return state end } end }
    function body:K2_GetActorLocation() return M.vec(self.x, 0) end
    local function frame(dt)
        dt = dt or 1 / fps
        w.frame(dt)
        local move = 143 * dt * body.CustomTimeDilation
        local atRiser = body.x >= 100 and body.x < 101
        if state == "WalkToGuy" and not (atRiser and move < 4) then body.x = body.x + move end
        fix.update()
        w.callHook(body, dt)
        w.callHook(body, dt)
    end
    return body, frame, fix
end

H.property {
    name = "the lava lizard climbs a riser that stops any move shorter than a 30 FPS one, and walks on at normal time",
    world = "mod", cases = 40,
    gen = function(r) return { fps = r:int(60, 500) } end,
    check = function(w, c)
        local body, frame = lizard(w, c.fps, "WalkToGuy")
        for _ = 1, math.ceil(1.2 * c.fps) do frame() end
        assert(body.x > 130, "stuck at the riser: " .. body.x)
        assert(body.CustomTimeDilation == 1, "left on a changed time scale")
    end,
    breaks = {
        { file = LIZARD, old = "e.written = util.REFERENCE_DT / dt", new = "e.written = 1" },
        { file = LIZARD, old = "if e.good >= GOOD_PORTIONS then return release(address, e, true) end", new = "" },
    },
}

H.property {
    name = "a lizard that only stands about, or that something else slows down, keeps its time scale",
    world = "mod",
    gen = function(r) return { fps = highFps(r), taken = r:bool() } end,
    check = function(w, c)
        local body, frame = lizard(w, c.fps, c.taken and "WalkToGuy" or "Idle")
        body.x = 100
        function body:K2_GetActorLocation() return M.vec(100, 0) end
        local scale = c.taken and 0.5 or 1
        if c.taken then for _ = 1, 6 do frame() end end -- already being stepped when something else takes over
        body.CustomTimeDilation = scale
        for _ = 1, c.fps do
            frame()
            assert(body.CustomTimeDilation == scale, "its time scale was changed")
        end
    end,
    breaks = {
        { file = LIZARD, old = "if not walkingState(lizard) then", new = "if false then" },
        { file = LIZARD, old = "elseif dilation ~= e.written then", new = "elseif false then" },
    },
}

H.property {
    name = "a lizard is not left frozen when its tick stops being called",
    world = "mod", cases = 20,
    gen = function(r) return { fps = r:int(150, 500), frames = r:int(1, 30) } end,
    check = function(w, c)
        local body, frame, fix = lizard(w, c.fps, "WalkToGuy")
        body.x = 100
        function body:K2_GetActorLocation() return M.vec(100, 0) end
        for _ = 1, 4 + c.frames do frame() end
        assert(body.CustomTimeDilation ~= 1, "never stepped")
        for _ = 1, 3 do w.frame() fix.update() end
        assert(body.CustomTimeDilation == 1, "left frozen")
    end,
    breaks = { { file = LIZARD, old = "    if lastCallback < engine.frame - 1 and next(tracked) then\n        restoreAll()", new = "    if false then" } },
}

-- Per-tick steps rescaled to time: what one second of ticks adds up to.
H.property {
    name = "boulders and barrels spin 300 deg/s at every framerate, and far ones keep their own slow ticks",
    world = "mod",
    gen = function(r) return { fps = r:pick { 10, 30, r:int(31, 500) } } end,
    check = function(w, c)
        M.mod(w)
        w.require("fixes.barrelspin").update()
        local yaw = 0
        local barrel = M.object { Rolling = true, RotationAxis = { Pitch = 0, Yaw = 10, Roll = 0 } }
        barrel.Capsule = { K2_AddLocalRotation = M.mover(function(_, r) yaw = yaw + r.Yaw end) }
        for _ = 1, c.fps do
            w.frame(1 / c.fps)
            yaw = yaw + 10
            w.callHook(barrel, 1 / c.fps)
            w.callHook(barrel, 1 / c.fps)
        end
        H.near(yaw, c.fps <= 30 and 10 * c.fps or 300, 0.01 + (c.fps <= 31 and 10 or 0), "degrees in a second")
    end,
    breaks = {
        { file = "mod:fixes/barrelspin.lua", old = "local scale = dt / util.REFERENCE_DT - 1", new = "local scale = dt / util.REFERENCE_DT" },
        { file = "mod:fixes/barrelspin.lua", old = "if handled[address] == engine.frame then return end", new = "" },
        { file = "mod:fixes/barrelspin.lua", old = "util.clearHit(HIT)", new = "HIT" },
    },
}

H.property {
    name = "the balloon camera turns 15 deg/s at every framerate above 30",
    world = "mod",
    gen = function(r) return { fps = r:int(32, 500) } end,
    check = function(w, c)
        M.mod(w)
        w.env.StaticFindObject = function(path) return path:find("BalloonTransporter", 1, true) and M.object {} or nil end
        local fix = w.require("fixes.balloon")
        fix.update()
        local arm = { RelativeRotation = { Pitch = -20, Yaw = 0, Roll = 0 } }
        arm.K2_SetRelativeRotation = M.mover(function(self, r) self.RelativeRotation = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll } end)
        local balloon = M.object { SpringArm = arm, CustomTimeDilation = 1 }
        for _ = 1, c.fps do
            w.frame(1 / c.fps)
            arm.RelativeRotation.Yaw = arm.RelativeRotation.Yaw + 0.5
            w.callHook(balloon)
            w.callHook(balloon)
        end
        H.near(arm.RelativeRotation.Yaw, 15, 0.01, "degrees in a second")
        assert(arm.RelativeRotation.Pitch == -20, "pitch changed")
    end,
    breaks = {
        { file = "mod:fixes/balloon.lua", old = "rotation.Yaw - SPIN_PER_UPDATE + SPIN_PER_UPDATE * dt", new = "rotation.Yaw + SPIN_PER_UPDATE * dt" },
        { file = "mod:fixes/balloon.lua", old = "if lastFrame == engine.frame and lastActor == address then return end", new = "" },
        { file = "mod:fixes/balloon.lua", old = "util.clearHit(SWEEP_HIT)", new = "SWEEP_HIT" },
    },
}

H.property {
    name = "the rocket camera turns 15 deg/s at every framerate above 30, on its own arm and timeline",
    world = "mod",
    gen = function(r) return { fps = r:int(32, 500), dilation = r:pick { 0.5, 1 } } end,
    check = function(w, c)
        M.mod(w)
        w.require("fixes.balloon").update()
        local hook
        for path, callback in pairs(w.hooks) do
            if path:find("S3RocketTransporter_C:Timeline_0_0__UpdateFunc", 1, true) then hook = callback end
        end
        assert(hook, "the rocket's timeline is not hooked")
        local function arm()
            local a = { RelativeRotation = { Pitch = -20, Yaw = 0, Roll = 0 } }
            a.K2_SetRelativeRotation = M.mover(function(self, r) self.RelativeRotation = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll } end)
            return a
        end
        local turning, other = arm(), arm()
        local rocket = M.object { SpringArm_0 = turning, SpringArm = other, CustomTimeDilation = c.dilation }
        local context = { get = function() return rocket end }
        for _ = 1, c.fps do
            w.frame(1 / c.fps)
            turning.RelativeRotation.Yaw = turning.RelativeRotation.Yaw + 0.5
            hook(context)
            hook(context)
        end
        H.near(turning.RelativeRotation.Yaw, 15 * c.dilation, 0.01, "degrees in a second")
        assert(other.RelativeRotation.Yaw == 0, "the wrong arm was turned")
    end,
    breaks = {
        { file = "mod:fixes/balloon.lua", old = 'class = "S3RocketTransporter_C",\n        arm = "SpringArm_0"', new = 'class = "S3RocketTransporter_C",\n        arm = "SpringArm"' },
        { file = "mod:fixes/balloon.lua", old = "S3RocketTransporter_C:Timeline_0_0__UpdateFunc", new = "S3RocketTransporter_C:Timeline_0__UpdateFunc" },
        { file = "mod:fixes/balloon.lua", old = " * transporter.CustomTimeDilation", new = "" },
        { file = "mod:fixes/balloon.lua", old = "arm:K2_SetRelativeRotation(ROTATION, false, util.clearHit(SWEEP_HIT), false)", new = "" },
    },
}

H.property {
    name = "Dino Mines rocks fall 390 units/s at every framerate, and 30 FPS and landed rocks are left alone",
    world = "mod",
    gen = function(r) return { fps = r:pick { 20, 30, r:int(32, 500) }, rocks = r:int(1, 3) } end,
    check = function(w, c)
        M.mod(w)
        local fix = w.require("fixes.rockfall")
        fix.update()
        local dt, rocks = 1 / c.fps, {}
        for i = 1, c.rocks do
            local root = { z = 600, moves = 0 }
            root.K2_AddRelativeLocation = M.mover(function(self, offset) self.z, self.moves = self.z + offset.Z, self.moves + 1 end)
            rocks[i] = M.object { DefaultSceneRoot = root, exploded = false, CustomTimeDilation = 1 }
        end
        -- The Blueprint's update: 13 down while above the ground, else it explodes.
        local function update(rock)
            local root = rock.DefaultSceneRoot
            if root.z > 0 then root.z = root.z - 13 else rock.exploded = true end
            w.callHook(rock)
            w.callHook(rock)
        end
        local frames = c.fps // 2
        for _ = 1, frames do
            w.frame(dt)
            for _, rock in ipairs(rocks) do update(rock) end
        end
        local want = c.fps > 30 and 390 * frames * dt or 13 * frames
        for _, rock in ipairs(rocks) do H.near(600 - rock.DefaultSceneRoot.z, want, 0.01, "units fallen") end
        for _ = 1, 3 * c.fps do
            w.frame(dt)
            for _, rock in ipairs(rocks) do update(rock) end
        end
        for _, rock in ipairs(rocks) do
            local root = rock.DefaultSceneRoot
            assert(rock.exploded and root.z <= 0 and root.z > -13.01, "a landed rock moved to " .. root.z)
            assert(c.fps > 30 or root.moves == 0, "moved at 30 FPS or below")
        end
        assert(not fix.failed, "the fix gave up")
    end,
    breaks = {
        { file = ROCK, old = "OFFSET.Z = STEP * (1 - dt * util.REFERENCE_FPS)", new = "OFFSET.Z = 0" },
        { file = ROCK, old = "if handled[address] == engine.frame then return end", new = "" },
        { file = ROCK, old = "if rock.exploded then return end", new = "" },
        { file = ROCK, old = "if not util.aboveReferenceFps(dt) then return end", new = "" },
        { file = ROCK, old = "util.clearHit(HIT)", new = "HIT" },
    },
}

H.property {
    name = "roof lasers and their targets tick 30 times a second near Spyro, and far or 30 FPS ones are left alone",
    world = "mod",
    gen = function(r) return { fps = r:pick { 25, 30, 60, 144, 320 }, foundAfter = r:int(0, 3), targets = r:int(1, 12) } end,
    check = function(w, c)
        M.mod(w)
        local function actor(class, interval)
            return M.object({ interval = interval, GetActorTickInterval = function(a) return a.interval end,
                SetActorTickInterval = function(a, v) a.interval = v end }, class)
        end
        local lasers, searches = { actor("BP_LS321_RoofLaser_C", 0), actor("BP_LS321_RoofLaser_C", 0) }, 0
        w.env.FindAllOf = function()
            searches = searches + 1
            return searches > c.foundAfter and lasers or nil
        end
        local fix = w.require("fixes.rooflaser")
        local near, far = {}, actor("BP_CES3352_HotCoalRhynoc_C", 0.1)
        local other = actor("BP_CES1015_Ram_C", 0)
        w.created[PHASMID](far)
        w.created[PHASMID](other)
        for i = 1, c.targets do near[i] = actor("BP_CES3354_ClubberRhynoc_C", 0) w.created[PHASMID](near[i]) end
        H.upvalue(fix.update, "laserSearch").lookups = 10
        local pc = M.object {}
        local function frames(n) for _ = 1, n do w.frame(1 / c.fps) fix.update { pc = pc } end end
        frames(300)
        lasers[1].interval = 0 -- the game resets near actors to every-frame ticks
        for _, t in ipairs(near) do t.interval = 0 end
        frames(10)
        local want = c.fps > 30 and 1 / 30 or 0
        H.near(lasers[1].interval, want, 1e-9, "laser interval")
        for _, t in ipairs(near) do H.near(t.interval, want, 1e-9, "target interval") end
        assert(far.interval == 0.1 and other.interval == 0, "an actor that is not its business was changed")
    end,
    breaks = {
        { file = LASER, old = "if laserSearch.lookups <= 0 then targets, nextTarget = {}, 1 end", new = "targets, nextTarget = {}, 1" },
        { file = LASER, old = "if interval < INTERVAL - 1e-6 then", new = "if interval ~= INTERVAL then" },
        { file = LASER, old = "if actor:IsValid() and TARGETS[actor:GetClass():GetFName():ToString()] then", new = "if actor:IsValid() then" },
    },
}

H.property {
    name = "an animation Speed that is not a number becomes the character's real speed, and a number is never touched",
    world = "mod",
    gen = function(r) return { start = r:pick { "nan", "inf", "-inf", "number" }, x = r:float(-400, 400), y = r:float(-400, 400) } end,
    check = function(w, c)
        M.mod(w)
        local fix = w.require("fixes.animspeed")
        local speed = ({ nan = 0 / 0, inf = math.huge, ["-inf"] = -math.huge, number = 12.5 })[c.start]
        local instance = M.object { Speed = speed }
        local enemy = M.object({ CharacterMovement = M.object { Velocity = M.vec(0 / 0, 0, 0) } }, "BP_CES1012_GemThief_C")
        enemy.Mesh = M.object { GetAnimInstance = function() return instance end }
        w.created[PHASMID](enemy)
        for frame = 1, 1200 do
            if frame == 600 then enemy.CharacterMovement.Velocity = M.vec(c.x, c.y, 300) end
            fix.update { dt = 1 / 320 }
        end
        H.near(instance.Speed, c.start == "number" and 12.5 or math.sqrt(c.x * c.x + c.y * c.y), 1e-9, "Speed")
    end,
    breaks = {
        { file = "mod:fixes/animspeed.lua", old = "and v > -math.huge and v < math.huge", new = "" },
        { file = "mod:fixes/animspeed.lua", old = "local real = math.sqrt(v.X * v.X + v.Y * v.Y)", new = "local real = math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)" },
    },
}

H.property {
    name = "a character whose old animation object was freed and reused is still healed, and one unreadable character doesn't stop the others",
    world = "mod",
    gen = function(r) return { reload = r:int(1, 400), bad = r:int(0, 3), reused = r:pick { true, false } } end,
    check = function(w, c)
        M.mod(w)
        local fix = w.require("fixes.animspeed")
        local function unreadable()
            return setmetatable(M.object {}, { __index = function(_, k)
                if k == "Speed" then error("Property type 'ParticleModuleLifetime' not supported") end
            end })
        end
        local function thief(instance)
            local enemy = M.object({ CharacterMovement = M.object { Velocity = M.vec(30, 40, 0) } }, "BP_CES1012_GemThief_C")
            enemy.current = instance
            enemy.Mesh = M.object { GetAnimInstance = function() return enemy.current end }
            return enemy
        end
        for _ = 1, c.bad do w.created[PHASMID](thief(unreadable())) end
        local old = M.object { Speed = not c.reused and 5 or nil } -- without a Speed the character is skipped
        local enemy = thief(old)
        w.created[PHASMID](enemy)
        local function frames(n) for _ = 1, n do fix.update { dt = 1 / 320 } end end
        frames(320 + c.reload)
        -- The reload: new instance, and the old one's memory now holds something else that still says it is valid.
        local now = M.object { Speed = 0 / 0 }
        old.Speed = nil
        setmetatable(old, getmetatable(unreadable()))
        enemy.current = now
        if c.reused then -- a new character at the old one's address
            local address = enemy:GetAddress()
            enemy = thief(now)
            enemy.GetAddress = function() return address end
            w.created[PHASMID](enemy)
        end
        frames(800)
        H.near(now.Speed, 50, 1e-9, "Speed")
    end,
    breaks = {
        { file = "mod:fixes/animspeed.lua", old = "local instance = animInstance(actor)",
            new = "e.instance = e.instance or animInstance(actor) local instance = e.instance" },
        { file = "mod:fixes/animspeed.lua", old = "entries[address] = { actor = actor, nextCheck = time + GRACE }",
            new = "entries[address] = entries[address] or { actor = actor, nextCheck = time + GRACE }" },
        { file = "mod:fixes/animspeed.lua", old = "local ok, err = pcall(check, e)", new = "local ok, err = true, check(e)" },
    },
}
