-- Keeps Sparx full and the life count up, so a death never ends a run; Spyro still takes hits and knockback.
local UEHelpers = require("UEHelpers")
local log = require("lib.log")

local invuln = {}

local HEAL = "/CharacterCommon/Abilities/GameplayEffects/GE_BasicHeal.GE_BasicHeal_C"
local REFILL_INTERVAL = 2 -- seconds
-- EInventoryType::EIT_Life
local LIFE_ITEM = 18
local LIVES = 99

local nextRefill = 0
local attrs = nil -- { pawnAddress, set }
local failed = false
local livesFailed = false
local livesLogged = false

local function loadClass(path)
    local cls = StaticFindObject(path)
    if cls and cls:IsValid() then return cls end
    pcall(LoadAsset, path)
    cls = StaticFindObject(path)
    if cls and cls:IsValid() then return cls end
    error("can't load " .. path)
end

local function healthSet(pawn)
    local address = pawn:GetAddress()
    if attrs and attrs.pawnAddress == address and attrs.set:IsValid() then return attrs.set end
    for _, set in ipairs(FindAllOf("PhasmidHealthSystemAttributeSet") or {}) do
        local ok, outer = pcall(function() return set:GetOuter():GetAddress() end)
        if ok and outer == address then
            attrs = { pawnAddress = address, set = set }
            return set
        end
    end
    error("no PhasmidHealthSystemAttributeSet on Spyro")
end

-- Plain floats in this game, not FGameplayAttributeData; accept either.
local function attribute(v)
    if type(v) == "number" then return v end
    return v.CurrentValue
end

local function refill(pawn)
    local set = healthSet(pawn)
    local current, max = attribute(set.HealthCurrent), attribute(set.HealthMax)
    local missing = math.floor(max - current + 0.5)
    if missing <= 0 then return end
    local asc, heal = pawn.AbilitySystem, loadClass(HEAL)
    for _ = 1, missing do asc:BP_ApplyGameplayEffectToSelf(heal, 1.0, asc:MakeEffectContext()) end
    log("invulnerable: Sparx topped up %.0f -> %.0f (now %.0f)", current, max, attribute(set.HealthCurrent))
end

function invuln.health(pawn)
    local ok, current, max = pcall(function()
        local set = healthSet(pawn)
        return attribute(set.HealthCurrent), attribute(set.HealthMax)
    end)
    if not ok then return nil end
    return current, max
end

-- The setter's last argument re-runs UpdateSettingsSpyro3, which grows Sparx's pickup sphere every time.
local LIVES_OUT = {}
local function topUpLives(pawn)
    local gs = UEHelpers.GetGameplayStatics():GetGameState(pawn)
    LIVES_OUT["item count"] = nil
    gs["get player inventory item count"](gs, LIFE_ITEM, false, LIVES_OUT)
    if LIVES_OUT["item count"] == LIVES then return end
    gs["set player inventory item count"](gs, LIFE_ITEM, LIVES, false)
end

function invuln.update(pawn)
    if failed or os.clock() < nextRefill then return end
    nextRefill = os.clock() + REFILL_INTERVAL
    local ok, err = pcall(refill, pawn)
    if not ok then
        failed = true
        log("invulnerable: can't top up Sparx: %s", tostring(err))
    end
    if livesFailed then return end
    local okLives, livesErr = pcall(topUpLives, pawn)
    if not okLives then
        livesFailed = true
        log("invulnerable: can't set the life count: %s", tostring(livesErr))
    elseif not livesLogged then
        livesLogged = true
        log("invulnerable: life count held at %d", LIVES)
    end
end

function invuln.clear()
    nextRefill, failed, livesFailed = 0, false, false
end

return invuln
