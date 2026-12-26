-- A charge that lands on ice slides on as fast as at 30 FPS (docs/findings/ice-landing.md): the frame he lands in still
-- accelerates as on ordinary ground, and only then does the ice take over, so the rest of a 30 FPS frame is added.
local config = require("config")
local util = require("lib.util")

local fix = { name = "ice landing fix", enabled = config.FIX_ICE_LANDING }

local CHARGE_AIR_SPEED = 350    -- MaxWalkSpeed is 358 in an airborne charge, 185 in a jump
local CHARGE_GROUND_SPEED = 458.5

local airCharge = false -- he was charging through the air in the frame before

function fix.update(ctx)
    local cmc = ctx.cmc
    local was = airCharge
    airCharge = ctx.mode == util.MOVE_FALLING and cmc.MaxWalkSpeed >= CHARGE_AIR_SPEED
    if not was or ctx.mode ~= util.MOVE_WALKING or cmc.GroundFriction ~= 0 or not util.aboveReferenceFps(ctx.dt) then return end

    local v = ctx.vel
    local speed = math.sqrt(v.X * v.X + v.Y * v.Y)
    local target = math.min(speed + cmc.MaxAcceleration * (util.REFERENCE_DT - ctx.dt), CHARGE_GROUND_SPEED)
    if speed < 1 or target <= speed then return end
    cmc.Velocity = { X = v.X * target / speed, Y = v.Y * target / speed, Z = v.Z }
end

function fix.reset() airCharge = false end

return fix
