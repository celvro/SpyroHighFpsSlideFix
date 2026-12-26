-- Log lines: Lost Fleet (LS320) skateboard races; docs/findings/s3-reports-2026-11.md. The hooked overlap handler is a native UFunction.
--   "skaterace"         a race checkpoint Spyro overlapped: controller, checkpoint, speed, two tags; ignored=1 when either keeps it from counting
--   "skaterace crash"   the skateboard wiped out: speed, dt, position (race or not)
--   "skaterace hooked"  the hook is registered
local log = require("lib.log")

local skaterace = {}

local FUNCTION = "/Script/Falcon.SkateboardRaceChallenge:CheckpointOverlapBegin"
local TAG_INPUT = "Character.Disable.Input"
local TAG_INVULN = "DamageSystem.CannotTakeDamage"
local MAX_LINES = 5000 -- a race logs 43
local MOVE_CUSTOM, SKATE_MODE = 6, 4 -- the movement mode, and the custom mode within it
local POLL_AFTER = 3 -- s: the crash state is still read this long after skating mode ends

local hooked = false
local failures = 0
local pawn = nil
local time = 0
local lines = 0
local errorLogged = false
local tags = nil
local skatedAt = nil
local crashing = false

local function library()
    local lib = StaticFindObject("/Script/GameplayAbilities.Default__AbilitySystemBlueprintLibrary")
    if lib and lib:IsValid() then return lib end
    return nil
end

local function hasTag(component, name)
    tags = tags or {}
    tags[name] = tags[name] or { TagName = FName(name) }
    return component:HasMatchingGameplayTag(tags[name]) == true
end

local function nameOf(object)
    if not (object and object:IsValid()) then return "none" end
    local ok, value = pcall(function() return object:GetFName():ToString() end)
    return ok and value or "?"
end

local function onOverlap(context, component, other)
    if lines >= MAX_LINES then return end
    local ok, err = pcall(function()
        if not (pawn and pawn:IsValid()) then return end
        local actor = other and other:get()
        if not (actor and actor:IsValid()) or actor:GetAddress() ~= pawn:GetAddress() then return end
        local comp = component and component:get()
        local owner = (comp and comp:IsValid()) and comp:GetOwner() or nil
        local input, invuln = -1, -1
        local lib = library()
        local asc = lib and lib:GetAbilitySystemComponent(pawn)
        if asc and asc:IsValid() then
            input = hasTag(asc, TAG_INPUT) and 1 or 0
            invuln = hasTag(asc, TAG_INVULN) and 1 or 0
        end
        local v = pawn.CharacterMovement.Velocity
        lines = lines + 1
        log("skaterace: t=%.3f race=%s checkpoint=%s speed=%.0f noinput=%d invuln=%d ignored=%d",
            time, nameOf(context:get()), nameOf(owner), math.sqrt(v.X * v.X + v.Y * v.Y),
            input, invuln, (input == 1 or invuln == 1) and 1 or 0)
    end)
    if not ok and not errorLogged then
        errorLogged = true
        log("skaterace error: %s", tostring(err))
    end
end

local function pollCrash(p, r)
    if r.mode == MOVE_CUSTOM and r.customMode == SKATE_MODE then skatedAt = time end
    if not (skatedAt and time - skatedAt < POLL_AFTER) then crashing = false; return end
    local ok, now = pcall(function() return p.CharacterMovement:IsSkateboardCrashing() == true end)
    if not ok then
        if not errorLogged then errorLogged = true; log("skaterace error: %s", tostring(now)) end
        skatedAt = nil
        return
    end
    if now and not crashing and lines < MAX_LINES then
        local v, l = p.CharacterMovement.Velocity, p:K2_GetActorLocation()
        lines = lines + 1
        log("skaterace crash: t=%.3f speed=%.0f dt=%.4f pos=%.0f,%.0f,%.0f", time, math.sqrt(v.X * v.X + v.Y * v.Y),
            r.dt or -1, l.X, l.Y, l.Z)
    end
    crashing = now
end

function skaterace.update(p, r)
    pawn, time = p, r.time or time
    pollCrash(p, r)
    if hooked or failures >= 5 then return end
    local fn = StaticFindObject(FUNCTION)
    if not (fn and fn:IsValid()) then failures = failures + 1; return end
    local ok, err = pcall(RegisterHook, FUNCTION, onOverlap)
    if ok then
        hooked = true
        log("skaterace hooked: %s", FUNCTION)
    else
        failures = failures + 1
        log("skaterace: RegisterHook failed (%s)", tostring(err))
    end
end

return skaterace
