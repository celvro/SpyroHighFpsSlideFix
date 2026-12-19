-- Bentley's Outpost (LS324) push blocks for bentley_push.ps1: put Bentley beside a block, facing it, and read where it is.
local B = rawget(_G, "BENTLEY_PUSH") or {}
rawset(_G, "BENTLEY_PUSH", B)

local function name(o) return o:GetFName():ToString() end

function B.block(which)
    for _, a in ipairs(FindAllOf("BP_LS324_Pushblock_C") or {}) do
        if a:IsValid() and name(a) == which then return a end
    end
end

-- Slides the block to the end of its track behind a push along `yaw` (a swept move stops at the end), still: the game
-- saves where each block was left, so a push from wherever it is now could run out of track.
function B.toStart(which, yaw)
    local b = B.block(which)
    if not b then return "no block " .. which end
    local l = b:K2_GetActorLocation()
    local r = math.rad(yaw)
    local to = { X = l.X - math.cos(r) * 600, Y = l.Y - math.sin(r) * 600, Z = l.Z }
    b:K2_SetActorLocation(to, true, {}, false)
    pcall(function() b.Cube_Physics:SetPhysicsLinearVelocity({ X = 0, Y = 0, Z = 0 }, false, "None") end)
    local e = b:K2_GetActorLocation()
    return string.format("slid %.1f to its end", math.sqrt((e.X - l.X) ^ 2 + (e.Y - l.Y) ^ 2))
end

-- Bentley `gap` units from the block's centre on the side opposite `yaw`, standing on the block's floor, facing yaw.
function B.place(which, yaw, gap)
    local b = B.block(which)
    if not b then return "no block " .. which end
    local pc = require("lib.controller").get()
    local pawn = pc.Pawn
    local l = b:K2_GetActorLocation()
    local r = math.rad(yaw)
    local at = { X = l.X - math.cos(r) * gap, Y = l.Y - math.sin(r) * gap, Z = l.Z + 40 }
    pawn:K2_TeleportTo(at, { Pitch = 0, Yaw = yaw, Roll = 0 })
    pawn.CharacterMovement.Velocity = { X = 0, Y = 0, Z = 0 }
    pcall(function() pawn.FollowCamera:ResetBehind(true) end)
    pc:SetControlRotation({ Pitch = -15, Yaw = yaw, Roll = 0 })
    pcall(function() pawn.FollowCamera:SetCameraPitchYaw(-15, yaw) end)
    B.start = { X = l.X, Y = l.Y, Z = l.Z }
    return string.format("block %.1f,%.1f,%.1f", l.X, l.Y, l.Z)
end

-- How far the block moved since place(), and where Bentley stands.
function B.moved(which)
    local b = B.block(which)
    if not (b and B.start) then return "no block" end
    local l = b:K2_GetActorLocation()
    local p = require("lib.controller").get().Pawn:K2_GetActorLocation()
    local dx, dy = l.X - B.start.X, l.Y - B.start.Y
    return string.format("moved %.1f (dx %.1f dy %.1f dz %.1f) bentley %.0f,%.0f,%.0f", math.sqrt(dx * dx + dy * dy), dx, dy,
        l.Z - B.start.Z, p.X, p.Y, p.Z)
end

-- Per-frame samples of the block's and Bentley's speed while B.recording: B.summary() gives the share of frames with the
-- block nearly still (the engine's impulse path, under 1 unit/s) and its mean speed while moving.
B.samples = B.samples or {}
function B.record(which)
    B.samples, B.target, B.recording = {}, B.block(which), true
    return "recording"
end
function B.tick()
    if not B.recording then return end
    local b = B.target
    if not (b and b:IsValid()) then B.recording = false return end
    local v = b:GetVelocity()
    local p = require("lib.controller").get().Pawn
    local pv = p.CharacterMovement.Velocity
    local dt = require("UEHelpers").GetGameplayStatics():GetWorldDeltaSeconds(p)
    local bl, pl = b:K2_GetActorLocation(), p:K2_GetActorLocation()
    B.samples[#B.samples + 1] = { dt = dt, v = math.sqrt(v.X * v.X + v.Y * v.Y), pv = math.sqrt(pv.X * pv.X + pv.Y * pv.Y),
        by = bl.Y, py = pl.Y, vy = v.Y, pvy = pv.Y }
end
-- Writes every sample to <probe>/bentley_push_<name>.csv: dt, block Y and speed, Bentley Y and speed.
function B.dump(tag)
    local path = require("lib.paths").modDir .. "\\bentley_push_" .. tag .. ".csv"
    local f = io.open(path, "w")
    if not f then return "cannot write " .. path end
    f:write("i,dt,by,vy,py,pvy\n")
    for i, s in ipairs(B.samples) do
        f:write(string.format("%d,%.6f,%.3f,%.3f,%.3f,%.3f\n", i, s.dt, s.by, s.vy, s.py, s.pvy))
    end
    f:close()
    return path
end

-- Seconds from the block's first move to `units` of travel along Y, or nil when it never got that far.
function B.timeTo(units)
    local first, t, start = B.samples[1], 0, nil
    if not first then return nil end
    for _, s in ipairs(B.samples) do
        t = t + s.dt
        local d = math.abs(s.by - first.by)
        if not start and d > 0.5 then start = t end
        if start and d >= units then return t - start end
    end
    return nil
end

function B.summary()
    B.recording = false
    local n, still, moving, sum, t, psum = #B.samples, 0, 0, 0, 0, 0
    for _, s in ipairs(B.samples) do
        t = t + s.dt
        psum = psum + s.pv
        if s.v < 1 then still = still + 1 else moving, sum = moving + 1, sum + s.v end
    end
    return string.format("frames %d over %.2f s: block still %d, moving %d at mean %.1f u/s; bentley mean %.1f u/s", n, t,
        still, moving, moving > 0 and sum / moving or 0, n > 0 and psum / n or 0)
end
if not B.looping then
    B.looping = true
    LoopInGameThreadAfterFrames(1, function()
        local ok, err = pcall(B.tick)
        if not ok then B.error, B.recording = tostring(err), false end
    end)
end

return "bentley_push loaded"
