-- Level state a take's start depends on that the replay's sublevel reload does not put back
-- (tools/replay.lua, config REPLAY_WORLD_STATE). Saved when a take starts recording, restored at the start
-- of each replay and PgUp reset, so the replay starts from the level the recording started from.
--
-- What it holds (2026-12-13):
--   spirit  Spyro 2's spirit-particle count. Every Spyro 2 power-up gate (AbilityGate_Base: superflame,
--           superfly, supercharge, superjump, invincible, ice breath, superfly-flame) is placed with
--           ActiveOnStart false and WatchEnum EIT_S2SpiritParticle, and lights once the count reaches its
--           WatchEnum_Value (Zephyr's superflame: 2). Its tick (AbilityInactive) reads the count from the
--           game state's "get player inventory item count"(24), which is "Get Spirit Particle Count": a
--           save param in the game state's "checkpoint save - s2 spirit particles", outside every sublevel.
--           A spirit particle (BP_S2_SpiritParticle) comes out of an enemy that dies (in Zephyr the
--           Breezebuilder parrots 2-9) and adds 1 when it reaches the gate ("Add Spirit Particle"). The
--           game clears the count on a level load. So a replay started after a game restart had 0 while
--           the recording had had the parrots killed before it (dead at its start, and kept dead by
--           lib/actorstart.lua, so they could not be killed again): the gate stayed dark and the take's
--           superflame never happened. The gates sit in the reloaded design sublevels (Hurricos's in its
--           ART_MASTER, which no reload touches), so a reloaded gate starts dark and lights on its first
--           tick if the restored count is high enough.
--   Spyro 3 gates are active on start, so nothing to restore there.
--
-- File: replay_<take>_state.txt, "key=value" lines. Takes without one restore nothing.
--
-- Log lines: "replay: world state saved ..." / "replay: world state: spirit particles <old> -> <new> (...)",
-- and at play start "replay: power-up gates: <gate> <state> ..." (AbilityState: 0 dark, 1 lit, 2 starting,
-- 3 granted).
local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local paths = require("lib.paths")

local replaystate = {}

local SPIRIT_LIST = "checkpoint save - s2 spirit particles"
local SPIRIT_ITEM = 24 -- EInventoryType::EIT_S2SpiritParticle

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function gameState(pawn)
    local gs = UEHelpers.GetGameplayStatics():GetGameState(pawn)
    if not valid(gs) then return nil end
    return gs
end

local function path(takeId)
    return string.format("%s\\replay_%s_state.txt", paths.modDir, takeId)
end

-- The spirit-particle count, or nil when the game state has none (not Spyro 2's game state, or -1: the
-- param is not there yet). Read the way the gates read it: "get player inventory item count"(24), which
-- returns "Get Spirit Particle Count" (that function's own out-param does not come back to Lua by name).
function replaystate.spirit(pawn)
    local gs = gameState(pawn)
    if not gs then return nil end
    local ok, count = pcall(function()
        local o = {}
        gs["get player inventory item count"](gs, SPIRIT_ITEM, true, o)
        return o["item count"]
    end)
    if not ok or type(count) ~= "number" or count < 0 then return nil end
    return count
end

-- Sets the count: the game's own clear, then the param written in place (no HUD call). If that write does
-- not take, the game's own "Add Spirit Particle" n times (which also refreshes the inventory counter).
-- Returns the count read back and how it was set.
function replaystate.setSpirit(pawn, n)
    local gs = gameState(pawn)
    if not gs then return nil, "no game state" end
    gs["clear spirit particles"](gs)
    if n > 0 then
        pcall(function() gs[SPIRIT_LIST].saveDataList[1].itemParamList.saveParams[1].paramValue = n end)
    end
    local now = replaystate.spirit(pawn)
    if now == n then return now, "written" end
    gs["clear spirit particles"](gs)
    for _ = 1, n do gs["Add Spirit Particle"](gs) end
    return replaystate.spirit(pawn), "added"
end

function replaystate.capture(pawn)
    return { spirit = replaystate.spirit(pawn) }
end

function replaystate.save(takeId, pawn)
    local ok, st = pcall(replaystate.capture, pawn)
    if not ok then
        log("replay: world state not saved: %s", tostring(st))
        return
    end
    local file = io.open(path(takeId), "w")
    if not file then
        log("replay: could not write %s", path(takeId))
        return
    end
    local parts = {}
    for _, key in ipairs({ "spirit" }) do
        if st[key] ~= nil then
            file:write(string.format("%s=%s\n", key, tostring(st[key])))
            parts[#parts + 1] = key .. "=" .. tostring(st[key])
        end
    end
    file:close()
    log("replay: world state saved (%s)", #parts > 0 and table.concat(parts, ", ") or "nothing to save in this game")
end

-- The take's saved state, or nil for a take without a state file.
function replaystate.read(takeId)
    local file = io.open(path(takeId), "r")
    if not file then return nil end
    local st = {}
    for line in file:lines() do
        local key, value = line:match("^(%w+)=(.*)$")
        if key then st[key] = tonumber(value) or value end
    end
    file:close()
    return st
end

-- Puts the saved state back. `when` goes in the log line. Never raises.
function replaystate.applyAndLog(pawn, st, when)
    if not st then return end
    if st.spirit ~= nil then
        local ok, now, how = pcall(function()
            local before = replaystate.spirit(pawn)
            if before == st.spirit then return before, "already" end
            local after, method = replaystate.setSpirit(pawn, st.spirit)
            return after, string.format("%s -> %s, %s", tostring(before), tostring(after), method)
        end)
        if not ok then
            log("replay: world state: setting the spirit particles failed (%s): %s", when, tostring(now))
        elseif how ~= "already" then
            log("replay: world state: spirit particles %s (take started with %d; %s)", how, st.spirit, when)
        end
    end
end

-- The power-up gates as they stand, for the log at play start.
function replaystate.logGates()
    local parts = {}
    for _, gate in ipairs(FindAllOf("AbilityGate_Base_C") or {}) do
        if valid(gate) then
            pcall(function()
                parts[#parts + 1] = string.format("%s state %d (%d of %d)", gate:GetFName():ToString(),
                    gate.AbilityState, gate.WatchEnum_Last, gate.WatchEnum_Value)
            end)
        end
    end
    if #parts > 0 then log("replay: power-up gates: %s", table.concat(parts, ", ")) end
end

return replaystate
