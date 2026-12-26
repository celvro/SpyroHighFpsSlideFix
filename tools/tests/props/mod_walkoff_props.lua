-- fixes/walkoff.lua and fixes/stickrelease.lua together with fixes/walking.lua: docs/findings/sliding-walking.md, braking.md
local H = require("harness")
local M = require("engine_model")
local WALKOFF = "mod:fixes/walkoff.lua"
local TURN_RATE, MAX_WALK, CTRL_PITCH = 750, 268.5, -9

local function wrap(a) a = a % 360 if a > 180 then a = a - 360 end return a end
local function sign(v) return v > 0 and 1 or v < 0 and -1 or 0 end
local function param(v) return { get = function() return v end } end

-- Spyro on open ground: RequestGroundMovement's two branches, the stick's two events a frame, walking and turning.
local function newSpyro(w, facing, withRelease, switches)
    M.mod(w, switches)
    local walking, walkoff = w.require("fixes.walking"), w.require("fixes.walkoff")
    local release, charge = withRelease and w.require("fixes.stickrelease"), w.require("fixes.charge")
    local body, cmc = M.walker(w, M.SPYRO, M.FAR, "Spyro")
    local p = { yaw = facing, added = 0, cmc = cmc, camera = 0, body = body }
    local ix, iy = 0, 0
    function body:GetVelocity() return cmc.Velocity end
    function body:K2_GetActorRotation() return { Pitch = 0, Yaw = p.yaw, Roll = 0 } end
    function body:AddMovementInput(v, scale) ix, iy, p.added = ix + v.X * scale, iy + v.Y * scale, p.added + 1 end
    function body:INotifyForwardVectorMovement() end
    function body:GetPendingMovementInputVector() return M.vec(ix, iy, 0) end
    local pc = M.object { GetControlRotation = function() return { Pitch = CTRL_PITCH, Yaw = p.camera, Roll = 0 } end }
    local c = M.object { InputAxisLeftStickX = 0, InputAxisLeftStickY = 0, ControlledPawn = body, PlayerController = pc, DeltaSeconds = 0 }
    local ctx = { pc = pc, pawn = body, cmc = cmc }
    function pc:GetComponentByClass() return nil end

    local function call(name, ...)
        for path, hook in pairs(w.hooks) do if path:find(":" .. name .. "$") then hook(...) end end
    end
    local function request(dt)
        local x, y = c.InputAxisLeftStickX, c.InputAxisLeftStickY
        local a, stick, length = math.rad(p.yaw), math.atan(x, y) + math.rad(p.camera), math.sqrt(x * x + y * y)
        local v, fx, fy = cmc.Velocity, math.cos(a), math.sin(a)
        local facingStick = math.cos(math.rad(CTRL_PITCH)) * (math.cos(stick) * fx + math.sin(stick) * fy) >= -0.25
        if M.speed(cmc) >= 0.75 * MAX_WALK and v.X * fx + v.Y * fy >= 0.9 and facingStick then
            local yaw = math.rad(p.yaw + wrap(math.deg(stick) - p.yaw) * math.min(5 * dt, 1))
            ix, iy = ix + math.cos(yaw) * length, iy + math.sin(yaw) * length
            call("MoveAlongActorForwardVector", param(c), param(x), param(y), param(0), param(5), param({}), param(false))
        elseif math.abs(x) > 0.1 or math.abs(y) > 0.1 then
            local n = math.sqrt(sign(x) ^ 2 + sign(y) ^ 2)
            local cam = math.rad(p.camera)
            local cs, sn = math.cos(cam) * length / n, math.sin(cam) * length / n
            ix, iy = ix + cs * sign(y) - sn * sign(x), iy + sn * sign(y) + cs * sign(x)
        end
        call("RequestGroundMovement", param(c))
    end
    local function tick(dt)
        w.frame(dt)
        ctx.dt, ctx.mode, ctx.vel = dt, 1, cmc.Velocity
        walking.update(ctx)
        walkoff.update(ctx)
        charge.update(ctx)
        if release then release.update(ctx) end
    end
    function p.frame(x, y, dt)
        c.DeltaSeconds, ix, iy = dt, 0, 0
        c.InputAxisLeftStickX = x
        request(dt)
        c.InputAxisLeftStickY = y
        request(dt)
        local n = math.max(math.sqrt(ix * ix + iy * iy), 1)
        body.accel = M.vec(ix / n * M.SPYRO.MaxAcceleration, iy / n * M.SPYRO.MaxAcceleration)
        body:step(dt)
        if ix ~= 0 or iy ~= 0 then
            local most = TURN_RATE * dt
            p.yaw = wrap(p.yaw + math.max(-most, math.min(most, wrap(math.deg(math.atan(iy, ix)) - p.yaw))))
        end
        tick(dt)
    end
    for _ = 1, 3 do tick(1 / 320) end
    return p
end

-- His yaw at each 1/30 s of the first 0.5 s of a walk-off.
local function walkOff(w, fps, c)
    local p, dt, yaws = newSpyro(w, c.facing), 1 / fps, {}
    for _ = 1, 5 do p.frame(0, 0, dt) end
    local t, at, before = 0, 1 / 30, p.yaw
    while #yaws < 15 do
        p.frame(c.x, c.y, dt)
        t = t + dt
        while at <= t + 1e-9 do
            yaws[#yaws + 1] = before + wrap(p.yaw - before) * (1 - (t - at) / dt)
            at = at + 1 / 30
        end
        before = p.yaw
    end
    return yaws
end

local STICKS = {
    { x = -0.048, y = 0.895, facing = 0 }, { x = 0.5, y = 0.75, facing = 0 }, { x = 0.9, y = 0.3, facing = 0 },
    { x = -0.2, y = 0.95, facing = 30 }, { x = 0, y = -1, facing = 0.5 }, { x = 0, y = 1, facing = 179 },
    { x = 1, y = 0, facing = 0 }, { x = -0.5, y = 0.75, facing = 180 }, { x = 1, y = 1, facing = -90 }, { x = 0.3, y = -0.9, facing = 0 },
}

H.property {
    name = "a walk-off from a standstill turns as it does at 30 FPS",
    world = "mod", cases = 60,
    gen = function(r)
        local s = r:pick(STICKS)
        return { x = s.x, y = s.y, facing = s.facing, fps = r:pick { 60, 100, 144, 165, 240, 320 } }
    end,
    check = function(w, c)
        local reference, run = walkOff(H.world("mod"), 30, c), walkOff(w, c.fps, c)
        -- Where 30 FPS's frames fall between this framerate's, a choice lands up to half a frame off, at the turn rate.
        local most = c.fps % 30 == 0 and 0.1 or 0.5 * TURN_RATE / c.fps
        for i = 1, #reference do assert(math.abs(wrap(run[i] - reference[i])) <= most, string.format("%.1f deg off at %d/30 s", wrap(run[i] - reference[i]), i)) end
    end,
    breaks = {
        { file = WALKOFF, old = "    if frame == s.windowFrame then s.held =", new = "    s.held = fast do local _ =" },
        { file = WALKOFF, old = "    if fast then return atStart >= threshold end", new = "    do return fast end" },
        { file = WALKOFF, old = "fast, s.held, referenceFraction)", new = "fast, s.held, blueprintFraction)" },
        { file = WALKOFF, old = "    s.on = util.aboveReferenceFps(ctx.dt)", new = "    s.on = false" },
    },
}

H.property {
    name = "the walk-off fix alone leaves a run with the camera turning to the Blueprint, and acts again on a reversal",
    world = "mod", cases = 20,
    gen = function(r) return { fps = r:pick { 60, 144, 240, 320 }, rate = r:float(40, 120) * r:pick { -1, 1 } } end,
    check = function(w, c)
        local p, dt = newSpyro(w, 0, false, { FIX_WALK_TURN = false }), 1 / c.fps
        local function run(y, seconds)
            for _ = 1, math.floor(seconds * c.fps) do
                p.camera = p.camera + c.rate * dt
                p.frame(0, y, dt)
            end
            return p.added
        end
        local walkedOff = run(1, 0.6)
        assert(walkedOff > 0, "never acted")
        assert(run(1, 1) == walkedOff, "added input while he runs on")
        assert(run(-1, 0.5) > walkedOff, "left a reversal alone")
    end,
    breaks = {
        { file = WALKOFF, old = "    if s.clock - s.slowUntil <= SMOOTH_TURN_TIME then", new = "    if true then" },
        { file = WALKOFF, old = "    if not (fast and s.held) then s.slowUntil = s.clock end", new = "    if s.slowUntil == 0 then s.slowUntil = s.clock end" },
    },
}
H.property {
    name = "the walk-off fix adds nothing at 30 FPS or with the stick let go, so a stop brakes as without it",
    world = "mod", cases = 30,
    gen = function(r) return { fps = r:pick { 25, 30, 60, 144, 320 }, seconds = r:float(0.3, 1), rest = r:pick { 0, 0.06 } } end,
    check = function(w, c)
        local p, dt = newSpyro(w, 0), 1 / c.fps
        for _ = 1, math.ceil(c.seconds * c.fps) do p.frame(0.4, 0.8, dt) end
        if c.fps <= 30 then assert(p.added == 0, "added input at 30 FPS") else assert(p.added > 0, "never acted") end
        p.frame(c.rest, c.rest, dt)
        local added = p.added
        for _ = 1, math.ceil(0.5 * c.fps) do p.frame(c.rest, c.rest, dt) end
        assert(p.added == added, "added input while he stops")
        H.near(M.speed(p.cmc), 0, 0, "speed after the stop")
    end,
    breaks = {
        { file = WALKOFF, old = "    s.on = util.aboveReferenceFps(ctx.dt)", new = "    s.on = true" },
        { file = WALKOFF, old = "    if math.abs(x) <= STICK_DEAD_ZONE and math.abs(y) <= STICK_DEAD_ZONE then return end", new = "    s.held = s.held or fast" },
    },
}

-- Ground Spyro covers from rest with the stick held at (x, y) for `seconds`, then let go until he stands.
local function releaseWalk(w, fps, c, withRelease)
    local p, dt = newSpyro(w, 0, withRelease), 1 / fps
    for _ = 1, 3 do p.frame(0, 0, dt) end
    local x, y = p.body.pos.X, p.body.pos.Y
    for _ = 1, math.floor(c.seconds * fps + 0.5) do p.frame(c.x, c.y, dt) end
    for _ = 1, 2 * fps do
        p.frame(0, 0, dt)
        if M.speed(p.cmc) == 0 then break end
    end
    return math.sqrt((p.body.pos.X - x) ^ 2 + (p.body.pos.Y - y) ^ 2)
end

H.property {
    name = "letting go of the stick pushes Spyro as long as at 30 FPS",
    world = "mod", cases = 30,
    gen = function(r)
        -- Whole 30 FPS frames of hold; one full axis, as a lighter or diagonal stick's press frame differs too
        -- (the X event's push alone for a whole frame at 30 FPS), which this fix leaves alone.
        local s = r:pick { { x = 0, y = 1 }, { x = 0, y = -1 }, { x = 1, y = 0 }, { x = -1, y = 0 } }
        return { x = s.x, y = s.y, fps = 30 * r:int(2, 11), seconds = r:pick { 0.2, 0.5, 1 } }
    end,
    check = function(w, c)
        local reference = releaseWalk(H.world("mod"), 30, c, true)
        H.near(releaseWalk(w, c.fps, c, true), reference, 0.8, "distance")
    end,
    breaks = {
        { file = "mod:fixes/stickrelease.lua", old = "if PUSH.X ~= 0 or PUSH.Y ~= 0 then s.left = REFERENCE_DT - dt end", new = "" },
        { file = "mod:fixes/stickrelease.lua", old = "if s.left > 0 and follows and not out", new = "if false and s.left > 0 and follows and not out" },
        { file = "mod:fixes/stickrelease.lua", old = "s.left = s.left - dt", new = "s.left = s.left" },
    },
}

-- Runs on with the camera, and so the stick, turning: how far his facing and his path trail the stick once steady.
local function runTrail(w, fps, rate)
    local p, dt = newSpyro(w, 0), 1 / fps
    for _ = 1, fps do p.frame(0, 1, dt) end
    for _ = 1, 2 * fps do
        p.camera = p.camera + rate * dt
        p.frame(0, 1, dt)
    end
    local v = p.cmc.Velocity
    return wrap(p.camera - p.yaw), wrap(p.camera - math.deg(math.atan(v.Y, v.X))), p, dt
end

H.property {
    name = "a run trails a turning stick by as much as at 30 FPS, and its friction is back once the stick is let go",
    world = "mod", cases = 30,
    gen = function(r) return { fps = r:pick { 60, 144, 240, 320 }, rate = r:float(30, 80) * r:pick { -1, 1 } } end,
    check = function(w, c)
        local facing30, path30 = runTrail(H.world("mod"), 30, c.rate)
        local facing, path, p, dt = runTrail(w, c.fps, c.rate)
        H.near(facing, facing30, 0.3, "facing, degrees behind")
        H.near(path, path30, 0.4, "path, degrees behind")
        for _ = 1, 3 do p.frame(0, 0, dt) end
        assert(p.cmc.GroundFriction == 8, "friction left at " .. p.cmc.GroundFriction)
    end,
    breaks = {
        { file = WALKOFF, old = "return util.referenceInterpSpeed(FAST_INTERP_SPEED, dt) * dt", new = "return blueprintFraction(dt)" },
        { file = WALKOFF, old = "        fix.runFrame = frame\n", new = "" },
        { file = "mod:fixes/charge.lua", old = "walkoff.runFrame == engine.frame - 1", new = "walkoff.runFrame > 0" },
    },
}
