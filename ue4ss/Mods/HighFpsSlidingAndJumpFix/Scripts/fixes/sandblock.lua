-- Seashell Shore sand blocks (Spyro 3, LS305: Sheila's turret section)
--
-- When Sheila stomps a sand block, the block stacked on it (Above) drops into the gap. BP_LS305_SandBlock_C's
-- ReceiveTick moves a falling block (ExecuteUbergraph_BP_LS305_SandBlock(1018)):
--   if Falling and On:
--       Target = the block below's location
--       if z + Speed <= Target.z: land (set location to Target, Falling = false, Speed = 0, tick off)
--       else: Speed = Speed - DeltaSeconds * 9.8; z = z + Speed
-- Speed is used as a distance per tick, so the drop is a fixed sum of per-frame steps: the effective gravity
-- grows with the framerate (147 * t^2 units at 30 FPS, ten times that at 300).
--
-- Measured 2026-11-20 on B11/B12 with Spyro beside them (a far actor ticks every 0.1 s, which hides it), the
-- 117-unit drop after B11 is smashed: 30 FPS 0.866 s (twice), 320 FPS 0.273 s (twice). The block on top
-- refills the gap three times sooner, in Sheila's way.
--
-- The 30 FPS drop is z0 - 147 * (t^2 + t / 30) after t seconds (the per-tick sum written in time), so the
-- hook (which runs after the body) puts a falling block there instead, keeps Speed at 0 so the body's own
-- step and landing check stay out of the way, and lands it the way the body does once it reaches its target.
-- Ticks of 1/30 s or longer (30 FPS, and far actors' 0.1 s ticks) are left alone.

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
    if not util.aboveReferenceFps(dt) then return end
    if handled[address] == engine.frame then return end
    handled[address] = engine.frame
    local location = block:K2_GetActorLocation()
    local fall = falls[address]
    if not fall then
        -- First corrected tick: the body has just moved it by Speed, so it started at z - Speed.
        fall = { z0 = location.Z - block.Speed, elapsed = 0 }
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
