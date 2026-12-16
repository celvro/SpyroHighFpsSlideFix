-- Debug unlocks (config.lua, DEBUG_UNLOCKS): the guidebook travels to every level, and Spyro has the moves he would have to earn.
-- They land in the save: back it up first (tools/Save-GameSnapshot.ps1). Sheila, Byrd, Bentley and Agent 9 have no unlock flag.
local UEHelpers = require("UEHelpers")
local config = require("config")
local log = require("lib.log")

local debugunlock = {}

-- nil when config.lua has no DEBUG_UNLOCKS table: then nothing is written at all.
local SETTINGS = config.DEBUG_UNLOCKS

local GUIDEBOOK_KEY = "debug.show_unvisited_levels"

-- EInventoryType values.
local SPYRO2_MOVES = {
    { item = 30, name = "climbing" },
    { item = 31, name = "head bash" },
    { item = 32, name = "swimming underwater" },
}
-- `switch`: the DEBUG_UNLOCKS key that takes the power away again when false.
local SPYRO3_SPARX = {
    { item = 45, name = "Sparx gem collect range", switch = "sparxRange" },
    { item = 46, name = "Sparx gem finder" },
    { item = 47, name = "Sparx extra hit" },
    { item = 48, name = "Sparx chest breaking", switch = "sparxChests" },
}
local GEM_COLLECT_RANGE = 45
-- SparxLootRadius's default radius; the range power only ever multiplies it.
local SPARX_LOOT_RADIUS = 100
local SUPERFLAME = { item = 33, name = "permanent super flame" }

local CHECK_INTERVAL = 1 -- seconds between looks at the game index and pawn

local appliedTo = nil  -- "<game index>:<pawn address>" the unlocks were last applied for
local nextCheck = 0
local failed = false   -- an error disables the module for the session (logged once)
local cachedStatics = nil

local function statics()
    if cachedStatics and cachedStatics:IsValid() then return cachedStatics end
    local s = StaticFindObject("/Script/Falcon.Default__FalconGameplayStatics")
    if not (s and s:IsValid()) then error("FalconGameplayStatics not found") end
    cachedStatics = s
    return s
end

local function applyGuidebook(pawn)
    local value = SETTINGS.guidebook and 1.0 or 0.0
    statics():SetGlobalFloatData(pawn, GUIDEBOOK_KEY, value)
    return SETTINGS.guidebook and "guidebook lists every level" or nil
end

-- Every settings update widens Sparx's gem sphere again, so only what is missing is granted.
local COUNT_OUT = {}
local function itemCount(gs, item)
    COUNT_OUT["item count"] = nil
    gs["get player inventory item count"](gs, item, false, COUNT_OUT)
    return COUNT_OUT["item count"] or 0
end

local function revoke(pawn, gs, entry, changed)
    if itemCount(gs, entry.item) < 1 then return end
    gs["set player inventory item count"](gs, entry.item, 0, true)
    if entry.item == GEM_COLLECT_RANGE then
        local sphere = pawn.SparxLootRadius
        if sphere and sphere:IsValid() then sphere:SetSphereRadius(SPARX_LOOT_RADIUS, true) end
    end
    changed[#changed + 1] = "took away " .. entry.name
end

local function grant(pawn, gs, list, changed)
    for _, entry in ipairs(list) do
        if entry.switch and SETTINGS[entry.switch] == false then
            revoke(pawn, gs, entry, changed)
        elseif itemCount(gs, entry.item) < 1 then
            gs["set player inventory item count"](gs, entry.item, 1, true)
            changed[#changed + 1] = entry.name
        end
    end
end

local function applyItems(pawn, game)
    local gs = UEHelpers.GetGameplayStatics():GetGameState(pawn)
    if not gs:IsValid() then error("no game state") end
    local granted = {}
    if SETTINGS.moves then
        if game == 1 then grant(pawn, gs, SPYRO2_MOVES, granted) end
        if game == 2 then grant(pawn, gs, SPYRO3_SPARX, granted) end
    end
    if SETTINGS.superflame and game >= 1 then grant(pawn, gs, { SUPERFLAME }, granted) end
    return granted
end

function debugunlock.apply(pawn)
    local game = statics():GetActiveGameIndex(pawn) -- 0 = Spyro 1, 1 = Spyro 2, 2 = Spyro 3
    local done = {}
    local guidebook = applyGuidebook(pawn)
    if guidebook then done[#done + 1] = guidebook end
    for _, name in ipairs(applyItems(pawn, game)) do done[#done + 1] = name end
    log("debugunlock: Spyro %d: %s", game + 1, #done > 0 and table.concat(done, ", ") or "nothing to unlock")
end

function debugunlock.update(pawn)
    if failed or not SETTINGS then return end
    local now = os.clock()
    if now < nextCheck then return end
    nextCheck = now + CHECK_INTERVAL
    local ok, err = pcall(function()
        local key = string.format("%d:%x", statics():GetActiveGameIndex(pawn), pawn:GetAddress())
        if key == appliedTo then return end
        appliedTo = key
        debugunlock.apply(pawn)
    end)
    if not ok then
        failed = true
        log("debugunlock: failed, off for this session: %s", tostring(err))
    end
end

return debugunlock
