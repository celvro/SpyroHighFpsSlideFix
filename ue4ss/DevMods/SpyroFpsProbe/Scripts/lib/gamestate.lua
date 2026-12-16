-- FalconGameStateBase.theCurrentGameState; CUTSCENE covers intro movies, which lib/igc.lua cannot see.
local UEHelpers = require("UEHelpers")

local gamestate = { IN_PLAY = 3, CUTSCENE = 5 }

local LOOKUP_EVERY = 1.0
local cached = nil
local nextLookup = 0

local function alive(object)
    if object == nil or type(object) ~= "userdata" and type(object) ~= "table" then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    return ok and valid == true
end

-- nil when there is none to read. `context` is any live object in the world.
function gamestate.current(context)
    if not alive(cached) then
        cached = nil
        local now = os.clock()
        if now < nextLookup or not alive(context) then return nil end
        nextLookup = now + LOOKUP_EVERY
        local gs
        pcall(function() gs = UEHelpers.GetGameplayStatics():GetGameState(context) end)
        if not alive(gs) then return nil end
        cached = gs
    end
    local value
    if not pcall(function() value = cached.theCurrentGameState end) then return nil end
    return type(value) == "number" and value or nil
end

function gamestate.cutscene(context)
    return gamestate.current(context) == gamestate.CUTSCENE
end

function gamestate.forget()
    cached, nextLookup = nil, 0
end

return gamestate
