-- The game's own state: FalconGameStateBase.theCurrentGameState. 3 is in play (measured in LS213,
-- lib/playerready.lua), 5 is a cutscene -- every in-game cinematic, and Spyro 2's level intro movies too
-- (PortalTransporterTarget_Fade_C.PlayFMV), which lib/igc.lua cannot see: they are MP4s with no IGC actor,
-- and a travel inside one game keeps Spyro's pawn through them, so "no pawn" never says one is playing.
--
-- Read only while travelling or settling. The game state object lives as long as the world, so it is kept
-- and IsValid-checked before every read (CLAUDE.md: a freed object is an access violation, not a Lua error).
-- A miss is looked up again at most once a LOOKUP_EVERY seconds, through GameplayStatics.GetGameState (the
-- world's own pointer, not an object-array walk). A read is an IsValid and one property: a few microseconds.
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

-- The current state as a number, or nil when there is none to read (a menu, a load, no world yet).
-- `context` is any live object in the world: Spyro or the player controller.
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

-- A cutscene or an intro movie is playing, by the game's own account (false when it cannot be read).
function gamestate.cutscene(context)
    return gamestate.current(context) == gamestate.CUTSCENE
end

-- Drop the kept object (tests; a world teardown is caught by IsValid anyway).
function gamestate.forget()
    cached, nextLookup = nil, 0
end

return gamestate
