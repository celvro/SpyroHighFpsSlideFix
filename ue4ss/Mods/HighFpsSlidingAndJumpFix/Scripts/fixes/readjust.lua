-- Spyro 3 quest walks (SpyroReadjust) that stop short at high FPS: re-request the walk to its target.
-- docs/findings/s3-reports-2026-11.md (Sunrise Spring's head-bash rock and egg, measured 2026-11-20).
--
-- When a quest moment needs Spyro on a spot, the level's QuestLevelActor calls its SpyroReadjust component's
-- native MovementReadjust(PlayerT, Distance, zAdjust): it stores a target (PlayerT's location + forward *
-- Distance + zAdjust, at component offset 0x104, unreflected) and starts a path move on the player
-- controller's SP3_PathFollowingComponent. It then waits for Spyro to be within AcceptDistance (1 unit) and
-- AcceptAngle (2 deg) of it, and after ~4.5 s gives up and slides him the rest of the way.
--
-- After the head-bash rock breaks, Spyro is walked from the rock to a spot facing the hatched egg. At 30 FPS
-- the rock breaks while he is still dropping into it, he lands at once, the walk is requested 0.2 s after the
-- break and its path goes round the rock to the spot. At 240-320 FPS he first comes to rest on top of the
-- rock, falls ~57 units from a standstill when it breaks, and the walk is only requested 0.4 s after the break;
-- that path ends at a point beside the egg (a partial path, most likely while the navigation mesh around the
-- broken rock is being rebuilt). He then stands "inside the egg" for ~4.5 s and slides to the spot when
-- SpyroReadjust gives up. VSync made no difference.
--
-- The fix: when a path move that SpyroReadjust started ends more than RETRY_DISTANCE from its target, request
-- the move again (NavigationSystem.SimpleMoveToLocation, what scripted walks use), every RETRY_INTERVAL until
-- Spyro gets there or MAX_RETRIES runs out; SpyroReadjust then finishes as it does at 30 FPS. A move is taken
-- as SpyroReadjust's when its target changed since the previous move. Only above 30 FPS, so 30 FPS stays the
-- game's own.
local config = require("config")
local log = require("lib.log")
local util = require("lib.util")

local fix = { name = "quest walk retry fix", enabled = config.FIX_READJUST_WALK }

local QUEST_LEVEL = "/Script/Falcon.QuestLevelActor"
local READJUST_CLASS = "/Script/Falcon.SpyroReadjust"
local TARGET_OFFSET = 0x104 -- FVector, set by MovementReadjust (disassembled 2026-11-20, 0x140261810)
local RETRY_DISTANCE = 30   -- horizontal units from the target that count as stopped short
local MAX_DISTANCE = 3000   -- farther than this, the target is not this walk's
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
        if x and not (x == 0 and y == 0 and z == 0) and not (known and known.x == x and known.y == y and known.z == z) then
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
    moving, walk = false, nil -- known stays: a reset is no new quest, and the next path move is no readjust unless its target moved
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
