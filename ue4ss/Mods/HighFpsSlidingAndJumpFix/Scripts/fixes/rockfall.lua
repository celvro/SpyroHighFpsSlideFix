-- Dino Mines' tunnel rocks fall 13 units per tick: turned into 390 units/s (docs/findings/dino-mines-rocks.md).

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
    if rock.exploded then return end -- it landed, so the body did not move it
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
