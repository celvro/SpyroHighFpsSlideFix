-- Requests a quest walk (SpyroReadjust) again when it stops short of its target (docs/findings/s3-reports-2026-11.md).
local config = require("config")
local log = require("lib.log")
local util = require("lib.util")

local fix = { name = "quest walk retry fix", enabled = config.FIX_READJUST_WALK }

local QUEST_LEVEL = "/Script/Falcon.QuestLevelActor"
local READJUST_CLASS = "/Script/Falcon.SpyroReadjust"
local TARGET_OFFSET = 0x104 -- FVector set by MovementReadjust; not reflected
local RETRY_DISTANCE = 30   -- horizontal units from the target that count as stopped short
local MAX_DISTANCE = 500    -- farther than this, the target is not this walk's
local RETRY_INTERVAL = 0.25 -- seconds between re-requests while standing short of the target
local MAX_RETRIES = 8

local quest = nil           -- the newest QuestLevelActor (NotifyOnNewObject), checked with IsValid before use
local navigation = nil      -- NavigationSystem's CDO, for SimpleMoveToLocation
local moving = false        -- the controller's path following has a requested velocity this frame
local known = nil           -- the readjust target when the last move started: { x, y, z }; kept across a
                            -- reset (loading screens and cutscenes clear the pawn), dropped with its QuestLevelActor
local knownQuest = nil      -- that QuestLevelActor's address
local walk = nil            -- the readjust walk being watched: { x, y, z, retries, wait }
local GOAL = { X = 0, Y = 0, Z = 0 }

local function registerTarget()
    for i, axis in ipairs({ "X", "Y", "Z" }) do
        RegisterCustomProperty({
            Name = "ReadjustTarget" .. axis,
            Type = PropertyTypes.FloatProperty,
            BelongsToClass = READJUST_CLASS,
            OffsetInternal = TARGET_OFFSET + (i - 1) * 4,
        })
    end
end

local function readjustTarget()
    if not (quest and quest:IsValid()) then return nil end
    local readjust = quest.SpyroReadjust
    if not (readjust and readjust:IsValid()) then return nil end
    return readjust.ReadjustTargetX, readjust.ReadjustTargetY, readjust.ReadjustTargetZ
end

local function horizontalDistance(pawn, x, y)
    local p = pawn:K2_GetActorLocation()
    local dx, dy = p.X - x, p.Y - y
    return math.sqrt(dx * dx + dy * dy)
end

-- A talk's walk-in is a path move too, to somewhere else.
local function headsFor(pawn, request, x, y)
    local p = pawn:K2_GetActorLocation()
    return request.X * (x - p.X) + request.Y * (y - p.Y) > 0
end

function fix.update(ctx)
    if not (quest and quest:IsValid()) then
        moving, known, walk = false, nil, nil
        return
    end
    local questAddress = quest:GetAddress()
    if questAddress ~= knownQuest then known, knownQuest = nil, questAddress end
    local request = ctx.cmc.RequestedVelocity
    local nowMoving = request.X ~= 0 or request.Y ~= 0

    if nowMoving and not moving then
        -- A path move started. If the readjust target moved, MovementReadjust started it.
        local x, y, z = readjustTarget()
        -- (a zero target is a QuestLevelActor whose readjust never ran)
        if x and not (x == 0 and y == 0 and z == 0) and headsFor(ctx.pawn, request, x, y) and not (known and known.x == x and known.y == y and known.z == z) then
            walk = { x = x, y = y, z = z, retries = 0, wait = 0 }
        end
        if x then known = { x = x, y = y, z = z } end
    end
    moving = nowMoving

    if not walk or moving then return end
    -- Standing after the walk: arrived, or stopped short.
    local distance = horizontalDistance(ctx.pawn, walk.x, walk.y)
    if distance <= RETRY_DISTANCE or distance > MAX_DISTANCE or walk.retries >= MAX_RETRIES
        or not util.aboveReferenceFps(ctx.dt) then
        if walk.retries > 0 then
            log("quest walk retry: %s after %d re-request(s), %.0f units from the target",
                distance <= RETRY_DISTANCE and "arrived" or "gave up", walk.retries, distance)
        end
        walk = nil
        return
    end
    walk.wait = walk.wait - ctx.dt
    if walk.wait > 0 then return end
    walk.retries = walk.retries + 1
    walk.wait = RETRY_INTERVAL
    GOAL.X, GOAL.Y, GOAL.Z = walk.x, walk.y, walk.z
    navigation:SimpleMoveToLocation(ctx.pc, GOAL)
    if walk.retries == 1 then
        log("quest walk retry: the walk stopped %.0f units short of its target; walking on", distance)
    end
end

function fix.reset()
    moving, walk = false, nil -- `known` stays: otherwise the next path move would pass for a readjust
end

if fix.enabled then
    navigation = StaticFindObject("/Script/Engine.Default__NavigationSystem")
    local ok, err = pcall(registerTarget)
    if not ok or not (navigation and navigation:IsValid()) then
        fix.enabled = false
        log("%s off: %s", fix.name, ok and "NavigationSystem not found" or tostring(err))
    else
        NotifyOnNewObject(QUEST_LEVEL, function(object)
            -- The Blueprint class's default object is reported too; only placed level actors count.
            if fix.failed or object:GetFName():ToString():find("^Default__") then return end
            quest = object
        end)
    end
end

return fix
