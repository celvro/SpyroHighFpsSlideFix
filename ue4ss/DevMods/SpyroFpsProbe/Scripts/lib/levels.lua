-- Which level Spyro is in: every level streams into one persistent level, placed by its LevelTransform.
local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local util = require("lib.util")

local asString, tryCall = util.asString, util.tryCall

local levels = {}

-- Runtime streaming instances have an empty PackageName; the package is on the loaded ULevel.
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

-- Streaming levels still on their way in: pending, total (nil, nil when the world can't be read).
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

-- "/LS104_Townsquare/Maps/LS104_design" -> "LS104", "design"; nil for anything else.
function levels.parts(package)
    local base = package and package:match("([^/]+)$")
    if not base then return nil end
    local prefix, suffix = base:match("^(.-)_([^_]+)$")
    if not prefix or not prefix:match("^%a%a%d+$") then return nil end
    return prefix, suffix
end

-- UWorld::OriginLocation: actor positions are relative to it, LevelTransform is not.
function levels.worldOrigin(context)
    return tryCall("GameplayStatics:GetWorldOriginLocation", function()
        local o = UEHelpers.GetGameplayStatics():GetWorldOriginLocation(context)
        return { X = o.X, Y = o.Y, Z = o.Z }
    end)
end

local function levelTranslation(sl, origin)
    return tryCall("LevelStreaming.LevelTransform", function()
        local t = sl.LevelTransform.Translation
        if origin then return { X = t.X - origin.X, Y = t.Y - origin.Y, Z = t.Z - origin.Z } end
        return { X = t.X, Y = t.Y, Z = t.Z }
    end)
end
levels.translation = levelTranslation

-- The nearest visible level (neighbours keep a visible LS###_Transport), and its translation, which differs per load.
function levels.current(pawn)
    local best, bestDist, bestOrigin
    tryCall("World.StreamingLevels", function()
        local loc = pawn:K2_GetActorLocation()
        local origin = levels.worldOrigin(pawn)
        if origin and origin.X == 0 and origin.Y == 0 and origin.Z == 0 then origin = nil end
        levels.each(pawn, function(sl, package)
            local prefix = levels.parts(package)
            if not prefix then return end
            if tryCall("LevelStreaming:IsLevelVisible", function() return sl:IsLevelVisible() end) == false then return end
            local t = levelTranslation(sl, origin)
            if not t then return end
            local dist = (loc.X - t.X) ^ 2 + (loc.Y - t.Y) ^ 2 + (loc.Z - t.Z) ^ 2 -- two levels can differ in height alone
            if not bestDist or dist < bestDist then best, bestDist, bestOrigin = prefix, dist, t end
        end)
    end)
    if best then return best, bestOrigin end
    return asString(tryCall("GetCurrentLevelName", function()
        return UEHelpers.GetGameplayStatics():GetCurrentLevelName(pawn, true)
    end))
end

-- "/LS103_DarkHollow/Maps/LS103_design" -> "Dark Hollow"; nil for a package of another level.
function levels.readable(package, level)
    local name = package and package:match("^/" .. level .. "_([^/]+)/")
    return name and (name:gsub("_", " "):gsub("(%l)(%u)", "%1 %2"))
end

local names = {} -- level -> its readable name, once found

function levels.name(pawn, level)
    if not names[level] then
        levels.each(pawn, function(_, package) names[level] = names[level] or levels.readable(package, level) end)
    end
    return names[level] or level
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

-- The stream data table's levels, for when the table itself can't be read. LS100/200/300/338 are shared content.
function levels.fixedNames()
    local names = {}
    for _, range in ipairs({ { 101, 135 }, { 201, 229 }, { 301, 337 } }) do
        for n = range[1], range[2] do names[#names + 1] = "LS" .. n end
    end
    return names
end

return levels
