-- Queries on the player pawn that more than one fix needs.
local spyro = {}

local chargingOut = {}

-- Errors for a pawn that isn't Spyro.
function spyro.isCharging(pawn)
    local out = chargingOut
    out.IsCharging = nil -- the reused table must not answer with the last call's value
    local ret = pawn:IGetIsCharging(out)
    if type(out.IsCharging) == "boolean" then return out.IsCharging end
    if type(ret) == "boolean" then return ret end
    error("IGetIsCharging returned no IsCharging value")
end

local function readFollowCamera(pawn)
    return pawn.FollowCamera
end

local cachedPawn, cachedCamera = nil, nil

-- The native FollowCameraComponent, or nil for a pawn that has none.
function spyro.followCamera(pawn)
    if cachedCamera and cachedPawn == pawn:GetAddress() and cachedCamera:IsValid() then return cachedCamera end
    cachedPawn, cachedCamera = nil, nil
    local ok, component = pcall(readFollowCamera, pawn)
    if ok and component and component:IsValid() then
        cachedPawn, cachedCamera = pawn:GetAddress(), component
        return component
    end
    return nil
end

return spyro
