-- fixes/chargerelease.lua: docs/findings/charge-release.md
local H = require("harness")
local M = require("engine_model")
local RELEASE = "mod:fixes/chargerelease.lua"

-- GA_Spyro_Charge as its Blueprint runs it. Returns a frame(dt, pressed) step and the state it changes.
local function charger(w, fixOn)
    M.mod(w, { FIX_CHARGE_RELEASE = fixOn })
    local fix = w.require("fixes.chargerelease")
    local pawn = M.object { bIsChargePressed = false, IsAutoCharging = false }
    local ability = M.object { MinTimeElasped = true, OwnerCharacter = pawn }
    local s = { charging = false, time = 0, speed = 0, distance = 0, ability = ability, fix = fix }
    function pawn:IGetIsCharging(out) out.IsCharging = s.charging end
    local clock, timers = 0, {}
    local ctx = { pawn = pawn, cmc = M.object {}, mode = 3, vel = M.vec() }
    for _ = 1, 200 do w.frame(1 / 320) ctx.dt = 1 / 320 if fixOn then fix.update(ctx) end end
    -- repeats: the press event comes every frame while the button is held, as in pad play
    function s.frame(dt, pressed, repeats)
        w.frame(dt)
        pawn.bIsChargePressed = pressed
        local starts, ends = pressed and not s.charging, false
        if starts then
            s.charging = true
        end
        local waits = starts or repeats and pressed and s.charging
        if waits then
            ability.MinTimeElasped = false
            if fixOn then w.callHook(ability) end
        elseif s.charging and not pressed then
            ends = ability.MinTimeElasped -- the frame that ends it still accelerates
        end
        local before = s.speed
        s.speed = s.charging and s.speed + 1000 * dt or math.max(0, s.speed - 500 * dt)
        s.distance = s.distance + (before + s.speed) / 2 * dt
        if s.charging then s.time = s.time + dt end
        if ends then s.charging = false end
        clock = clock + dt
        while timers[1] and clock > timers[1] - 1e-6 do
            ability.MinTimeElasped = true
            table.remove(timers, 1)
        end
        if waits then timers[#timers + 1] = clock + 0.2 end
        ctx.dt = dt
        if fixOn then fix.update(ctx) end
    end
    return s
end

-- One press of `hold` seconds, seen for 0.7 s from the press on.
local function tap(w, fps, hold, fixOn, repeats)
    local s, dt = charger(w, fixOn), 1 / fps
    for n = 0, math.floor(0.7 * fps + 0.5) - 1 do s.frame(dt, n * dt < hold - 1e-6, repeats) end
    return s
end

H.property {
    name = "a charge lasts and carries as far as at 30 FPS, tapped or held, its press sent once or every frame, and the game's own 30 FPS charge is untouched",
    world = "mod",
    gen = function(r) return { fps = r:int(60, 500), frames = r:int(3, 14), repeats = r:pick { true, false } } end,
    check = function(w, c)
        local hold, dt = c.frames / 30, 1 / c.fps
        local game = tap(H.world("mod"), 30, hold, false, c.repeats)
        H.near(game.time, math.max(8, c.frames + 1) / 30, 1e-6, "the model's 30 FPS charge")
        local fixed = tap(w, c.fps, hold, true, c.repeats)
        H.near(fixed.time, game.time, 1.5 * dt, "seconds charging")
        H.near(fixed.distance, game.distance, 800 * dt, "distance")
        H.near(tap(H.world("mod"), 30, hold, true, c.repeats).time, game.time, 1e-6, "seconds charging at 30 FPS with the fix")
    end,
    breaks = {
        { file = RELEASE, old = "math.max(began + MIN_CHARGE, c.held + REFERENCE_DT)", new = "math.max(began + MIN_TIME, c.held + REFERENCE_DT)" },
        { file = RELEASE, old = "math.max(began + MIN_CHARGE, c.held + REFERENCE_DT)", new = "began + MIN_CHARGE" },
        { file = RELEASE, old = "REFERENCE_DT + util.frameGap30(MIN_TIME)", new = "2 * util.frameGap30(MIN_TIME)" },
        { file = RELEASE, old = "local began = c.starts[c.oldest]", new = "local began = c.starts[c.newest]" },
    },
}

H.property {
    name = "a charge always ends after its button is let go: pressed again, slowed to 30 FPS, or its fix dropped midway",
    world = "mod",
    gen = function(r)
        return { fps = r:int(60, 500), at = r:float(0.05, 0.6), hold = r:float(0.1, 0.5), what = r:pick { "slow", "disable", "reset", "again" } }
    end,
    check = function(w, c)
        local s, dt, t, dropped = charger(w, true), 1 / c.fps, 0, false
        while t < 2 do
            local step = (c.what == "slow" and t >= c.at) and 1 / 30 or dt
            if not dropped and t >= c.at and (c.what == "disable" or c.what == "reset") then
                dropped = true
                s.fix[c.what]({})
            end
            s.frame(step, t < c.hold or c.what == "again" and t >= c.hold + 0.04 and t < c.hold + 0.2)
            t = t + step
        end
        assert(not s.charging, "still charging")
    end,
    breaks = {
        { file = RELEASE, old = "if c and c.touched and c.ability:IsValid() then c.ability.MinTimeElasped = true end", new = "" },
        { file = RELEASE, old = "return c.elapsed >= began + c.first + MIN_TIME - 1e-3 end", new = "return false end" },
    },
}
