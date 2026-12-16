-- H, or an empty scan.txt in the mod folder: writes a tour stop to routes.txt in front of one character of each class in range,
-- with the scripts that suit it (scriptsFor). Scanning twice adds only what is missing.
local ground = require("lib.ground")
local levels = require("lib.levels")
local log = require("lib.log")
local routes = require("tools.routes")

local scan = {}

local CLASS = "PhasmidCharacter"
local TRIGGER = require("lib.paths").modDir .. "\\scan.txt" -- same as pressing H, for driving it from outside
-- Units in front of the character, tried in turn until one has ground.
local APPROACH = { 400, 300, 200, 120 }
local UP = 150         -- the trace starts this far above the spot
local DOWN = 130 -- and ends this far below the character's centre: deeper is the floor below its ledge
local CLEARANCE = 5    -- above the floor, so the teleport is not inside it
local MIN_GAP = 110 -- last resort: next to the character, with the capsules apart
local RANGE = 30000 -- characters further from the player are in other levels (levels sit on a 300000 grid)
-- By the letters in the class name (BP_CES1015_Ram_C, BP_CNS3706_Hunter_C).
local ENEMY_SCRIPTS = { "walk", "flame", "charge" }
local NPC_SCRIPTS = { "walk", "enterPlay" }

scan.RANGE = RANGE -- the default a sweep starts from (tools/scansweep.lua)

local requested = false
local nextPoll = 0

local function className(actor)
    local ok, name = pcall(function() return actor:GetClass():GetFName():ToString() end)
    return ok and name or nil
end

local function covered(level)
    local seen = {}
    for _, stop in ipairs(routes.all()) do
        if stop.level == level then
            seen[stop.script .. " " .. (stop.note:match("^([^%s]+)") or stop.note)] = true
        end
    end
    return seen
end

-- NPCs (CNS) and fauna (CFS) are talked to, enemies and bosses (CES, CBS) attacked; others go by the enemy state component.
local function scriptsFor(actor, class)
    if class:find("CNS") or class:find("CFS") then return NPC_SCRIPTS end
    if class:find("CES") or class:find("CBS") then return ENEMY_SCRIPTS end
    local isEnemy = pcall(function() return actor.FalconEnemy:BP_GetCurrentStateName():ToString() end)
    return isEnemy and ENEMY_SCRIPTS or NPC_SCRIPTS
end

local function groundZ(pawn, x, y, z)
    return ground.zAt(pawn, x, y, z, UP, DOWN)
end

local function groundedSpot(pawn, loc, forward, halfHeight, actorHalfHeight)
    local stand = halfHeight + CLEARANCE
    for _, distance in ipairs(APPROACH) do
        local x, y = loc.X + forward.X * distance, loc.Y + forward.Y * distance
        local z = groundZ(pawn, x, y, loc.Z)
        if z then return { x = x, y = y, z = z + stand, distance = distance } end
    end
    return { x = loc.X + forward.X * MIN_GAP, y = loc.Y + forward.Y * MIN_GAP,
             z = loc.Z - actorHalfHeight + stand, distance = MIN_GAP, beside = true }
end

local function halfHeightOf(actor)
    local ok, half = pcall(function() return actor.CapsuleComponent:GetScaledCapsuleHalfHeight() end)
    return (ok and type(half) == "number") and half or 50
end

local function consider(actor, pawn, level, origin, here, seen, playerHalf, range)
    local class = className(actor)
    local loc = actor:K2_GetActorLocation()
    local dist = math.sqrt((loc.X - here.X) ^ 2 + (loc.Y - here.Y) ^ 2)
    if not class or dist > range then return 0 end
    local wanted = {}
    for _, script in ipairs(scriptsFor(actor, class)) do
        if not seen[script .. " " .. class] then wanted[#wanted + 1] = script end
    end
    if #wanted == 0 then return 0 end
    local spot = groundedSpot(pawn, loc, actor:GetActorForwardVector(), playerHalf, halfHeightOf(actor))
    local rot = actor:K2_GetActorRotation()
    local written = 0
    for _, script in ipairs(wanted) do
        seen[script .. " " .. class] = true
        local stop = {
            level = level, x = spot.x, y = spot.y, z = spot.z,
            yaw = rot.Yaw + 180, ctrlPitch = 0, ctrlYaw = rot.Yaw + 180,
            originX = origin.X, originY = origin.Y,
            script = script, note = class,
        }
        if routes.add(stop) then written = written + 1 end
    end
    if written > 0 then
        log("scan: %s %d stops (%s) %.0f units in front of it%s at (%.0f, %.0f, %.0f), %.0f units from the player",
            class, written, table.concat(wanted, ", "), spot.distance,
            spot.beside and " (no ground further out, so right next to it)" or "",
            spot.x, spot.y, spot.z, dist)
    end
    return written
end

local function record(pawn, pc, range)
    range = range or RANGE
    local level, origin = levels.current(pawn)
    if not (level and origin) then
        log("scan: the level name or placement is unavailable here")
        return nil
    end
    local seen = covered(level)
    local playerAddress = pawn:GetAddress()
    local found, written, skipped = 0, 0, 0
    local here = pawn:K2_GetActorLocation()
    local playerHalf = halfHeightOf(pawn)

    for _, actor in ipairs(FindAllOf(CLASS) or {}) do
        local ok = pcall(function() return actor:IsValid() end) and actor:IsValid()
        local name = ok and actor:GetFName():ToString() or nil
        if ok and name and not name:match("^Default__") and actor:GetAddress() ~= playerAddress then
            found = found + 1
            local okConsider, result = pcall(consider, actor, pawn, level, origin, here, seen, playerHalf, range)
            if okConsider and (result or 0) > 0 then
                written = written + result
            else
                skipped = skipped + 1
            end
        end
    end
    log("scan: %s: %d characters, %d new stops, %d characters skipped (already covered, out of range or no ground)",
        level, found, written, skipped)
    return found, written, skipped
end

function scan.request()
    requested = true
end

-- Scans at once. Returns the characters found, stops written and characters skipped, or nil when it could not run.
function scan.recordNow(pawn, pc, range)
    local ok, found, written, skipped = pcall(record, pawn, pc, range)
    if not ok then
        log("scan error: %s", tostring(found))
        return nil
    end
    return found, written, skipped
end

-- Called once per frame from main.lua's sample().
function scan.update(pawn, pc)
    if os.clock() >= nextPoll then
        nextPoll = os.clock() + 1
        local f = io.open(TRIGGER, "r")
        if f then
            f:close()
            os.remove(TRIGGER)
            requested = true
        end
    end
    if not requested then return end
    requested = false
    local ok, err = pcall(record, pawn, pc)
    if not ok then log("scan error: %s", tostring(err)) end
end

return scan
