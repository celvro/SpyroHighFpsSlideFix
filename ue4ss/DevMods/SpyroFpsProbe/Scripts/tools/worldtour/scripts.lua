-- Usage: a world tour input script is a list of phases, each held for `dur` seconds of game time:
--   axes = { leftY = 1 }  sticks held;  hold = { "jump" }  buttons held;  tap = { button = "jump", period = 1.0, width = 0.2 }
-- Start and end each with a still phase, and name it in a route stop (tools/routes.lua).
local scripts = {}

local STILL = { dur = 0.5 }

scripts.list = {
    walk = { STILL, { dur = 3.0, axes = { leftY = 1 } }, STILL },
    walkDiagonal = { STILL, { dur = 3.0, axes = { leftY = 1, leftX = 1 } }, STILL },
    walkTurn = { STILL, { dur = 1.5, axes = { leftY = 1 } }, { dur = 1.5, axes = { leftY = 1, leftX = 1 } },
                 { dur = 1.5, axes = { leftX = 1 } }, STILL },
    startStop = { STILL, { dur = 0.4, axes = { leftY = 1 } }, { dur = 0.4 }, { dur = 0.4, axes = { leftY = 1 } },
                  { dur = 0.4 }, { dur = 0.4, axes = { leftY = 1 } }, STILL },

    jump = { STILL, { dur = 0.6, hold = { "jump" } }, { dur = 2.0 }, STILL },
    hop = { STILL, { dur = 0.06, hold = { "jump" } }, { dur = 2.0 }, STILL },
    runJump = { STILL, { dur = 1.5, axes = { leftY = 1 } },
                { dur = 0.6, axes = { leftY = 1 }, hold = { "jump" } }, { dur = 2.0, axes = { leftY = 1 } }, STILL },
    doubleJump = { STILL, { dur = 0.6, hold = { "jump" } }, { dur = 0.3 }, { dur = 0.6, hold = { "jump" } },
                   { dur = 2.0 }, STILL },

    glide = { STILL, { dur = 0.6, axes = { leftY = 1 }, hold = { "jump" } }, { dur = 0.4, axes = { leftY = 1 } },
              { dur = 4.0, axes = { leftY = 1 }, hold = { "jump" } }, STILL },

    charge = { STILL, { dur = 3.0, axes = { leftY = 1 }, hold = { "charge" } }, STILL },
    chargeTurn = { STILL, { dur = 1.5, axes = { leftY = 1 }, hold = { "charge" } },
                   { dur = 1.5, axes = { leftY = 1, leftX = 1 }, hold = { "charge" } }, STILL },
    chargeJump = { STILL, { dur = 1.5, axes = { leftY = 1 }, hold = { "charge" } },
                   { dur = 0.6, axes = { leftY = 1 }, hold = { "charge", "jump" } },
                   { dur = 1.5, axes = { leftY = 1 }, hold = { "charge" } }, STILL },
    flame = { STILL, { dur = 0.2, hold = { "flame" } }, { dur = 2.0 }, STILL },

    camSpin = { STILL, { dur = 2.0, axes = { rightX = 1 } }, { dur = 2.0, axes = { rightX = -1 } }, STILL },
    camCenter = { STILL, { dur = 1.5, axes = { leftY = 1 } }, { dur = 1.5, axes = { triggerR = 1 } }, STILL },

    play = { STILL, { dur = 3.0, axes = { leftY = 1 }, tap = { button = "jump", period = 1.0, width = 0.2 } }, STILL },
    -- Walk into whoever starts a minigame, then play it.
    enterPlay = { STILL, { dur = 2.5, axes = { leftY = 1 } },
                  { dur = 3.0, axes = { leftY = 1 }, tap = { button = "jump", period = 1.0, width = 0.2 } },
                  { dur = 2.0 }, STILL },

    idle = { { dur = 8.0 } },

    -- Kill mode: several attacks, and time for the death to show in the samples.
    killFlame = { STILL, { dur = 0.2, hold = { "flame" } }, { dur = 0.8 }, { dur = 0.2, hold = { "flame" } },
                  { dur = 0.8 }, { dur = 0.2, hold = { "flame" } }, { dur = 0.8 },
                  { dur = 0.2, hold = { "flame" } }, { dur = 1.5 }, STILL },
    killCharge = { STILL, { dur = 1.6, axes = { leftY = 1 }, hold = { "charge" } }, { dur = 1.5 }, STILL },
}
scripts.list.killFlameBack = scripts.list.killFlame

-- How close he walks to the stop's character first: inside the flame's reach, and a run-up for a charge.
local APPROACH = { flame = 140, charge = 350, killFlame = 140, killFlameBack = 140, killCharge = 350 }
function scripts.approach(name)
    return APPROACH[name]
end

-- Only a script that pushes the left stick can show that the game has taken input away.
function scripts.walks(name)
    for _, phase in ipairs(scripts.list[name] or {}) do
        local axes = phase.axes
        if axes and ((axes.leftY or 0) ~= 0 or (axes.leftX or 0) ~= 0) then return true end
    end
    return false
end

function scripts.duration(name)
    local total = 0
    for _, phase in ipairs(scripts.list[name] or {}) do total = total + phase.dur end
    return total
end

function scripts.exists(name)
    return scripts.list[name] ~= nil
end

-- The phase covering `elapsed`, how far into it that is, and its index.
function scripts.phaseAt(name, elapsed)
    local start = 0
    for index, phase in ipairs(scripts.list[name] or {}) do
        if elapsed < start + phase.dur then return phase, elapsed - start, index end
        start = start + phase.dur
    end
    return nil, 0, nil
end

return scripts
