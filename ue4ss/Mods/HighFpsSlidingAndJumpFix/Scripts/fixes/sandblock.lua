-- Seashell Shore's sand blocks add their fall speed per tick: put on the 30 FPS curve (docs/findings/sheila-sand-blocks.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local profiler = require("profiler")
local util = require("lib.util")

local fix = { name = "Seashell Shore sand block fall fix", enabled = config.FIX_SAND_BLOCK_FALL, failed = false }

local hook = {
    class = "BP_LS305_SandBlock_C",
    path = "/LS305_SeashellShore/Blueprints/BP_LS305_SandBlock.BP_LS305_SandBlock_C:ReceiveTick",
    hooked = nil, failures = 0, retryIn = 0, lookups = 1,
}

local GRAVITY_30 = 9.8 / util.REFERENCE_DT / 2 -- 147: half the 30 FPS per-second gain of the per-tick step

local handled = {} -- block address -> engine.frame of the last correction (pre and post both call)
local falls = {}   -- block address -> { z0, elapsed } while it falls under the fix
local SPOT = { X = 0, Y = 0, Z = 0 }
local HIT = {}

local function correct(block, dt)
    local address = block:GetAddress()
    if not (block.Falling and block.On) then
        falls[address] = nil
        return
    end
    local fall = falls[address]
    -- Once a short tick has started a fall, long ones count too, or the block would stall on them.
    if not fall and not util.aboveReferenceFps(dt) then return end
    if handled[address] == engine.frame then return end
    handled[address] = engine.frame
    local location = block:K2_GetActorLocation()
    if not fall then
        -- The body's Speed is -9.8 x the time fallen.
        local fallen = -block.Speed / 9.8
        if fallen <= dt * 1.5 then
            fall = { z0 = location.Z - block.Speed, elapsed = 0 }
        else
            fall = { z0 = location.Z + GRAVITY_30 * (fallen * fallen + fallen * util.REFERENCE_DT), elapsed = fallen - dt }
        end
        falls[address] = fall
    end
    fall.elapsed = fall.elapsed + dt
    local t = fall.elapsed
    local z = fall.z0 - GRAVITY_30 * (t * t + t * util.REFERENCE_DT)
    local target = block.Target
    if z <= target.Z then
        block:K2_SetActorLocation(target, false, util.clearHit(HIT), false)
        block.Falling = false
        block.Speed = 0
        block:SetActorTickEnabled(false)
        falls[address] = nil
        return
    end
    SPOT.X, SPOT.Y, SPOT.Z = location.X, location.Y, z
    block:K2_SetActorLocation(SPOT, false, util.clearHit(HIT), false)
    block.Speed = 0
end

local onTick = profiler.wrapHook("sandblock", function(context, deltaSeconds)
    if fix.failed then return end
    local ok, err = pcall(function() correct(context:get(), deltaSeconds:get()) end)
    if not ok then
        fix.failed = true
        log("%s disabled after hook error: %s", fix.name, tostring(err))
    end
end)

function fix.update()
    local result = lookup.hookLevelFunction(hook, onTick, fix.name)
    if result == "hooked" then handled, falls = {}, {} end
    if result == "failed" then fix.failed = true end
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", hook.class, hook)
end

return fix
