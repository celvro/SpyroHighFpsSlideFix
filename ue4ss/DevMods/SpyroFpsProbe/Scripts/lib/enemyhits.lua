-- Every enemy's blocking hits through the one function BP_Base_Enemy binds; step-up and slide sweeps report here too.
local log = require("lib.log")

local HIT_FUNCTION = "/CharacterCommon/BaseClasses/BP_Base_Enemy.BP_Base_Enemy_C:"
    .. "BndEvt__CapsuleComponent_K2Node_ComponentBoundEvent_3_ComponentHitSignature__DelegateSignature"
local HOOK_RETRY_FRAMES = 60

local enemyhits = {}

local handlers = {}  -- class name -> function(actor, hit)
local registered, hookFailed, retryIn = false, false, 0
local errorLogged = false

local function num(v)
    return type(v) == "number" and v or 0 / 0
end

local function vec(v)
    return { num(v.X), num(v.Y), num(v.Z) }
end

local function className(object)
    local ok, s = pcall(function() return object:GetClass():GetFName():ToString() end)
    return ok and s or "?"
end

local function actorName(object)
    local ok, s = pcall(function() return object:GetFName():ToString() end)
    return ok and s or "?"
end

-- Params: HitComponent, OtherActor, OtherComp, NormalImpulse, Hit.
local function onHit(context, hitComp, otherActor, otherComp, normalImpulse, hit)
    local actor = context:get()
    if not (actor and actor:IsValid()) then return end
    local handler = handlers[className(actor)]
    if not handler then return end
    local h = hit:get()
    local other, comp = otherActor:get(), otherComp:get()
    handler(actor, {
        other = (other and other:IsValid()) and actorName(other) or "none",
        comp = (comp and comp:IsValid()) and actorName(comp) or "none",
        normal = vec(h.Normal), impactNormal = vec(h.ImpactNormal), impactPoint = vec(h.ImpactPoint),
        location = vec(h.Location), traceStart = vec(h.TraceStart), traceEnd = vec(h.TraceEnd),
        time = num(h.Time), startPenetrating = h.bStartPenetrating, penetration = num(h.PenetrationDepth),
    })
end

-- The hook is registered as pre and post, so each tracker drops a repeat of the hit it just stored.
function enemyhits.sameHit(a, b)
    return a ~= nil and b ~= nil and a.time == b.time
        and a.impactPoint[1] == b.impactPoint[1] and a.impactPoint[2] == b.impactPoint[2]
        and a.impactPoint[3] == b.impactPoint[3]
end

function enemyhits.subscribe(class, handler)
    handlers[class] = handler
end

-- Call once one of the subscriber's actors exists: a lookup miss walks the object array.
function enemyhits.register()
    if registered or hookFailed then return end
    if retryIn > 0 then
        retryIn = retryIn - 1
        return
    end
    retryIn = HOOK_RETRY_FRAMES
    local fn = StaticFindObject(HIT_FUNCTION)
    if not (fn and fn:IsValid()) then return end -- no enemies loaded yet
    local function guarded(...)
        local ok, err = pcall(onHit, ...)
        if not ok and not errorLogged then
            errorLogged = true
            log("enemy hit hook error: %s", tostring(err))
        end
    end
    local ok, err = pcall(RegisterHook, HIT_FUNCTION, guarded, guarded)
    if ok then
        registered = true
        log("enemy capsule hit hook registered")
    else
        hookFailed = true
        log("enemy capsule hit hook unavailable: %s", tostring(err))
    end
end

return enemyhits
