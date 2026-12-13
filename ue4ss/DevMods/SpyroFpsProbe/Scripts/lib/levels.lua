-- Which level Spyro is in, from the streamed sublevels.
--
-- Every level streams into one shared persistent level (GlobalPersistentLevel) as runtime
-- LevelStreamingKismet instances placed by their LevelTransform, so the level itself is whichever
-- LS### package is streamed in (e.g. /LS107_PeacekeeperHome/Maps/LS107_design -> LS107).
local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local util = require("lib.util")

local asString, tryCall = util.asString, util.tryCall

local levels = {}

-- Runtime LevelStreamingKismet instances have an empty PackageName; the package is on the loaded
-- ULevel then (e.g. Level /LS107_PeacekeeperHome/Maps/LS107_design.…).
local function streamingPackage(sl)
    local name = asString(sl.PackageNameToLoad)
    if name and name ~= "" and name ~= "None" then return name end
    name = asString(sl.PackageName)
    if name and name ~= "" and name ~= "None" then return name end
    local ok, full = pcall(function()
        local level = sl.LoadedLevel
        return level:IsValid() and level:GetFullName() or nil
    end)
    return (ok and full) and full:match("([^%s]+)%.[^%.]*$") or nil
end

-- Calls fn(streamingLevel, package) for every streaming level of the pawn's world.
function levels.each(pawn, fn)
    local world = pawn:GetWorld()
    if not world:IsValid() then return end
    world.StreamingLevels:ForEach(function(_, element)
        local sl = element:get()
        if sl:IsValid() then fn(sl, streamingPackage(sl)) end
    end)
end

-- How many of the world's streaming levels are still on their way: wanted loaded but not loaded yet, or
-- wanted visible but not shown yet. Returns pending, total (nil, nil when the world cannot be read).
-- `context` is anything in the world (the pawn, or the player controller before there is a pawn).
-- Levels on their way OUT are not counted: the game keeps some loaded but unwanted for a while.
function levels.pending(context)
    local pending, total = nil, nil
    pcall(function()
        local world = context:GetWorld()
        if not world:IsValid() then return end
        pending, total = 0, 0
        world.StreamingLevels:ForEach(function(_, element)
            local sl = element:get()
            if not sl:IsValid() then return end
            total = total + 1
            local wantLoaded, wantVisible = sl.bShouldBeLoaded == true, sl.bShouldBeVisible == true
            if (wantLoaded and not sl:IsLevelLoaded()) or (wantVisible and not sl:IsLevelVisible()) then
                pending = pending + 1
            end
        end)
    end)
    return pending, total
end

-- The level prefix and sublevel suffix of a streamed package, e.g. /LS104_Townsquare/Maps/LS104_design
-- -> "LS104", "design". Anything that isn't an LS### sublevel (GlobalPersistentLevel, LS104_ART_MASTER)
-- comes back nil.
function levels.parts(package)
    local base = package and package:match("([^/]+)$")
    if not base then return nil end
    local prefix, suffix = base:match("^(.-)_([^_]+)$")
    if not prefix or not prefix:match("^%a%a%d+$") then return nil end
    return prefix, suffix
end

-- The world origin (UWorld::OriginLocation, an integer vector), { X, Y, Z }; all zero unless something
-- rebased the world (SetWorldOriginLocation: fixes/recenter.lua, tools/origin.lua). Actor positions are
-- then (original - origin) while LevelTransform keeps the original placement, so every level-relative
-- position below subtracts it. Nil when it cannot be read (treated as zero).
function levels.worldOrigin(context)
    return tryCall("GameplayStatics:GetWorldOriginLocation", function()
        local o = UEHelpers.GetGameplayStatics():GetWorldOriginLocation(context)
        return { X = o.X, Y = o.Y, Z = o.Z }
    end)
end

-- A streaming level's placement in the world as it is now (LevelTransform minus the world origin).
local function levelTranslation(sl, origin)
    return tryCall("LevelStreaming.LevelTransform", function()
        local t = sl.LevelTransform.Translation
        if origin then return { X = t.X - origin.X, Y = t.Y - origin.Y } end
        return { X = t.X, Y = t.Y }
    end)
end
levels.translation = levelTranslation

-- Which level Spyro is in. Neighbouring levels keep a visible LS###_Transport sublevel (a homeworld has
-- several), so "the first visible LS### level" picks the wrong one; each level instance is placed by its
-- LevelTransform, so the level Spyro is actually in is the one he is nearest. Also returns that
-- LevelTransform translation ({ X, Y }): the same level can be placed at a different offset each load.
function levels.current(pawn)
    local best, bestDist, bestOrigin
    tryCall("World.StreamingLevels", function()
        local loc = pawn:K2_GetActorLocation()
        local origin = levels.worldOrigin(pawn)
        if origin and origin.X == 0 and origin.Y == 0 then origin = nil end
        levels.each(pawn, function(sl, package)
            local prefix = levels.parts(package)
            if not prefix then return end
            if tryCall("LevelStreaming:IsLevelVisible", function() return sl:IsLevelVisible() end) == false then return end
            local t = levelTranslation(sl, origin)
            if not t then return end
            local dist = (loc.X - t.X) ^ 2 + (loc.Y - t.Y) ^ 2
            if not bestDist or dist < bestDist then best, bestDist, bestOrigin = prefix, dist, t end
        end)
    end)
    if best then return best, bestOrigin end
    return asString(tryCall("GetCurrentLevelName", function()
        return UEHelpers.GetGameplayStatics():GetCurrentLevelName(pawn, true)
    end))
end

function levels.dump(pawn)
    local level = levels.current(pawn)
    log("streaming levels (current level %s):", tostring(level))
    local count = 0
    levels.each(pawn, function(sl, package)
        count = count + 1
        local loaded = tryCall("LevelStreaming:IsLevelLoaded", function() return sl:IsLevelLoaded() end)
        local visible = tryCall("LevelStreaming:IsLevelVisible", function() return sl:IsLevelVisible() end)
        local levelName = tryCall("LevelStreaming.LoadedLevel", function()
            local loadedLevel = sl.LoadedLevel
            return loadedLevel:IsValid() and loadedLevel:GetFullName() or "none"
        end)
        log("  %s loaded=%s visible=%s shouldBeLoaded=%s shouldBeVisible=%s level=%s",
            tostring(package), tostring(loaded), tostring(visible),
            tostring(sl.bShouldBeLoaded), tostring(sl.bShouldBeVisible), tostring(levelName))
    end)
    log("streaming levels: %d", count)
end

-- The stream data table's rows (101 levels), for when the table itself can't be read: it is only there
-- once a level is loaded, so a tool that starts at the wrong moment gets nothing from it. The LS100/200/
-- 300/338 plugins are shared content, not levels.
function levels.fixedNames()
    local names = {}
    for _, range in ipairs({ { 101, 135 }, { 201, 229 }, { 301, 337 } }) do
        for n = range[1], range[2] do names[#names + 1] = "LS" .. n end
    end
    return names
end

return levels
