-- Counts the frames without a pawn and whether the same camera comes back after them (camera_reset.ps1).
local controller = require("lib.controller")

local W = rawget(_G, "CAMERA_RESET") or {}
rawset(_G, "CAMERA_RESET", W)
W.gaps, W.same, W.frames, W.other = 0, 0, 0, 0
W.last, W.missing, W.back, W.error, W.stopped = nil, false, nil, nil, false

-- The follow camera of the pawn the player controls now, or nil.
function W.camera()
    local pc = controller.get()
    if not (pc and pc:IsValid()) then return nil end
    local pawn = pc.Pawn
    if not (pawn and pawn:IsValid()) then return nil end
    local ok, camera = pcall(function() return pawn.FollowCamera end)
    return ok and camera and camera:IsValid() and camera or nil
end

function W.step()
    local camera = W.camera()
    if not camera then
        W.frames, W.missing = W.frames + 1, true
        return
    end
    local address = camera:GetAddress()
    if W.missing then
        W.gaps = W.gaps + 1
        if address == W.last then W.same = W.same + 1 end
    elseif W.last and address ~= W.last then
        W.other = W.other + 1
    end
    W.missing, W.last = false, address
end

function W.read()
    local camera = W.camera()
    if not camera then return "no camera" end
    return string.format("interp=%.4f modifier=%.4f blending=%s gaps=%d same=%d frames=%d swaps=%d camera=%X",
        camera.m_ctrInterp, camera.m_ctrDecelAngleTurnModifier, tostring(camera:IsTransitioning()),
        W.gaps, W.same, W.frames, W.other, camera:GetAddress())
end

-- Takes the pawn away for `frames` frames, as a cutscene does, then gives it back.
function W.away(frames)
    local pc = controller.get()
    local pawn = pc.Pawn
    pc:UnPossess()
    W.back = { pawn = pawn, left = frames }
end

if not W.looping then
    W.looping = true
    LoopInGameThreadAfterFrames(1, function()
        if W.stopped then return end
        local ok, err = pcall(function()
            W.step()
            local back = W.back
            if not back then return end
            back.left = back.left - 1
            if back.left > 0 then return end
            W.back = nil
            if back.pawn:IsValid() then controller.get():Possess(back.pawn) end
        end)
        if not ok then W.error = tostring(err) end
    end)
end
return W.read()
