-- A skateboard wipeout slides and turns as at 30 FPS: CrashFriction and AirLevelInterp are applied per movement substep
-- without dt, so they get the share of the frame's length (docs/findings/skateboard.md).

local config = require("config")
local movement = require("lib.movement")
local util = require("lib.util")

local fix = { name = "skateboard wipeout fix", enabled = config.FIX_SKATEBOARD_CRASH }

local MOVE_CUSTOM, CUSTOM_SKATEBOARD = 6, 4
local SUBSTEP_FPS = 59.999996 -- the game skates in ceil(dt * this) equal steps
local REFERENCE_STEPS = 90    -- of them a second at 30 FPS: three a frame, whose dt is a hair over 1/30
local FIELDS = { "CrashFriction", "AirLevelInterp" }
local FRICTION = "CrashFriction"

local tuned = nil -- the component whose tuning is scaled, with the game's own values
local owed = 0    -- seconds of a wipeout whose friction the game has not taken off yet

local function restore()
    local t = tuned
    tuned, owed = nil, 0
    if not (t and t.cmc:IsValid()) then return end
    local tuning = t.cmc.SkateTuning
    for _, field in ipairs(FIELDS) do tuning[field] = t.own[field] end
end

-- The per-substep share that takes as much away over a second as `share` does at 30 FPS.
local function scaled(share, dt)
    local steps = math.max(1, math.ceil(dt * SUBSTEP_FPS))
    return 1 - (1 - share) ^ (REFERENCE_STEPS * dt / steps)
end

-- The game takes the speed from the rounded position, so a loss smaller than one step of the float32 grid never happens:
-- it is saved up and taken off in whole steps.
local function wholeStepFriction(own, ctx)
    local at, v, dt = ctx.pawn:K2_GetActorLocation(), ctx.vel, ctx.dt
    local steps = math.max(math.abs(v.X) / movement.floatSpacing(at.X), math.abs(v.Y) / movement.floatSpacing(at.Y)) * dt
    owed = owed + dt
    local loss = math.floor((1 - (1 - own) ^ (REFERENCE_STEPS * owed)) * steps + 0.5)
    if loss < 1 then return 0 end
    if loss >= steps then
        owed = 0
        return 1
    end
    owed = owed - math.log(1 - loss / steps) / math.log(1 - own) / REFERENCE_STEPS
    return loss / steps
end

function fix.update(ctx)
    local cmc = ctx.cmc
    if ctx.mode ~= MOVE_CUSTOM or cmc.CustomMovementMode ~= CUSTOM_SKATEBOARD or not util.aboveReferenceFps(ctx.dt) then
        if tuned then restore() end
        return
    end
    local address = cmc:GetAddress()
    if tuned and tuned.address ~= address then restore() end
    local tuning = cmc.SkateTuning
    if not tuned then
        local own = {}
        for _, field in ipairs(FIELDS) do own[field] = tuning[field] end
        tuned = { cmc = cmc, address = address, own = own }
    end
    for _, field in ipairs(FIELDS) do tuning[field] = scaled(tuned.own[field], ctx.dt) end
    -- Longer frames have two substeps, and lose more than a step in each.
    if ctx.dt * SUBSTEP_FPS <= 1 and cmc:IsSkateboardCrashing() == true then
        tuning[FRICTION] = wholeStepFriction(tuned.own[FRICTION], ctx)
    else
        owed = 0
    end
end

fix.reset = restore
fix.disable = restore

return fix
