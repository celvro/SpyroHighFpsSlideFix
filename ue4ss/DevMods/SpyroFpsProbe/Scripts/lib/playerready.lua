-- Sends the reloaded sublevels' actors the level-start events a reload skips, or no NPC can be talked to: docs/probe.md.
-- Only these classes: PlayerReady on every actor that has one starts a cinematic by itself.
local log = require("lib.log")

local playerready = {}

-- Keep in step with tools/quicksave.lua's RELOAD_SUFFIXES.
playerready.SUFFIXES = { design = true, enemy = true, loot = true, cinematics = true }
playerready.CLASS = "IGC_Selector_C"   -- gets PlayerReady
playerready.IGC_CLASS = "Spyro_IGC_Base_C" -- gets GameStateChange
playerready.GAME_STATE_CLASS = "FalconGameStateBase"
-- Other classes whose OnPlayerReady handler starts something visible (docs/findings/onplayerready-handlers.md).
playerready.STARTERS = { BP_Whirlwind_C = "Begin" }

-- class address -> { [class name] = true/false }. A reload frees the classes and reuses their addresses: forget it then.
local kinds = {}
function playerready.forgetClasses() kinds = {} end

local function alive(object)
    if object == nil then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    return ok and valid == true
end

function playerready.wanted(sublevel, level)
    if type(sublevel) ~= "string" or type(level) ~= "string" then return false end
    local prefix, suffix = sublevel:match("^(LS%d+)_(.+)$")
    return prefix == level and playerready.SUFFIXES[suffix:lower()] == true
end

function playerready.derives(actor, wantedName)
    local class
    if not pcall(function() class = actor:GetClass() end) or not alive(class) then return false end
    local key
    if not pcall(function() key = class:GetAddress() end) then return false end
    local known = kinds[key]
    if not known then
        known = {}
        kinds[key] = known
    end
    if known[wantedName] ~= nil then return known[wantedName] end
    local answer, at = false, class
    for _ = 1, 16 do
        if not alive(at) then break end
        local name
        if not pcall(function() name = at:GetFName():ToString() end) then break end
        if name == wantedName then answer = true; break end
        local super
        if not pcall(function() super = at:GetSuperStruct() end) then break end
        at = super
    end
    known[wantedName] = answer
    return answer
end

function playerready.isSelector(actor) return playerready.derives(actor, playerready.CLASS) end
function playerready.isIgc(actor) return playerready.derives(actor, playerready.IGC_CLASS) end

function playerready.sublevelOf(actor)
    local name
    pcall(function() name = actor:GetOuter():GetOuter():GetFName():ToString() end)
    return name
end

function playerready.gameState()
    local gs = FindFirstOf(playerready.GAME_STATE_CLASS)
    if not alive(gs) then return nil end
    local cur, prev
    if not pcall(function() cur, prev = gs.theCurrentGameState, gs.thePreviousGameState end) then return nil end
    if type(cur) ~= "number" then return nil end
    return cur, type(prev) == "number" and prev or cur
end

-- Returns the names of the actors called and failed (ready, state, started) and the game state sent; current is nil for none.
function playerready.notify(level)
    playerready.forgetClasses()
    local result = { ready = {}, readyFailed = {}, state = {}, stateFailed = {}, started = {}, startFailed = {} }
    result.current, result.previous = playerready.gameState()
    for _, actor in ipairs(FindAllOf("Actor") or {}) do
        if alive(actor) and playerready.wanted(playerready.sublevelOf(actor), level) then
            if playerready.isSelector(actor) then
                local name = actor:GetFName():ToString()
                local list = pcall(function() actor:PlayerReady() end) and result.ready or result.readyFailed
                list[#list + 1] = name
            elseif result.current and playerready.isIgc(actor) then
                local name = actor:GetFName():ToString()
                local list = pcall(function() actor:GameStateChange(result.previous, result.current) end)
                    and result.state or result.stateFailed
                list[#list + 1] = name
            else
                for cls, handler in pairs(playerready.STARTERS) do
                    if playerready.derives(actor, cls) then
                        local name = actor:GetFName():ToString()
                        local list = pcall(function() actor[handler](actor) end) and result.started
                            or result.startFailed
                        list[#list + 1] = name
                        break
                    end
                end
            end
        end
    end
    return result
end

function playerready.notifyAndLog(level)
    local ok, result = pcall(playerready.notify, level)
    if not ok then
        log("replay: level-start events for the reloaded NPC dialogues failed: %s", tostring(result))
        return
    end
    local failed = {}
    for _, name in ipairs(result.readyFailed) do failed[#failed + 1] = name end
    for _, name in ipairs(result.stateFailed) do failed[#failed + 1] = name end
    for _, name in ipairs(result.startFailed) do failed[#failed + 1] = name end
    local stateText = result.current
        and string.format("game state %d sent to %d dialogue/cutscene actor(s)", result.current, #result.state)
        or "no game state to send to the dialogue/cutscene actors"
    log("replay: PlayerReady sent to %d reloaded NPC dialogue selector(s), %s, %d other level-start actor(s) started in %s%s",
        #result.ready, stateText, #result.started, tostring(level), #failed > 0 and ("; failed on " .. table.concat(failed, ", ")) or "")
end

return playerready
