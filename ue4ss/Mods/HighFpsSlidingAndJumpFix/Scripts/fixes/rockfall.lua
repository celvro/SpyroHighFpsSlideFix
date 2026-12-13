-- Dino Mines falling rocks (Spyro 3, LS332: the tunnel section)
--
-- Spyro entering a BP_LS_332_FallingRockManager box calls TriggerAvalanche on its rocks, which shows each rock
-- 400-600 units above its spot and plays Timeline_0 (7 s). BP_CES3332_FallingRock_Base's Timeline_0 update
-- (ExecuteUbergraph(355)) then does, every tick:
--   if rock.z > myManager.z: DefaultSceneRoot.K2_AddRelativeLocation((0, 0, -13))
--   else: doExplode (once: exploded = true, hidden, explosion and landing sound)
-- A fixed 13 units per tick: 390 u/s at 30 FPS, ~4050 u/s at 314 (measured with the probe's tickwatch,
-- docs/findings/dino-mines-rocks.md), so at high FPS a rock lands in a tenth of the time, before Spyro can react.
--
-- The hook runs after the update's body (see CLAUDE.md). When the body moved the rock (it is still not
-- exploded afterwards), this gives back 13 * (1 - dt * 30), so the tick's step is 13 * dt * 30: the 30 FPS
-- 390 u/s at every framerate. Ticks of 1/30 s or longer are left alone.

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local profiler = require("profiler")
local util = require("lib.util")

local fix = { name = "Dino Mines falling rock fix", enabled = config.FIX_FALLING_ROCKS, failed = false }

local hook = {
    class = "BP_CES3332_FallingRock_Base_C",
    path = "/LS332_DinoMines/Blueprints/BP_CES3332_FallingRock_Base.BP_CES3332_FallingRock_Base_C:Timeline_0__UpdateFunc",
    hooked = nil, failures = 0, retryIn = 0, lookups = 1,
}

local STEP = 13 -- units the update moves the rock down per tick

local handled = {} -- rock address -> engine.frame of the last correction (pre and post both call)
local OFFSET = { X = 0, Y = 0, Z = 0 }
local HIT = {}

local function correct(rock)
    if rock.exploded then return end -- the body exploded it (or it already had): it did not move
    local dt = engine.worldDeltaSeconds(rock) * rock.CustomTimeDilation
    if not util.aboveReferenceFps(dt) then return end
    local address = rock:GetAddress()
    if handled[address] == engine.frame then return end
    handled[address] = engine.frame
    OFFSET.Z = STEP * (1 - dt * util.REFERENCE_FPS)
    rock.DefaultSceneRoot:K2_AddRelativeLocation(OFFSET, false, util.clearHit(HIT), false)
end

local onUpdate = profiler.wrapHook("rockfall", function(context)
    if fix.failed then return end
    local ok, err = pcall(correct, context:get())
    if not ok then
        fix.failed = true
        log("%s disabled after hook error: %s", fix.name, tostring(err))
    end
end)

function fix.update()
    local result = lookup.hookLevelFunction(hook, onUpdate, fix.name)
    if result == "hooked" then handled = {} end
    if result == "failed" then fix.failed = true end
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", hook.class, hook)
end

return fix
