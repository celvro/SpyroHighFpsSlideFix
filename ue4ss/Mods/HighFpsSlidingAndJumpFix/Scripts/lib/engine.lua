-- Cached engine handles, and the frame counters for hooks, which run outside the tick.
local UEHelpers = require("UEHelpers")

-- UEHelpers.GetPlayerController searches every object.
local CONTROLLER_RETRY_FRAMES = 30

local engine = {
    frame = 0,   -- engine frames, counted by the tick; hooks use it to act once per frame
    dt = 1 / 60, -- the length of the frame that just finished
}

local cachedController = nil
local controllerRetryIn = 0
local cachedStatics = nil

function engine.getPlayerController()
    if cachedController and cachedController:IsValid() then return cachedController end
    cachedController = nil
    if controllerRetryIn > 0 then
        controllerRetryIn = controllerRetryIn - 1
        return nil
    end
    local pc = UEHelpers.GetPlayerController()
    if pc:IsValid() then
        cachedController = pc
    else
        controllerRetryIn = CONTROLLER_RETRY_FRAMES
    end
    return cachedController
end

local cachedMovementPawn, cachedMovement = nil, nil

function engine.characterMovement(pawn)
    local address = pawn:GetAddress()
    if cachedMovement and cachedMovementPawn == address and cachedMovement:IsValid() then
        return cachedMovement
    end
    cachedMovementPawn, cachedMovement = nil, nil
    local cmc = pawn.CharacterMovement
    if not cmc:IsValid() then return cmc end -- the caller reports an invalid component
    cachedMovementPawn, cachedMovement = address, cmc
    return cmc
end

function engine.getGameplayStatics()
    if not (cachedStatics and cachedStatics:IsValid()) then cachedStatics = UEHelpers.GetGameplayStatics() end
    return cachedStatics
end

function engine.worldDeltaSeconds(context)
    return engine.getGameplayStatics():GetWorldDeltaSeconds(context)
end

return engine
