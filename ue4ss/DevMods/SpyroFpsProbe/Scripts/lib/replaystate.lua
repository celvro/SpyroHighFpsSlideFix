-- Level state outside the reloaded sublevels that a take depends on: docs/findings/replay-world-state.md.
-- Spyro 2's spirit-particle count lights the power-up gates (AbilityState: 0 dark, 1 lit, 2 starting, 3 granted).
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

-- nil outside Spyro 2. "Get Spirit Particle Count" itself does not hand its out-param to Lua.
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
