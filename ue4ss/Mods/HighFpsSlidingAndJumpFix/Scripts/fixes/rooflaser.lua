-- Frozen Altars' roof lasers and their targets count hits per tick: both tick 30 times a second
-- (docs/findings/frozen-altars-lasers.md).

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local lookup = require("lib.lookup")
local util = require("lib.util")

local fix = { name = "Frozen Altars laser fix", enabled = config.FIX_ROOF_LASER, failed = false }

local LASER_CLASS = "BP_LS321_RoofLaser_C"
local PHASMID_CHARACTER = "/Script/Phasmid.PhasmidCharacter"
local TARGETS = {
    BP_CES3352_HotCoalRhynoc_C = true,
    BP_CES3353_TinyMammoth_C = true,
    BP_CES3354_ClubberRhynoc_C = true,
    BP_CES3054_Snowman_C = true,
    BP_LS321_IceWall_C = true,
}
local TARGETS_PER_FRAME = 4 -- targets looked at per frame (round robin); lasers are looked at every frame
local SEARCH_FRAMES = 60    -- frames between searches for the lasers once their class has loaded

local INTERVAL = util.REFERENCE_DT
local laserSearch = { retryIn = 0, lookups = 0 } -- lookups granted when the laser class is created
local lasers = {}    -- list of laser actors
local targets = {}   -- list of target actors (a target only matters while a laser exists)
local pending = {}   -- characters reported by NotifyOnNewObject, resolved on the tick
local nextTarget = 1
local logged = false

-- Raises a short interval to 1/30 s above 30 FPS; takes back its own 1/30 at or below it.
local function apply(actor, fast)
    local interval = actor:GetActorTickInterval()
    if fast then
        if interval < INTERVAL - 1e-6 then actor:SetActorTickInterval(INTERVAL) end
    elseif math.abs(interval - INTERVAL) < 1e-6 then
        actor:SetActorTickInterval(0)
    end
end

local function searchLasers()
    if laserSearch.lookups <= 0 then return end
    if laserSearch.retryIn > 0 then
        laserSearch.retryIn = laserSearch.retryIn - 1
        return
    end
    laserSearch.retryIn = SEARCH_FRAMES
    laserSearch.lookups = laserSearch.lookups - 1
    local found = FindAllOf(LASER_CLASS)
    if found and #found > 0 then
        lasers = found
        laserSearch.lookups = 0
        log("%s: %d roof lasers found", fix.name, #found)
    end
end

local function resolve()
    for i = #pending, 1, -1 do
        local actor = pending[i]
        pending[i] = nil
        if actor:IsValid() and TARGETS[actor:GetClass():GetFName():ToString()] then
            targets[#targets + 1] = actor
        end
    end
end

-- Drops freed actors (IsValid is the only safe question to ask a dead wrapper).
local function prune(list)
    for i = #list, 1, -1 do
        if not list[i]:IsValid() then table.remove(list, i) end
    end
end

function fix.update(ctx)
    if #pending > 0 then resolve() end
    searchLasers()
    if #lasers == 0 and #targets == 0 then return end
    prune(lasers)
    if #lasers == 0 then
        -- The targets can spawn before the lasers are found.
        if laserSearch.lookups <= 0 then targets, nextTarget = {}, 1 end
        return
    end
    local pc = ctx and ctx.pc
    if not (pc and pc:IsValid()) then return end
    local fast = util.aboveReferenceFps(engine.worldDeltaSeconds(pc))
    for _, laser in ipairs(lasers) do apply(laser, fast) end
    prune(targets)
    for _ = 1, math.min(TARGETS_PER_FRAME, #targets) do
        if nextTarget > #targets then nextTarget = 1 end
        apply(targets[nextTarget], fast)
        nextTarget = nextTarget + 1
    end
    if fast and not logged then
        logged = true
        log("%s: %d lasers and %d targets tick at 30 FPS", fix.name, #lasers, #targets)
    end
end

-- Gives every tracked actor its every-frame tick back.
function fix.disable()
    for _, list in ipairs({ lasers, targets }) do
        for _, actor in ipairs(list) do
            if actor:IsValid() then pcall(apply, actor, false) end
        end
    end
    lasers, targets, pending = {}, {}, {}
end

if fix.enabled then
    lookup.watch("/Script/Engine.BlueprintGeneratedClass", LASER_CLASS, laserSearch)
    NotifyOnNewObject(PHASMID_CHARACTER, function(object)
        if not fix.failed then pending[#pending + 1] = object end
    end)
end

return fix
