-- A tapped or released charge ends when it does at 30 FPS (docs/findings/charge-release.md): the ability asks for its
-- end every frame, and MinTimeElasped (the game's spelling) refuses it until then.

local config = require("config")
local log = require("lib.log")
local lookup = require("lib.lookup")
local spyro = require("lib.spyro")
local util = require("lib.util")

local CLASS = "GA_Spyro_Charge_C"
local WAIT_FUNCTION = "/CharacterCommon/AbilitySystem/GameplayAbilities/Spyro/GA_Spyro_Charge.GA_Spyro_Charge_C:WaitForMinTimeElapsed"
local MIN_TIME = 0.2 -- WaitForMinTimeElapsed's WaitDelay
local REFERENCE_DT = util.REFERENCE_DT
local MIN_CHARGE = REFERENCE_DT + util.frameGap30(MIN_TIME) -- the shortest charge at 30 FPS, its first frame included

local fix = { name = "charge release fix", enabled = config.FIX_CHARGE_RELEASE }

local hook = { registered = false, failed = false, retryIn = 0, lookups = 3 }
local pawnAddress = nil
-- { ability, address, elapsed (since the first frame began), first (that frame's length), held (elapsed when last pressed), touched,
--   starts, oldest, newest (when each minimum time still running began) }
local charge = nil

-- Runs in the charge's first frame, and again for every press event during it, which a held pad button may repeat each frame.
-- The game refuses the end again then, but the timers already running still allow it: the oldest one left decides.
local function onWait(context)
    local ability = context:get()
    local character = ability.OwnerCharacter
    if not (character and character:IsValid()) or character:GetAddress() ~= pawnAddress then return end
    local address = ability:GetAddress()
    local c = charge
    if not c or c.address ~= address then
        c = { ability = ability, address = address, elapsed = 0, first = nil, held = 0, touched = false, starts = {}, oldest = 1, newest = 0 }
        charge = c
    end
    while c.oldest <= c.newest and c.starts[c.oldest] + MIN_CHARGE - REFERENCE_DT <= c.elapsed + 1e-4 do
        c.starts[c.oldest] = nil
        c.oldest = c.oldest + 1
    end
    c.newest = c.newest + 1
    c.starts[c.newest] = c.elapsed
end

-- Lets go of the charge as the game would have it by now, so it can always end.
local function handBack()
    local c = charge
    charge = nil
    if c and c.touched and c.ability:IsValid() then c.ability.MinTimeElasped = true end
end

local function onWaitGuarded(context)
    if fix.failed then return end
    local ok, err = pcall(onWait, context)
    if not ok then
        fix.failed = true
        pcall(handBack)
        log("%s disabled after hook error: %s", fix.name, tostring(err))
    end
end

-- Whether the next frame may end the charge; that frame still accelerates.
local function mayEnd(c, dt)
    local began = c.starts[c.oldest]
    if not util.aboveReferenceFps(dt) then return c.elapsed >= began + c.first + MIN_TIME - 1e-3 end
    if c.held == c.elapsed then return false end
    return c.elapsed + dt >= math.max(began + MIN_CHARGE, c.held + REFERENCE_DT) - 0.5 * dt
end

function fix.update(ctx)
    -- Registered as both pre and post: with this UE4SS build a Blueprint hook's pre runs after the body.
    lookup.registerBlueprintHook(hook, WAIT_FUNCTION, onWaitGuarded, onWaitGuarded, "charge release")
    local pawn, dt = ctx.pawn, ctx.dt
    pawnAddress = pawn:GetAddress()
    local c = charge
    if not c then return end
    if not c.ability:IsValid() or c.ability.OwnerCharacter:GetAddress() ~= pawnAddress or not spyro.isCharging(pawn) then
        charge = nil -- ended: the next charge resets the flag itself
        return
    end
    c.first = c.first or dt
    c.elapsed = c.elapsed + dt
    if pawn.bIsChargePressed or pawn.IsAutoCharging then c.held = c.elapsed end
    if not c.touched and not util.aboveReferenceFps(dt) then return end
    local wanted = mayEnd(c, dt)
    if c.ability.MinTimeElasped ~= wanted then
        c.ability.MinTimeElasped = wanted
        c.touched = true
    end
end

function fix.reset()
    if charge then handBack() end
end

function fix.disable()
    handBack()
end

if fix.enabled then lookup.watch("/Script/Engine.BlueprintGeneratedClass", CLASS, hook) end

return fix
