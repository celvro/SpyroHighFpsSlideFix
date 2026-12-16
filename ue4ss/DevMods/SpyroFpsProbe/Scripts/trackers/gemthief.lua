-- Artisans gem thief (BP_CES1012_GemThief); docs/findings/gem-thief-anim.md. Other "gemthief" lines: docs/probe.md.
--   "gemthief stalepose"  a stretch of running in the idle pose: cap, duration, montage frames, frozen X, Speed reached
local anim = require("lib.anim")
local state_lib = require("lib.state")
local log = require("lib.log")
local util = require("lib.util")

local num = util.num

local gemthief = { CLASSES = { BP_CES1012_GemThief_C = true, BP_CES1195_GemThiefNew_C = true } }

local LOG_INTERVAL = 1      -- seconds between "gemthief" lines for one thief
local GRACE = 1.0           -- seconds to leave a newly constructed thief alone before reading him
local MOVING_SPEED = 40     -- horizontal speed that counts as running
local IDLE_SPEED = 5        -- blendspace X below which the pose is the idle sample
local BLENDSPACE_X = "AnimGraphNode_BlendSpacePlayer_581DD95C4C6817BE6F6AA08BA69716AC"
local HEAL = false -- the mod's fixes/animspeed.lua is the one under test; true heals from the probe

local VERDICT_WINDOW = 5    -- seconds watched after a heal, to say whether it held
local POISON_HOLD = 5       -- seconds the T test holds the heal back, so the broken pose is visible
local MIN_STALE = 0.05      -- shorter idle-pose stretches are single frames of blend and not worth a line
local NAN = 0 / 0

local entries = {}          -- address -> { actor, name, state, nextLog, warned, finite, verdict }
local pending = {}          -- PhasmidCharacters reported by NotifyOnNewObject, resolved on a later frame
local running = true        -- on by default; Y turns it (and the level-wide sweep) off and on again
local poisonRequest = false -- T asks for the NaN to be injected (see gemthief.poison)
local errorLogged = false

local function get(fn, ...)
    local ok, value = pcall(fn, ...)
    if ok then return value end
    return nil
end

local function finiteNumber(v)
    return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

function gemthief.onNewObject(object)
    pending[#pending + 1] = object
end

local function resolve(time)
    for i = #pending, 1, -1 do
        local actor = pending[i]
        pending[i] = nil
        if actor:IsValid() then
            local class = get(function() return actor:GetClass():GetFName():ToString() end)
            local name = class and gemthief.CLASSES[class]
                and get(function() return actor:GetFName():ToString() end)
            local address = name and actor:GetAddress()
            if address and not entries[address] and not name:match("^Default__") then
                entries[address] = { actor = actor, name = name, nextLog = 0, readyAt = time + GRACE }
            end
        end
    end
end

-- Y, together with trackers/nanspeed.lua.
function gemthief.toggle()
    running = not running
    local n = 0
    for _ in pairs(entries) do n = n + 1 end
    log("gemthief %s (%d thief/thieves known)", running and "on" or "off", n)
end

-- T: puts the NaN into the anim Blueprint by hand.
function gemthief.poison()
    poisonRequest = true
end

function gemthief.pawnChanged()
    entries = {}
end

local function stateName(actor)
    local component = get(function() return actor.FalconEnemy end)
    if not component or not component:IsValid() then return "?" end
    local name = get(function() return component:BP_GetCurrentStateName():ToString() end)
    return name or "?"
end

local function sample(e, r)
    local actor = e.actor
    local cmc = get(function() return actor.CharacterMovement end)
    local velocity = cmc and cmc:IsValid() and get(function() return cmc.Velocity end)
    local speed = velocity and math.sqrt(velocity.X * velocity.X + velocity.Y * velocity.Y) or -1
    local mode = cmc and cmc:IsValid() and get(function() return cmc.MovementMode end) or -1
    local instance = anim.instance(actor)
    local animSpeed = instance and get(function() return instance.Speed end)
    local animDt = instance and get(function() return instance.Time end)
    local blendX = instance and get(function() return instance[BLENDSPACE_X].X end)
    local blendspace = instance and get(function()
        local bs = instance.LocomotionBlendspace
        return bs:IsValid() and bs:GetFName():ToString() or "none"
    end)
    local mesh = anim.mesh(actor)
    local lastRender = mesh and get(function() return mesh.LastRenderTime end)
    local state = stateName(actor)

    local finite = finiteNumber(animSpeed)
    local shown = blendX or animSpeed
    local movingIdle = (not finite) or (speed > MOVING_SPEED and shown ~= nil and shown < IDLE_SPEED)

    if not finite and e.finite then
        local loc = get(function() return actor:K2_GetActorLocation() end)
        local dx = loc and r.x and (loc.X - r.x)
        local dy = loc and r.y and (loc.Y - r.y)
        local dist = dx and math.sqrt(dx * dx + dy * dy)
        local request = get(function()
            local rv = cmc.RequestedVelocity
            return math.sqrt(rv.X * rv.X + rv.Y * rv.Y)
        end)
        local accel = get(function()
            local a = cmc:GetCurrentAcceleration()
            return math.sqrt(a.X * a.X + a.Y * a.Y)
        end)
        log("gemthief poisoned %s state=%s mode=%s vel=%s animSpeed=%s prevSpeed=%s animDt=%s prevDt=%s "
            .. "distToSpyro=%s thiefAt=(%s,%s) spyroAt=(%s,%s) request=%s accel=%s dilation=%s time=%s",
            e.name, state, util.MOVE_MODE_NAMES[mode] or tostring(mode), num(speed), num(animSpeed),
            num(e.prevSpeed), num(animDt), num(e.prevDt), num(dist),
            num(loc and loc.X), num(loc and loc.Y), num(r.x), num(r.y), num(request), num(accel),
            num(get(function() return actor.CustomTimeDilation end)), num(r.time))
    end
    e.finite, e.prevSpeed, e.prevDt = finite, animSpeed, animDt

    if HEAL and not finite and instance and r.time >= (e.healHoldUntil or 0) then
        local wrote = finiteNumber(speed) and pcall(function() instance.Speed = speed end)
        if wrote and r.time >= (e.nextHealLog or 0) then
            e.nextHealLog = r.time + LOG_INTERVAL
            log("gemthief healed %s wrote Speed=%s over %s (watching %ds)",
                e.name, num(speed), num(animSpeed), VERDICT_WINDOW)
            -- startsAt skips this frame, whose values were read before the write.
            e.verdict = { startsAt = r.time, endsAt = r.time + VERDICT_WINDOW, frames = 0, moving = 0,
                          idleWhileMoving = 0, nanFrames = 0, maxVel = 0, maxShown = 0 }
        end
    end

    -- A montage on the DefaultSlot stops the blendspace under it from updating, so its X goes stale.
    local poseStale = finiteNumber(speed) and speed > MOVING_SPEED
        and (not finiteNumber(shown) or shown < IDLE_SPEED)
    if poseStale then
        local s = e.stale
        if not s then
            s = { start = r.time, frames = 0, maxVel = 0, bsX = shown, montageFrames = 0, animSpeedMax = 0 }
            e.stale = s
        end
        s.frames = s.frames + 1
        s.endsAt = r.time
        s.state = state
        if speed > s.maxVel then s.maxVel = speed end
        if finiteNumber(animSpeed) and animSpeed > s.animSpeedMax then s.animSpeedMax = animSpeed end
        if get(function() return instance:IsAnyMontagePlaying() end) then
            s.montageFrames = s.montageFrames + 1
        end
    elseif e.stale then
        local s = e.stale
        e.stale = nil
        if (s.endsAt or r.time) - s.start >= MIN_STALE then
        log("gemthief stalepose %s state=%s cap=%s dur=%.3fs frames=%d montageFrames=%d frozenAt=%s "
            .. "animSpeedReached=%s maxVel=%s nowBsX=%s",
            e.name, tostring(s.state), tostring(state_lib.fpsCap or "?"), (s.endsAt or r.time) - s.start,
            s.frames, s.montageFrames, num(s.bsX), num(s.animSpeedMax), num(s.maxVel), num(shown))
        end
    end

    local v = e.verdict
    if v and r.time > v.startsAt then
        v.frames = v.frames + 1
        if not finite then v.nanFrames = v.nanFrames + 1 end
        if finiteNumber(speed) and speed > v.maxVel then v.maxVel = speed end
        if finiteNumber(shown) and shown > v.maxShown then v.maxShown = shown end
        if finiteNumber(speed) and speed > MOVING_SPEED then
            v.moving = v.moving + 1
            if not (finiteNumber(shown) and shown >= IDLE_SPEED) then
                v.idleWhileMoving = v.idleWhileMoving + 1
            end
        end
        if finite and v.nanFrames > 0 and not v.recoveredAfter then
            v.recoveredAfter = r.time - v.startsAt
        end
        if r.time >= v.endsAt then
            e.verdict = nil
            local repaired = v.nanFrames == 0 or (v.recoveredAfter ~= nil and finite)
            local held = repaired and v.moving > 0
            log("gemthief verdict %s %s frames=%d moving=%d idleWhileMoving=%d nanFrames=%d "
                .. "recoveredAfter=%s maxVel=%s maxBlendX=%s",
                e.name, held and "HELD" or (v.moving == 0 and "INCONCLUSIVE (he never ran)" or "BROKE"),
                v.frames, v.moving, v.idleWhileMoving, v.nanFrames,
                v.recoveredAfter and string.format("%.3fs", v.recoveredAfter) or "never",
                num(v.maxVel), num(v.maxShown))
        end
    end
    local firstBad = movingIdle and not e.warned
    e.warned = movingIdle
    if not (firstBad or state ~= e.state or r.time >= e.nextLog) then return end
    e.state = state
    e.nextLog = r.time + LOG_INTERVAL

    local line = string.format(
        "gemthief %s state=%s mode=%s vel=%s animSpeed=%s bsX=%s animDt=%s blendspace=%s lastRender=%s time=%s %s",
        e.name, state, util.MOVE_MODE_NAMES[mode] or tostring(mode), num(speed), num(animSpeed),
        num(blendX), animDt and string.format("%.4f", animDt) or "?", tostring(blendspace),
        num(lastRender), num(r.time), anim.diagnose(actor, instance, nil))
    if not finite then
        log("gemthief nan %s", line)
    elseif movingIdle then
        log("gemthief moving-idle %s", line)
    else
        log("%s", line)
    end
end

function gemthief.update(r)
    if errorLogged then return end
    local ok, err = pcall(function()
        resolve(r.time)
        if not running then return end
        local poison = poisonRequest
        poisonRequest = false
        for address, e in pairs(entries) do
            if not e.actor:IsValid() then
                entries[address] = nil
            elseif r.time >= e.readyAt then
                if poison then
                    local instance = anim.instance(e.actor)
                    local wrote = instance and pcall(function() instance.Speed = NAN end)
                    e.healHoldUntil = r.time + POISON_HOLD
                    log("gemthief poison-test %s %s, probe heal %s", e.name,
                        wrote and "Speed set to NaN" or "could not write Speed",
                        HEAL and string.format("held %ds", POISON_HOLD) or "off (the mod's fix should repair it)")
                    e.verdict = { startsAt = r.time, endsAt = r.time + VERDICT_WINDOW, frames = 0, moving = 0,
                                  idleWhileMoving = 0, nanFrames = 0, maxVel = 0, maxShown = 0 }
                end
                sample(e, r)
            end
        end
    end)
    if not ok then
        errorLogged = true
        log("gemthief error: %s", tostring(err))
    end
end

return gemthief
