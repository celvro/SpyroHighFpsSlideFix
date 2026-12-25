-- A chest whose gems were collected reloads broken, so a replay spawns a fresh one under a new name: docs/probe.md.
local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local paths = require("lib.paths")

local chestreset = {}

local CHEST_CLASS = "BP_TreasureChest_BASE_C"
local DEATH = "State_Death"
-- ESpawnActorCollisionHandlingMethod::AlwaysSpawn
local ALWAYS_SPAWN = 1
-- Keep in step with tools/quicksave.lua's RELOAD_SUFFIXES.
local RELOADED = { design = true, enemy = true, loot = true, cinematics = true }

local spawned = {} -- { actor, level, name (of the chest it stands in for) } for each chest spawned since the last reset

local function valid(object)
    if object == nil then return false end
    local ok, v = pcall(function() return object:IsValid() end)
    return ok and v == true
end

local function stateName(chest)
    local sm = chest.FalconLevelActorStateMachine
    if not valid(sm) then return nil end
    local state = sm.CurrentState
    if not valid(state) then return nil end
    return state:GetFName():ToString()
end

local function chestsIn(level)
    local list = {}
    for _, chest in ipairs(FindAllOf(CHEST_CLASS) or {}) do
        if valid(chest) then
            local suffix = chest:GetFullName():match("Maps/" .. level .. "_([%w]+)%.")
            if suffix and RELOADED[suffix:lower()] then
                list[#list + 1] = { actor = chest, name = chest:GetFName():ToString() }
            end
        end
    end
    return list
end

local function filePath(takeId)
    return string.format("%s\\replay_%s_chests.txt", paths.modDir, takeId)
end

function chestreset.noteBroken(takeId, level)
    local file = io.open(filePath(takeId), "w")
    if not file then
        log("replay: chests: could not write %s", filePath(takeId))
        return
    end
    local broken = 0
    file:write("# chests already broken when the take started\n")
    for _, c in ipairs(chestsIn(level)) do
        if stateName(c.actor) == DEATH then
            file:write(c.name, "\n")
            broken = broken + 1
        end
    end
    for _, s in ipairs(spawned) do
        if s.level == level and (not valid(s.actor) or stateName(s.actor) == DEATH) then
            file:write(s.name, "\n")
            broken = broken + 1
        end
    end
    file:close()
    log("replay: chests: %d already broken at the start of %s", broken, takeId)
end

-- A set; empty for takes without the file, which count every chest as whole.
function chestreset.read(takeId)
    local set = {}
    local file = io.open(filePath(takeId), "r")
    if not file then return set, false end
    for line in file:lines() do
        if line ~= "" and line:sub(1, 1) ~= "#" then set[line] = true end
    end
    file:close()
    return set, true
end

function chestreset.clearSpawned()
    local removed = 0
    for _, entry in ipairs(spawned) do
        if valid(entry.actor) then
            pcall(function() entry.actor:K2_DestroyActor() end)
            removed = removed + 1
        end
    end
    spawned = {}
    return removed
end

-- FRotator (degrees) to FQuat
local function quat(rot)
    local half = math.pi / 360
    local sp, cp = math.sin(rot.Pitch * half), math.cos(rot.Pitch * half)
    local sy, cy = math.sin(rot.Yaw * half), math.cos(rot.Yaw * half)
    local sr, cr = math.sin(rot.Roll * half), math.cos(rot.Roll * half)
    return {
        X = cr * sp * sy - sr * cp * cy,
        Y = -cr * sp * cy - sr * cp * sy,
        Z = cr * cp * sy - sr * sp * cy,
        W = cr * cp * cy + sr * sp * sy,
    }
end

local function respawnOne(pawn, chest)
    local cls = chest:GetClass()
    local loc, rot, scale = chest:K2_GetActorLocation(), chest:K2_GetActorRotation(), chest:GetActorScale3D()
    local transform = {
        Rotation = quat(rot),
        Translation = { X = loc.X, Y = loc.Y, Z = loc.Z },
        Scale3D = { X = scale.X, Y = scale.Y, Z = scale.Z },
    }
    chest:K2_DestroyActor()
    local statics = UEHelpers.GetGameplayStatics()
    local fresh = statics:BeginDeferredActorSpawnFromClass(pawn, cls, transform, ALWAYS_SPAWN, nil)
    if not valid(fresh) then error("BeginDeferredActorSpawnFromClass returned nothing") end
    statics:FinishSpawningActor(fresh, transform)
    return fresh
end

function chestreset.respawnAndLog(level, brokenAtStart, hadFile, pawn)
    local done, failed, kept = 0, 0, 0
    for _, c in ipairs(chestsIn(level)) do
        if stateName(c.actor) == DEATH then
            if brokenAtStart[c.name] then
                kept = kept + 1
            else
                local ok, fresh = pcall(respawnOne, pawn, c.actor)
                if ok then
                    spawned[#spawned + 1] = { actor = fresh, level = level, name = c.name }
                    done = done + 1
                else
                    failed = failed + 1
                    if failed == 1 then log("replay: chests: respawning %s failed: %s", c.name, tostring(fresh)) end
                end
            end
        end
    end
    log("replay: chests: %d broken one(s) spawned fresh, %d left broken as the take started%s%s", done, kept,
        failed > 0 and string.format(", %d failed", failed) or "",
        hadFile and "" or " (take has no chest list: every chest counted as whole at its start)")
end

-- Spawned chests sit in the persistent level, which neither a reload nor a travel clears.
function chestreset.update(level)
    if #spawned == 0 or not level then return end
    local old = spawned[1].level
    if old ~= level then
        local n = chestreset.clearSpawned()
        log("replay: chests: Spyro is in %s now; removed the %d chest(s) spawned in %s", tostring(level), n, old)
    end
end

return chestreset
