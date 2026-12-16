local UEHelpers = require("UEHelpers")
local log = require("lib.log")

local ground = {}

local failed = false

-- Ground Z under (x, y), from `up` above z to `down` below; nil for thin air, `z` itself when traces are unavailable.
function ground.zAt(worldContext, x, y, z, up, down)
    local hit = {}
    local ok, blocked = pcall(function()
        return UEHelpers.GetKismetSystemLibrary():LineTraceSingle(worldContext,
            { X = x, Y = y, Z = z + up }, { X = x, Y = y, Z = z - down },
            0 --[[ETraceTypeQuery Visibility]], false, {}, 0 --[[EDrawDebugTrace None]], hit, true,
            { R = 1, G = 0, B = 0, A = 1 }, { R = 0, G = 1, B = 0, A = 1 }, 0)
    end)
    if not ok then
        if not failed then
            failed = true
            log("ground: LineTraceSingle is unavailable (%s); ground checks are skipped", tostring(blocked))
        end
        return z
    end
    if blocked ~= true then return nil end
    local point = hit.OutHit or hit
    local location = point.Location or point.ImpactPoint
    return location and location.Z or nil
end

return ground
