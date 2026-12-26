-- fixes/skateboard.lua: docs/findings/skateboard.md
local H = require("harness")
local M = require("engine_model")
local FIX = "mod:fixes/skateboard.lua"
local FRICTION, LEVEL = 0.0425, 0.025

local function component()
    local cmc = M.object { MovementMode = 6, CustomMovementMode = 4, Velocity = M.vec(), crashing = false,
        SkateTuning = { CrashFriction = FRICTION, AirLevelInterp = LEVEL } }
    function cmc:IsSkateboardCrashing() return self.crashing end
    return cmc
end

local function newFix(w)
    M.mod(w, { FIX_SKATEBOARD_CRASH = true })
    return w.require("fixes.skateboard")
end

local function tick(w, fix, cmc, dt)
    w.frame(dt)
    local pawn = M.object {}
    function pawn:K2_GetActorLocation() return cmc.at or M.vec() end
    fix.update { pawn = pawn, cmc = cmc, mode = cmc.MovementMode, vel = cmc.Velocity, dt = dt }
end

local function own(cmc)
    return cmc.SkateTuning.CrashFriction == FRICTION and cmc.SkateTuning.AirLevelInterp == LEVEL
end

local function float32(v) return (string.unpack("f", string.pack("f", v))) end

-- The game's crash: ceil(dt * 60) substeps, each moves to a float32 position, takes the speed from that move, then
-- CrashFriction off it; `gap` is the yaw left.
local function wipeout(w, fix, dt, origin, seconds)
    local cmc = component()
    local speed, y, gap, frames = 440, float32(origin), 90, math.floor(seconds / dt + 0.5)
    local function show() cmc.at, cmc.Velocity, cmc.crashing = M.vec(0, y), M.vec(0, speed), true end
    show()
    tick(w, fix, cmc, dt)
    for _ = 1, frames do
        local n = math.ceil(dt * 59.999996)
        for _ = 1, n do
            local before = y
            y = float32(y + speed * dt / n)
            speed = (y - before) * n / dt * (1 - cmc.SkateTuning.CrashFriction)
            gap = gap * (1 - cmc.SkateTuning.AirLevelInterp)
        end
        show()
        tick(w, fix, cmc, dt)
    end
    -- To exactly `seconds`: the frames end within half a frame of it.
    local rate = seconds / (frames * dt)
    return 440 * (speed / 440) ^ rate, y - float32(origin), 90 * (gap / 90) ^ rate
end

H.property {
    name = "a skateboard wipeout slides as far and turns as much as at 30 FPS, near the origin and in a level far from it",
    world = "mod", cases = 100,
    gen = function(r)
        local fps = r:int(35, 500)
        -- Frames of several substeps lose less to the grid in the game than in this model: near the origin only.
        return { fps = fps, origin = fps < 60 and 1000 or r:pick { 1000, 98000, 300000, 500000 }, seconds = r:pick { 0.5, 1 } }
    end,
    check = function(w, c)
        local fix = newFix(w)
        -- 30 FPS near the origin: in the game its wipeout loses no friction to the grid far out either.
        local speed30, distance30, gap30 = wipeout(w, fix, 1 / 30 + 1e-6, 1000, c.seconds)
        local speed, distance, gap = wipeout(w, newFix(w), 1 / c.fps, c.origin, c.seconds)
        -- Two steps of the grid, or 1%.
        local spacing = 2 ^ (math.floor(math.log(c.origin, 2)) - 23)
        assert(math.abs(speed - speed30) < math.max(2 * spacing * c.fps, 0.01 * speed30), string.format("speed %.1f, 30 FPS %.1f", speed, speed30))
        assert(math.abs(gap / gap30 - 1) < 0.01, string.format("yaw left %.1f, 30 FPS %.1f", gap, gap30))
        assert(math.abs(distance / distance30 - 1) < 0.06, string.format("slid %.1f, 30 FPS %.1f", distance, distance30))
    end,
    breaks = {
        { file = FIX, old = "tuning[field] = scaled(tuned.own[field], ctx.dt)", new = "tuning[field] = tuned.own[field]" },
        { file = FIX, old = "tuning[FRICTION] = wholeStepFriction(tuned.own[FRICTION], ctx)", new = "" },
        { file = FIX, old = "REFERENCE_STEPS * dt / steps", new = "REFERENCE_STEPS * dt" },
        { file = FIX, old = 'local FIELDS = { "CrashFriction", "AirLevelInterp" }', new = 'local FIELDS = { "CrashFriction" }' },
    },
}

H.property {
    name = "the skateboard's own tuning comes back when Spyro stops skating, the framerate drops or he goes away",
    world = "mod", cases = 60,
    gen = function(r) return { dt = 1 / r:int(35, 500), way = r:int(1, 6), frames = r:int(1, 20) } end,
    check = function(w, c)
        local fix, cmc = newFix(w), component()
        for _ = 1, c.frames do tick(w, fix, cmc, c.dt) end
        assert(not own(cmc), "the tuning was never scaled")
        if c.way == 1 then
            cmc.MovementMode, cmc.CustomMovementMode = 1, 0
            tick(w, fix, cmc, c.dt)
        elseif c.way == 2 then cmc.CustomMovementMode = 2 tick(w, fix, cmc, c.dt)
        elseif c.way == 3 then tick(w, fix, cmc, 1 / 30)
        elseif c.way == 4 then fix.reset()
        elseif c.way == 5 then fix.disable({}, "error")
        else tick(w, fix, component(), c.dt) end
        assert(own(cmc), "left scaled after way " .. c.way)
    end,
    breaks = {
        { file = FIX, old = "for _, field in ipairs(FIELDS) do tuning[field] = t.own[field] end", new = "" },
        { file = FIX, old = "if tuned and tuned.address ~= address then restore() end", new = "" },
    },
}

H.property {
    name = "a skateboard component freed with its level is left alone",
    world = "mod", cases = 10,
    gen = function(r) return { dt = 1 / r:int(35, 500) } end,
    check = function(w, c)
        local fix, cmc = newFix(w), component()
        tick(w, fix, cmc, c.dt)
        cmc.valid, cmc.SkateTuning = false, nil
        setmetatable(cmc, { __index = function(_, k) error("read " .. k .. " of a freed component") end })
        fix.reset()
    end,
    breaks = { { file = FIX, old = "if not (t and t.cmc:IsValid()) then return end", new = "if not t then return end" } },
}
