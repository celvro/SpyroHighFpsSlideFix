-- fixes/walking.lua, lib/movement.lua: docs/findings/sliding-walking.md, braking.md, charge-wall-stall.md
local H = require("harness")
local M = require("engine_model")
local WALKING = "mod:fixes/walking.lua"

local function highFps(r) return r:int(60, 500) end
local function heading(r) return r:float(0, 2 * math.pi) end

local function player(w, params, origin, switches)
    M.mod(w, switches)
    w.stubs["lib.lookup"] = { registerBlueprintHook = function(_, _, callback) w.onHit = callback end }
    local fix = w.require("fixes.walking")
    local body, cmc = M.walker(w, params, origin)
    local pathing = M.object { action = 1 }
    function pathing:GetPathActionType() return self.action end
    local pc = M.object {}
    function pc:GetComponentByClass() return pathing end
    local function frame(dt)
        w.frame(dt)
        body:step(dt)
        fix.update { pawn = body, cmc = cmc, pc = pc, dt = dt, mode = cmc.MovementMode, vel = cmc.Velocity }
    end
    return { body = body, cmc = cmc, frame = frame, pathing = pathing, fix = fix }
end

local function push(p, angle, size)
    p.body.accel.X, p.body.accel.Y = math.cos(angle) * size, math.sin(angle) * size
end

-- Distance from the frame the stick is let go to standing still; nil when he never stands still.
local function stopDistance(w, params, origin, fps, angle, switches)
    local p = player(w, params, origin, switches)
    push(p, angle, params.MaxAcceleration)
    for _ = 1, 2 * fps do p.frame(1 / fps) end
    push(p, angle, 0)
    local x, y = p.body.pos.X, p.body.pos.Y
    for _ = 1, 3 * fps do
        p.frame(1 / fps)
        if M.speed(p.cmc) == 0 then return math.sqrt((p.body.pos.X - x) ^ 2 + (p.body.pos.Y - y) ^ 2) end
    end
    return nil
end

H.property {
    name = "letting go of the stick stops Spyro at every framerate and heading",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), angle = heading(r) } end,
    check = function(w, c)
        assert(stopDistance(w, M.SPYRO, M.FAR, c.fps, c.angle, { FIX_BRAKING_30FPS = false }), "he slides on for ever")
    end,
    breaks = { { file = WALKING, old = "setVelocity(cmc, bx, by, bz)", new = "" } },
}

H.property {
    name = "a stop from full speed covers the 30 FPS distance",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), angle = heading(r), who = r:pick { "SPYRO", "SHEILA" }, origin = r:pick { 0, M.FAR } } end,
    check = function(w, c)
        local reference = stopDistance(H.world("mod"), M[c.who], c.origin, 30, c.angle)
        H.near(stopDistance(w, M[c.who], c.origin, c.fps, c.angle), reference, 0.5, "stopping distance")
    end,
    breaks = {
        { file = WALKING, old = "local wx, wy = movement.unbrake(cmc, b30.x, b30.y, dt)", new = "local wx, wy = b30.x, b30.y" },
        { file = WALKING, old = "if new > 0 then b30.left = b30.left - (old - new) * over / new end", new = "" },
        { file = WALKING, old = "if config.FIX_BRAKING_30FPS and quantized", new = "if false and quantized" },
    },
}

H.property {
    name = "a walk far from the origin covers its velocity's distance on every heading at high FPS",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), angle = heading(r), who = r:pick { "SPYRO", "SHEILA" } } end,
    check = function(w, c)
        local p = player(w, M[c.who], M.FAR)
        push(p, c.angle, M[c.who].MaxAcceleration)
        for _ = 1, c.fps do p.frame(1 / c.fps) end
        local x, y = p.body.pos.X, p.body.pos.Y
        local v = p.cmc.Velocity
        local vx, vy = v.X, v.Y
        for _ = 1, c.fps do p.frame(1 / c.fps) end
        H.near(p.body.pos.X - x, vx, 0.1, "distance along X in 1 s")
        H.near(p.body.pos.Y - y, vy, 0.1, "distance along Y in 1 s")
    end,
    breaks = {
        { file = WALKING, old = "lx, ly, config.FIX_WALK_LATTICE)", new = "lx, ly, false)" },
        { file = "mod:lib/lattice.lua", old = "if grid == false then rx, ry = 0, 0 end", new = "rx, ry = 0, 0" },
        { file = "mod:lib/lattice.lua", old = "if ox == 0 and oy == 0 then", new = "if true then" },
    },
}

-- Ground covered by holding the stick from rest for `seconds`, then letting go until he stands.
local function walkDistance(w, params, origin, fps, angle, seconds, switches)
    local p = player(w, params, origin, switches)
    for _ = 1, 3 do p.frame(1 / fps) end
    local x, y = p.body.pos.X, p.body.pos.Y
    push(p, angle, params.MaxAcceleration)
    for _ = 1, math.floor(seconds * fps + 0.5) do p.frame(1 / fps) end
    push(p, angle, 0)
    for _ = 1, 3 * fps do
        p.frame(1 / fps)
        if M.speed(p.cmc) == 0 then break end
    end
    return math.sqrt((p.body.pos.X - x) ^ 2 + (p.body.pos.Y - y) ^ 2)
end

H.property {
    name = "a walk from rest and its stop cover the 30 FPS distance",
    world = "mod", cases = 40,
    gen = function(r)
        -- Whole 30 FPS frames of hold at every framerate, so both runs hold the stick equally long.
        return { fps = 30 * r:int(2, 16), angle = heading(r), who = r:pick { "SPYRO", "SHEILA" }, origin = r:pick { 0, M.FAR },
            seconds = r:pick { 0.2, 0.5, 1 } }
    end,
    check = function(w, c)
        local reference = walkDistance(H.world("mod"), M[c.who], c.origin, 30, c.angle, c.seconds)
        H.near(walkDistance(w, M[c.who], c.origin, c.fps, c.angle, c.seconds), reference, 0.6, "distance")
    end,
    breaks = {
        { file = WALKING, old = "if config.FIX_WALK_START_30FPS and not braking", new = "if false and not braking" },
        { file = WALKING, old = "if not continuing then s30.x, s30.y, s30.left = px, py, 0 end", new = "s30.x, s30.y, s30.left = px, py, 0" },

    },
}

H.property {
    name = "unbrake is the inverse of one engine braking frame",
    world = "mod",
    gen = function(r) return { dt = 1 / r:float(34, 600), x = r:float(-300, 300), y = r:float(20, 300) } end,
    check = function(w, c)
        M.mod(w)
        local movement = w.require("lib.movement")
        local _, cmc = M.walker(w, M.SPYRO, 0)
        local ux, uy = movement.unbrake(cmc, c.x, c.y, c.dt)
        local x, y = movement.brake(cmc, ux, uy, c.dt)
        H.near(x, c.x, 1e-6, "x") H.near(y, c.y, 1e-6, "y")
    end,
    breaks = { { file = "mod:lib/movement.lua", old = "local k = (size + deceleration * dt) / keep / size", new = "local k = 1 / keep" } },
}

H.property {
    name = "a walk from rest reaches 90% speed as soon as at 30 FPS",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), angle = heading(r) } end,
    check = function(w, c)
        local p = player(w, M.SPYRO, M.FAR)
        p.frame(1 / c.fps) -- standing
        push(p, c.angle, M.SPYRO.MaxAcceleration)
        local frames = 0
        while M.speed(p.cmc) < 0.9 * M.SPYRO.MaxWalkSpeed do
            p.frame(1 / c.fps)
            frames = frames + 1
            assert(frames < c.fps, "still slow after 1 s")
        end
        H.near(frames / c.fps, 0.9 * M.SPYRO.MaxWalkSpeed / M.SPYRO.MaxAcceleration, 1 / 60, "time to 90% speed")
    end,
    breaks = {
        { file = WALKING, old = "if vx ~= bx or vy ~= by or vz ~= bz then", new = "if false then" },
        { file = WALKING, old = "if stopped and braking and not request then", new = "if stopped then" },
    },
}

H.property {
    name = "a scripted path walk starts like at 30 FPS, and a finished move's leftover request is braking",
    world = "mod", cases = 30,
    gen = function(r) return { fps = r:int(250, 600), angle = heading(r) } end,
    check = function(w, c)
        local p = player(w, M.SPYRO, M.FAR)
        p.cmc.RequestedVelocity = M.vec(math.cos(c.angle) * 5000, math.sin(c.angle) * 5000)
        p.pathing.action = 4
        for _ = 1, math.floor(c.fps * 0.4) do p.frame(1 / c.fps) end
        H.near(M.speed(p.cmc), M.SPYRO.MaxWalkSpeed, 3, "speed after 0.4 s")
        p.pathing.action = 1
        p.body.step = function(body, dt) -- the move ended: the engine brakes although RequestedVelocity stays set
            local x, y = w.require("lib.movement").brake(p.cmc, p.cmc.Velocity.X, p.cmc.Velocity.Y, dt)
            p.cmc.Velocity = M.vec(x, y)
        end
        for _ = 1, c.fps do p.frame(1 / c.fps) end
        assert(M.speed(p.cmc) == 0, "still moving 1 s after the path ended")
    end,
    breaks = {
        { file = WALKING, old = "local request = braking and config.FIX_WALKING_ACCELERATION and pathRequest(ctx.pc, cmc) or nil", new = "local request = nil" },
        { file = WALKING, old = "or path.component:GetPathActionType() < 2 then", new = "then" },
    },
}

H.property {
    name = "a blocked frame keeps the speed along the wall, and a corner stops him",
    world = "mod",
    gen = function(r) return { fps = highFps(r), into = r:float(0.1, 1.3), corner = r:bool(0.3) } end,
    check = function(w, c)
        local p = player(w, { MaxWalkSpeed = 458.5, MaxAcceleration = 1000, BrakingDecelerationWalking = 100 }, M.FAR, { FIX_STEP_UP = false })
        local dt = 1 / c.fps
        push(p, c.into, 1000)
        for _ = 1, c.fps do p.frame(dt) end
        local function hit(nx, ny)
            local function param(v) return { get = function() return v end } end
            w.onHit(param(p.body), nil, nil, nil, param(true), param(M.vec(0, 0, 50)), param(M.vec(nx, ny, 0)))
        end
        p.body.blocks = function() return true end
        hit(-1, 0) -- a wall across +X
        if c.corner then hit(0.6, -0.8) end -- a sharp corner: sliding along this one leads back into the first
        p.frame(dt)
        local along = c.corner and 0 or 458.5 * math.sin(c.into)
        H.near(p.cmc.Velocity.X, 0, 1e-6, "speed into the wall")
        H.near(p.cmc.Velocity.Y, along, 2, "speed along the wall")
    end,
    breaks = {
        { file = WALKING, old = "if wallCount > 0 and config.FIX_WALL_SLIDE", new = "if false and config.FIX_WALL_SLIDE" },
        { file = WALKING, old = "if vx * normals[i] + vy * normals[i + 1] < -1e-3 then return 0, 0 end", new = "" },
    },
}

-- A lip whose bevel (normal z 0.71) is `bevel` units wide: a step-down lands on the flat top only past it.
local function bevelledStep(p, w, height, bevel, ceiling)
    local body, edge = p.body, p.body.pos.X
    body.CapsuleComponent = { CapsuleRadius = 30, CapsuleHalfHeight = 60 }
    p.cmc.MaxStepHeight = 16
    body.pos.Z = 60
    function body:K2_SetActorLocation(to, sweep, hit)
        for k in pairs(hit) do error("the sweep's out-param was not emptied: " .. tostring(k)) end
        local past, down = to.X - edge, to.Z < body.pos.Z and sweep
        hit.Time, hit.bBlockingHit, hit.bStartPenetrating = 1, 255, 255 -- this UE4SS build reads whole bytes
        if down then
            hit.Time = 0.5
            body.pos = M.vec(to.X, to.Y, height + 60)
            hit.ImpactPoint = M.vec(to.X, to.Y, height)
            hit.ImpactNormal = M.vec(0, 0, past > bevel and 1 or 0.71)
        else
            body.pos = M.vec(to.X, to.Y, to.Z)
            if ceiling and sweep then hit.Time = 0 end
        end
    end
    body.blocks = function() return true end
    local function param(v) return { get = function() return v end } end
    w.onHit(param(body), nil, nil, nil, param(true), param(M.vec(edge + 30, 0, height)), param(M.vec(-0.7, 0, 0.71)))
end

H.property {
    name = "a bevelled lip is climbed when a 30 FPS move would clear it, else he stays where the engine left him",
    world = "mod",
    gen = function(r) return { fps = highFps(r), height = r:float(2, 24), bevel = r:pick { 1, 2.5, 6, 40 }, ceiling = r:bool(0.2) } end,
    check = function(w, c)
        local p = player(w, { MaxWalkSpeed = 458.5, MaxAcceleration = 1000, BrakingDecelerationWalking = 100 }, M.FAR)
        push(p, 0, 1000)
        for _ = 1, c.fps do p.frame(1 / c.fps) end
        bevelledStep(p, w, c.height, c.bevel, c.ceiling)
        local x = p.body.pos.X
        p.frame(1 / c.fps)
        if not c.ceiling and c.height <= 16 and c.bevel < 458.5 / 30 then
            H.near(p.body.pos.Z, c.height + 60, 1e-6, "height")
            assert(p.body.pos.X - x <= 458.5 / 30 + 0.01, "moved further than a 30 FPS frame")
        else
            assert(p.body.pos.Z == 60 and p.body.pos.X == x, "left somewhere he could not step")
        end
    end,
    breaks = {
        { file = WALKING, old = "speed * dt, speed * util.REFERENCE_DT, lowestStepZ", new = "speed * dt, speed * dt, lowestStepZ" },
        { file = WALKING, old = "    sweepTo(pawn, x0, y0, z0, false)\n    return false", new = "    return false" },
        { file = WALKING, old = "if fwd.Time == 1 then", new = "if fwd.bBlockingHit == 0 then" },
        { file = WALKING, old = "util.clearHit(STEP_HIT)", new = "STEP_HIT" },
    },
}
