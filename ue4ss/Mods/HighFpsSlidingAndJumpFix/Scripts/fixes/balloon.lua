-- The balloonist's balloon and Moneybags' rocket turn their camera 0.5 deg per tick: turned into 15 deg/s (docs/findings/balloon-camera.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local util = require("lib.util")

local SPIN_PER_UPDATE = 0.5 -- deg the timeline update adds to the arm's yaw

local ROTATION = { Pitch = 0, Yaw = 0, Roll = 0 }
local SWEEP_HIT = {}

local fix = {
    name = "balloon camera spin fix",
    enabled = config.FIX_BALLOON_CAMERA_SPIN,
    failed = false,
}

-- One hook per transporter Blueprint, each with its own lookup bookkeeping (see lib/lookup.lua).
local targets = {
    {
        class = "BalloonTransporter_C",
        arm = "SpringArm",
        path = "/GameplayCommon/LevelMechanics/LevelStreaming/Actors/BalloonTransporter.BalloonTransporter_C:Timeline_0__UpdateFunc",
    },
    {
        class = "S3BalloonTransporter_C",
        arm = "SpringArm",
        path = "/GameplayCommon/LevelMechanics/LevelStreaming/Actors/S3BalloonTransporter.S3BalloonTransporter_C:Timeline_0__UpdateFunc",
    },
    {
        class = "S3RocketTransporter_C",
        arm = "SpringArm_0",
        path = "/GameplayCommon/LevelMechanics/LevelStreaming/Actors/S3RocketTransporter.S3RocketTransporter_C:Timeline_0_0__UpdateFunc",
    },
}

local lastFrame, lastActor = -1, nil -- the timeline updates once per tick: correct each call once

-- Runs after the update's body with this UE4SS build (see CLAUDE.md), so the 0.5 is already added.
local function onSpinUpdate(context, armName)
    local transporter = context:get()
    local address = transporter:GetAddress()
    if lastFrame == engine.frame and lastActor == address then return end
    lastFrame, lastActor = engine.frame, address
    local dt = engine.worldDeltaSeconds(transporter) * transporter.CustomTimeDilation
    if not util.aboveReferenceFps(dt) then return end
    local arm = transporter[armName]
    local rotation = arm.RelativeRotation
    ROTATION.Pitch, ROTATION.Roll = rotation.Pitch, rotation.Roll
    ROTATION.Yaw = rotation.Yaw - SPIN_PER_UPDATE + SPIN_PER_UPDATE * dt * util.REFERENCE_FPS
    arm:K2_SetRelativeRotation(ROTATION, false, util.clearHit(SWEEP_HIT), false)
end

for _, target in ipairs(targets) do
    target.hooked, target.failures, target.retryIn, target.lookups = nil, 0, 0, 1
    target.callback = function(context)
        if fix.failed then return end
        local ok, err = pcall(onSpinUpdate, context, target.arm)
        if not ok then
            fix.failed = true
            log("balloon camera spin fix disabled after hook error: %s", tostring(err))
        end
    end
end

local function hookTarget(target)
    local fn = lookup.find(target, target.path)
    if not fn then return end
    local address = fn:GetAddress()
    if address == target.hooked then target.lookups = 0 return end
    target.lookups = math.max(target.lookups, 1)
    local ok, result = pcall(lookup.registerOnce, target.path, target.callback)
    if ok then
        target.hooked = address
        target.lookups = 0
        target.failures = 0
        log("balloon camera spin hook %s (%s)", result, target.class)
    else
        target.failures = target.failures + 1
        if target.failures >= lookup.MAX_FAILURES then
            fix.failed = true
            log("balloon camera spin fix disabled: RegisterHook failed: %s", tostring(result))
        end
    end
end

function fix.update()
    if fix.failed then return end
    for _, target in ipairs(targets) do hookTarget(target) end
end

if fix.enabled then
    for _, target in ipairs(targets) do
        lookup.watch("/Script/Engine.BlueprintGeneratedClass", target.class, target)
    end
end

return fix
