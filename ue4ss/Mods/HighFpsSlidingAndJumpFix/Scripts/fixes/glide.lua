-- Glide start time and glide distance as at 30 FPS (docs/findings/jump-glide.md).
-- Never raise Spyro during a glide: the game takes it for a ledge and cancels into a hover.

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local movement = require("lib.movement")
local util = require("lib.util")

local REFERENCE_FPS = util.REFERENCE_FPS
local REFERENCE_DT = util.REFERENCE_DT
local MOVE_WALKING = util.MOVE_WALKING
local MOVE_NAV_WALKING = 2
local MOVE_FLYING = 5
-- GE_SpyroGliding overrides these; surface swimming and flight levels also use MovementMode Flying.
local GLIDE_MAX_ACCELERATION = 850
local GLIDE_BRAKING_DECELERATION = 1000

local WAIT_FUNCTION = "/CharacterCommon/AbilitySystem/GameplayAbilities/Spyro/GA_Spyro_Jump.GA_Spyro_Jump_C:StartWaitForGlide"

local fix = { name = "glide fix", enabled = config.FIX_GLIDE_START or config.FIX_GLIDE_DISTANCE }

local last = nil -- { x, y, ex, ey }: the last location and the rounding error carried
local announced = false

-- { ability, jumpStart, waitEnd, fired (the game's wait ended), pressedAt }, until the glide starts or he lands.
local gate = nil
local pawnAddress = nil
local OFFSET = { X = 0, Y = 0, Z = 0 }
local SWEEP_HIT = {}
local hook = { lookups = 3, retryIn = 0 }
local startFailed = false

local function isGliding(ctx)
    local cmc = ctx.cmc
    return ctx.mode == MOVE_FLYING and cmc.MaxAcceleration == GLIDE_MAX_ACCELERATION
        and cmc.BrakingDecelerationFlying == GLIDE_BRAKING_DECELERATION
        and not ctx.pawn:IsPlayingRootMotion()
end

-- Whole lattice steps of `err` once it reaches half a step, else 0.
local function wholeSteps(err, spacing)
    if math.abs(err) < spacing * 0.5 then return 0 end
    return math.floor(err / spacing + 0.5) * spacing
end

-- Rounds a time after the jump's start up to the 30 FPS frame grid that starts with the jump.
local function onReferenceGrid(jumpStart, time)
    return jumpStart + math.ceil((time - jumpStart) * REFERENCE_FPS - 1e-4) / REFERENCE_FPS
end

-- Runs in the jump's first frame, whose move began one dt earlier.
local function onWait(context, duration)
    local ability = context:get()
    local character = ability.OwnerCharacter
    if not (character and character:IsValid()) or character:GetAddress() ~= pawnAddress then return end
    local statics = engine.getGameplayStatics()
    local dt = statics:GetWorldDeltaSeconds(character)
    if not util.aboveReferenceFps(dt) then gate = nil return end
    local jumpStart = statics:GetTimeSeconds(character) - dt
    gate = {
        ability = ability, jumpStart = jumpStart, fired = false, pressedAt = nil,
        waitEnd = jumpStart + REFERENCE_DT + math.ceil(duration:get() * REFERENCE_FPS - 1e-4) / REFERENCE_FPS,
    }
end

local function onWaitGuarded(context, duration)
    if startFailed then return end
    local ok, err = pcall(onWait, context, duration)
    if not ok then
        startFailed = true
        gate = nil
        log("glide start fix disabled after hook error: %s", tostring(err))
    end
end

-- Hands the flags back as the game left them (the wait's end, a press) and lets it carry on.
local function release(g, startNow)
    gate = nil
    local ability = g.ability
    if not ability:IsValid() then return end
    if startNow or (g.fired and g.pressedAt) then
        ability.WaitForGlideElapsed = true
        ability:OnGlideRequested()
    else
        ability.WaitForGlideElapsed = g.fired
        ability.GlideRequested = g.pressedAt ~= nil
    end
end

local function updateStart(ctx, gliding)
    if not config.FIX_GLIDE_START or startFailed then return end
    -- Registered as both the pre and the post callback: this UE4SS build only calls one for Blueprints.
    lookup.registerBlueprintHook(hook, WAIT_FUNCTION, onWaitGuarded, onWaitGuarded, "glide wait")
    pawnAddress = ctx.pawn:GetAddress()
    local g = gate
    if not g then return end
    local ability = g.ability
    if ctx.mode == MOVE_WALKING or ctx.mode == MOVE_NAV_WALKING or gliding or not ability:IsValid() then
        -- Landed, or a glide started some other way: the jump ability resets the flags on its next jump.
        gate = nil
        return
    end
    if not util.aboveReferenceFps(ctx.dt) then release(g, false) return end

    -- The frame that just finished: note what the game set, then hold both flags off again.
    local now = engine.getGameplayStatics():GetTimeSeconds(ctx.pawn)
    if ability.WaitForGlideElapsed then
        g.fired = true
        ability.WaitForGlideElapsed = false
    end
    if ability.GlideRequested then
        -- Handled at the start of the frame that just finished, so pressed during the one before.
        g.pressedAt = g.pressedAt or onReferenceGrid(g.jumpStart, now - ctx.dt * 1.5)
        ability.GlideRequested = false
    end

    if not g.pressedAt then return end
    -- The glide's first move is the next frame's: start on the update nearest the time.
    local startAt = math.max(g.waitEnd, g.pressedAt)
    if now >= startAt - ctx.dt * 0.5 then release(g, true) end
end

local function updateDistance(ctx, gliding)
    local dt = ctx.dt
    if not config.FIX_GLIDE_DISTANCE or not gliding or not util.aboveReferenceFps(dt) then
        last = nil
        return
    end
    local pawn = ctx.pawn
    local loc = pawn:K2_GetActorLocation()
    local x, y = loc.X, loc.Y
    if not last then
        last = { x = x, y = y, ex = 0, ey = 0 }
        if not announced then
            announced = true
            log("glide distance fix active")
        end
        return
    end

    local sx, sy = movement.floatSpacing(x), movement.floatSpacing(y)
    local vel = ctx.vel
    local rx, ry = vel.X * dt - (x - last.x), vel.Y * dt - (y - last.y)
    -- More than rounding can explain: something else moved him. Count from here.
    if math.abs(rx) > sx * 1.01 or math.abs(ry) > sy * 1.01 then
        last.x, last.y, last.ex, last.ey = x, y, 0, 0
        return
    end
    local ex, ey = last.ex + rx, last.ey + ry
    local ox, oy = wholeSteps(ex, sx), wholeSteps(ey, sy)
    if ox ~= 0 or oy ~= 0 then
        OFFSET.X, OFFSET.Y = ox, oy
        pawn:K2_AddActorWorldOffset(OFFSET, true, util.clearHit(SWEEP_HIT), false)
        local moved = pawn:K2_GetActorLocation()
        local mx, my = moved.X - x, moved.Y - y
        -- A blocked sweep moves less than asked: drop the carried error rather than push into the wall.
        if math.abs(mx - ox) > sx * 0.5 or math.abs(my - oy) > sy * 0.5 then
            last.x, last.y, last.ex, last.ey = moved.X, moved.Y, 0, 0
            return
        end
        x, y, ex, ey = moved.X, moved.Y, ex - mx, ey - my
    end
    last.x, last.y, last.ex, last.ey = x, y, ex, ey
end

function fix.update(ctx)
    local gliding = isGliding(ctx)
    updateDistance(ctx, gliding)
    updateStart(ctx, gliding)
end

function fix.reset()
    last, gate = nil, nil
end

-- Never leave a jump with its glide held off.
function fix.disable(ctx)
    local g = gate
    if g then pcall(release, g, false) end
end

return fix
