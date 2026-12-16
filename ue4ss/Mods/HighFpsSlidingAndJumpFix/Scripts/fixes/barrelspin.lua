-- Bamboo Terrace's barrels and boulders spin RotationAxis per tick: turned into 30 of them a second
-- (docs/findings/bamboo-barrels.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local profiler = require("profiler")
local util = require("lib.util")

local fix = { name = "Bamboo Terrace barrel spin fix", enabled = config.FIX_BARREL_SPIN, failed = false }

local hook = {
    class = "BP_LS314_DestructibleBarrel_C",
    path = "/LS314_BambooTerrace/Blueprints/BP_LS314_DestructibleBarrel.BP_LS314_DestructibleBarrel_C:ReceiveTick",
    hooked = nil, failures = 0, retryIn = 0, lookups = 1,
}

local handled = {} -- barrel address -> engine.frame of the last correction (pre and post both call)
local EXTRA = { Pitch = 0, Yaw = 0, Roll = 0 }
local HIT = {}

local function correct(barrel, dt)
    if not barrel.Rolling or not util.aboveReferenceFps(dt) then return end
    local address = barrel:GetAddress()
    if handled[address] == engine.frame then return end
    handled[address] = engine.frame
    local axis = barrel.RotationAxis
    local scale = dt / util.REFERENCE_DT - 1
    EXTRA.Pitch, EXTRA.Yaw, EXTRA.Roll = axis.Pitch * scale, axis.Yaw * scale, axis.Roll * scale
    barrel.Capsule:K2_AddLocalRotation(EXTRA, false, util.clearHit(HIT), false)
end

local onTick = profiler.wrapHook("barrelspin", function(context, deltaSeconds)
    if fix.failed then return end
    local ok, err = pcall(function() correct(context:get(), deltaSeconds:get()) end)
    if not ok then
        fix.failed = true
        log("%s disabled after hook error: %s", fix.name, tostring(err))
    end
end)

function fix.update()
    local result = lookup.hookLevelFunction(hook, onTick, fix.name)
    if result == "hooked" then handled = {} end
    if result == "failed" then fix.failed = true end
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", hook.class, hook)
end

return fix
