-- Camera centering speed, centering switch and stuck charge camera (docs/findings/charge-turn-camera.md).
-- The stuck camera fix also acts at 30 FPS.

local config = require("config")
local log = require("lib.log")
local spyro = require("lib.spyro")
local util = require("lib.util")

local STUCK_CAMERA_GROWTH = 8    -- gap growth (deg) since its minimum that counts as the camera falling behind
local STUCK_CAMERA_RELEASE = 1e6 -- turn modifier that passes the centering switch check whenever Spyro turns
local STUCK_CAMERA_LOG_GAP = 45 -- log releases while charging at gaps of at least this (deg); nil for none
local DEFAULT_TURN_MODIFIER = 5  -- m_ctrDecelAngleTurnModifier, if the first value we see is our own override

-- By component address, kept while there is no pawn: the same camera comes back still holding what we wrote.
local interps = {} -- { base, written } of m_ctrInterp
local turns = {}   -- { base, written } of m_ctrDecelAngleTurnModifier
local gapCamera, minGap = nil, nil -- the camera followed now and its smallest gap since the last release

local centeringFix = { name = "camera centering fix", enabled = config.FIX_CAMERA_CENTERING }
local switchFix = {
    name = "camera centering switch and stuck camera fixes",
    enabled = config.FIX_CAMERA_CENTERING_SWITCH or config.FIX_STUCK_CAMERA,
}

-- The FInterpTo speed that trails a moving target by the 30 FPS lag at this dt.
local function referenceInterpSpeed(speed, dt)
    if speed <= 0 then return speed end
    local refDt = util.REFERENCE_DT
    local refStep = math.min(speed * refDt, 1)
    local ratio = (1 - refStep) / refStep * refDt / dt -- (1 - f) / f that gives the 30 FPS lag
    return 1 / ((1 + ratio) * dt)
end

-- Runs before each world tick, so m_ctrInterp written here applies to the next frame's camera update.
function centeringFix.update(ctx)
    local component = spyro.followCamera(ctx.pawn)
    if not component then return end
    local address = component:GetAddress()
    local camera = interps[address]
    local current = component.m_ctrInterp

    -- A camera settings push, pop or transition changed the value, or a new camera took the address: new base below.
    if camera and current ~= camera.written then
        camera, interps[address] = nil, nil
    end

    if not util.aboveReferenceFps(ctx.dt) then
        if camera then component.m_ctrInterp = camera.base end
        interps[address] = nil
        return
    end
    if not camera then
        -- Only asked when the value changed under us (or at start), so this is rarely called.
        if component:IsTransitioning() then return end
        camera = { base = current }
        interps[address] = camera
    end
    component.m_ctrInterp = referenceInterpSpeed(camera.base, ctx.dt)
    camera.written = component.m_ctrInterp -- read back: the property stores a float
end

function centeringFix.disable(ctx)
    pcall(function()
        local component = ctx.pawn.FollowCamera
        local camera = interps[component:GetAddress()]
        if camera and component.m_ctrInterp == camera.written then component.m_ctrInterp = camera.base end
    end)
    interps = {}
end

function switchFix.update(ctx)
    local pawn, dt = ctx.pawn, ctx.dt
    local component = spyro.followCamera(pawn)
    if not component then gapCamera = nil return end
    local address = component:GetAddress()
    if gapCamera ~= address then gapCamera, minGap = address, nil end
    local switch = turns[address]
    local current = component.m_ctrDecelAngleTurnModifier
    if not switch then
        switch = { base = current < STUCK_CAMERA_RELEASE / 2 and current or DEFAULT_TURN_MODIFIER }
        turns[address] = switch
    elseif current ~= switch.written and current < STUCK_CAMERA_RELEASE / 2 then
        switch.base = current
    end

    local value = switch.base
    if config.FIX_CAMERA_CENTERING_SWITCH and util.aboveReferenceFps(dt) then
        value = switch.base / (util.REFERENCE_FPS * dt)
    end
    if config.FIX_STUCK_CAMERA then
        local gap = math.abs(util.wrapDegrees(pawn:K2_GetActorRotation().Yaw - ctx.pc:GetControlRotation().Yaw))
        if not minGap or gap < minGap then minGap = gap end
        if gap - minGap >= STUCK_CAMERA_GROWTH then
            value = STUCK_CAMERA_RELEASE
            if STUCK_CAMERA_LOG_GAP and gap >= STUCK_CAMERA_LOG_GAP then
                local chargeOk, charging = pcall(spyro.isCharging, pawn)
                if chargeOk and charging then
                    log("stuck camera release: gap %.1f deg, grew from %.1f", gap, minGap)
                end
            end
            minGap = gap
        end
    end
    if value ~= current then component.m_ctrDecelAngleTurnModifier = value end
    switch.written = component.m_ctrDecelAngleTurnModifier -- read back: the property stores a float
end

function switchFix.reset()
    gapCamera = nil
end

function switchFix.disable(ctx)
    pcall(function()
        local component = ctx.pawn.FollowCamera
        local switch = turns[component:GetAddress()]
        if switch then component.m_ctrDecelAngleTurnModifier = switch.base end
    end)
    turns = {}
end

return { centering = centeringFix, switch = switchFix }
