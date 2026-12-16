-- A lava lizard blocked at a step gets its time in 30 FPS portions, long enough to step up (docs/findings/skelos-badlands.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local profiler = require("profiler")
local util = require("lib.util")

local fix = { name = "lava lizard step fix", enabled = config.FIX_LIZARD_STEPS, failed = false }

local hook = {
    class = "BP_LavaLizard_C",
    path = "/CES2031_LavaLizard/Blueprints/BP_LavaLizard.BP_LavaLizard_C:ReceiveTick",
    hooked = nil, failures = 0, retryIn = 0, lookups = 1,
}

local MOVE_CUSTOM = 6          -- Phasmid spline and waypoint traversal, the only mode that stalls this way
local STILL = 1e-3             -- horizontal displacement that counts as not having moved
local WALK_STATE = "WalkToGuy"  -- the only state of this lizard that traverses waypoints
local BLOCKED_FRAMES = 3       -- blocked frames in a row before the portions start
local SILENT_DILATION = 1e-3   -- time scale for the ticks in between (0 could divide by zero)
local MOVED_SHARE = 0.25       -- share of a 30 FPS move a portion must cover to count as moving
local GOOD_PORTIONS = 2        -- moving portions in a row that give normal time back
local JUDGE_FRAMES = 2         -- frames a portion is given to show up as displacement
local MAX_STEPPING = 10        -- seconds of portions for one lizard before giving its time back anyway

local tracked = {}  -- lizard address -> { actor, x, y, blocked, stepping, owed, written, judge, good, ... }
local handled = {}  -- lizard address -> engine.frame of the tick already handled
local lastCallback = -1

local function logStint(e)
    log("%s: %s stepped for %.3fs, %d portions (%d moved) over %d frames, %s",
        fix.name, e.name or "?", e.steppingTime, e.portions, e.movedPortions, e.frames,
        e.good >= GOOD_PORTIONS and "cleared" or "given up")
end

-- keepEntry: keep the position, to go on measuring displacement.
local function release(address, e, keepEntry)
    if e and e.stepping then
        e.stepping = false
        local actor = e.actor
        -- Only put back what this fix wrote: if something else has taken the dilation over, leave it.
        if actor and actor:IsValid() and actor.CustomTimeDilation == e.written then
            actor.CustomTimeDilation = 1
        end
        logStint(e)
    end
    if not keepEntry then
        tracked[address] = nil
        return
    end
    if e then
        e.blocked, e.owed, e.judge, e.good, e.written = 0, 0, 0, 0, nil
    end
end

local function restoreAll()
    for address, e in pairs(tracked) do release(address, e, false) end
end

local function startStepping(e)
    e.stepping = true
    e.owed = util.REFERENCE_DT -- it has already lost BLOCKED_FRAMES frames: the first portion is due now
    e.judge, e.good, e.portions, e.movedPortions, e.steppingTime = 0, 0, 0, 0, 0
    e.frames = e.blocked
end

local stateCheckFailed = false

-- Asked only on blocked frames. Velocity cannot tell: it is 0 in some stalls.
local function walkingState(lizard)
    if stateCheckFailed then return true end
    local ok, name = pcall(function() return lizard.FalconEnemy:BP_GetCurrentStateName():ToString() end)
    if not ok then
        stateCheckFailed = true
        log("%s: BP_GetCurrentStateName unavailable (%s); going by the movement mode alone",
            fix.name, tostring(name))
        return true
    end
    return name == WALK_STATE
end

local function correct(lizard)
    local address = lizard:GetAddress()
    if handled[address] == engine.frame then return end
    handled[address] = engine.frame
    lastCallback = engine.frame
    local e = tracked[address]

    local cmc = lizard.CharacterMovement
    if not cmc:IsValid() then return release(address, e, false) end
    if cmc.MovementMode ~= MOVE_CUSTOM then return release(address, e, false) end
    -- The undilated frame time, which the portions are counted in.
    local dt = engine.worldDeltaSeconds(lizard)
    if not util.aboveReferenceFps(dt) then return release(address, e, true) end
    local dilation = lizard.CustomTimeDilation

    local loc = lizard:K2_GetActorLocation()
    if not e then
        -- Something else is already dilating this lizard (the game, or another mod): stay out of it.
        if dilation ~= 1 then return end
        tracked[address] = { actor = lizard, name = lizard:GetFName():ToString(), x = loc.X, y = loc.Y,
                             blocked = 0, stepping = false, owed = 0, judge = 0, good = 0 }
        return
    end
    e.actor = lizard
    local dx, dy = loc.X - e.x, loc.Y - e.y
    local moved = math.sqrt(dx * dx + dy * dy)
    e.x, e.y = loc.X, loc.Y

    if not e.stepping then
        if dilation ~= 1 then return end
        if moved > STILL then
            e.blocked, e.waiting = 0, false
            return
        end
        e.blocked = e.blocked + 1
        if e.blocked < BLOCKED_FRAMES or e.waiting then return end
        -- Asked once, until it moves again.
        if not walkingState(lizard) then
            e.waiting = true
            return
        end
        startStepping(e)
    elseif dilation ~= e.written then
        -- Something else took the dilation over while a stint was running.
        e.stepping = false
        logStint(e)
        return release(address, e, true)
    else
        e.steppingTime = e.steppingTime + dt
        e.frames = e.frames + 1
        -- The tick after a portion was written spends it.
        if e.judge > 0 then
            if moved >= MOVED_SHARE * util.REFERENCE_DT * cmc.MaxWalkSpeed then
                e.judge, e.good, e.movedPortions = 0, e.good + 1, e.movedPortions + 1
                if e.good >= GOOD_PORTIONS then return release(address, e, true) end
            else
                e.judge = e.judge - 1
                if e.judge == 0 then e.good = 0 end
            end
        end
        if e.steppingTime > MAX_STEPPING then return release(address, e, true) end
    end

    e.owed = e.owed + dt
    if e.owed >= util.REFERENCE_DT - 1e-4 then
        e.owed = math.max(e.owed - util.REFERENCE_DT, 0)
        e.written = util.REFERENCE_DT / dt
        e.portions, e.judge = e.portions + 1, JUDGE_FRAMES
    else
        e.written = SILENT_DILATION
    end
    lizard.CustomTimeDilation = e.written
    -- Read back: the property stores a float.
    e.written = lizard.CustomTimeDilation
end

local onTick = profiler.wrapHook("lizard", function(context)
    if fix.failed then return end
    local ok, err = pcall(correct, context:get())
    if not ok then
        fix.failed = true
        pcall(restoreAll)
        log("%s disabled after hook error: %s", fix.name, tostring(err))
    end
end)

function fix.update()
    local result = lookup.hookLevelFunction(hook, onTick, fix.name)
    if result == "hooked" then tracked, handled = {}, {} end
    if result == "failed" then fix.failed = true end
    -- Callbacks stopped (a pause, a level change): don't leave a lizard almost frozen.
    if lastCallback < engine.frame - 1 and next(tracked) then
        restoreAll()
        lastCallback = engine.frame
    end
end

function fix.disable()
    pcall(restoreAll)
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", hook.class, hook)
end

return fix
