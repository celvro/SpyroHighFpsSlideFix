-- fixes/icelanding.lua: docs/findings/ice-landing.md
local H = require("harness")
local M = require("engine_model")
local FIX = "mod:fixes/icelanding.lua"
local FALL, WALK = 3, 1

-- One landing: the game's own acceleration of the landing frame, then the ice (or not); returns the speed after it.
local function land(w, c, dt)
    M.mod(w, { FIX_ICE_LANDING = true, FIX_MOUSE_CHARGE_STEERING = false })
    local charge, fix = w.require("fixes.charge"), w.require("fixes.icelanding") -- as main.lua orders them
    local pawn = M.object { IGetIsCharging = function(_, out) out.IsCharging = c.charging end }
    local cmc = M.object { MaxWalkSpeed = c.charging and 358 or 185, GroundFriction = 8, MaxAcceleration = 1000, Velocity = M.vec(0, c.speed, -300) }
    local function tick(mode)
        w.frame(dt)
        local ctx = { pawn = pawn, cmc = cmc, mode = mode, vel = cmc.Velocity, dt = dt }
        charge.update(ctx)
        fix.update(ctx)
    end
    tick(c.fromGround and WALK or FALL)
    cmc.Velocity = M.vec(0, c.charging and math.min(c.speed + 1000 * dt, 458.5) or c.speed)
    cmc.GroundFriction, cmc.MaxWalkSpeed = c.ice and 0 or 8, c.ice and 205 or 458.5
    if c.reset then fix.reset() end
    tick(WALK)
    local landed = M.speed(cmc)
    tick(WALK)
    assert(M.speed(cmc) == landed, "added again in the next frame")
    return landed
end

H.property {
    name = "a charge that lands on ice slides on at the 30 FPS speed",
    world = "mod", cases = 60,
    gen = function(r) return { fps = r:int(35, 500), speed = r:int(100, 458), charging = true, ice = true } end,
    check = function(w, c)
        local at30, fast = land(w, c, 1 / 30), land(w, c, 1 / c.fps)
        assert(math.abs(fast - at30) < 0.1, string.format("%.1f, 30 FPS %.1f", fast, at30))
    end,
    breaks = {
        { file = FIX, old = "(util.REFERENCE_DT - ctx.dt)", new = "0" },
        { file = FIX, old = "CHARGE_GROUND_SPEED)\n", new = "1000)\n" },
    },
}

H.property {
    name = "landings that are no charge onto ice keep their speed",
    world = "mod", cases = 60,
    gen = function(r) return { fps = r:int(35, 500), speed = r:int(100, 400), way = r:int(1, 4) } end,
    check = function(w, c)
        c.charging, c.ice, c.reset, c.fromGround = c.way ~= 1, c.way ~= 2, c.way == 3, c.way == 4
        local own = c.charging and c.speed + 1000 / c.fps or c.speed
        assert(math.abs(land(w, c, 1 / c.fps) - own) < 0.001, "changed after way " .. c.way)
    end,
    breaks = {
        { file = FIX, old = "cmc.GroundFriction ~= 0 or", new = "" },
        { file = FIX, old = "airCharge = ctx.mode == util.MOVE_FALLING and", new = "airCharge =" },
        { file = FIX, old = "and cmc.MaxWalkSpeed >= util.CHARGE_MIN_WALK_SPEED", new = "" },
        { file = FIX, old = "function fix.reset() airCharge = false end", new = "function fix.reset() end" },
    },
}
