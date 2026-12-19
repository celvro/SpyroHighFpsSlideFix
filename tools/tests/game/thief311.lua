-- Icy Peak (LS311) red egg thief chase, driven without a player (thief311.ps1): Spyro is put on the thief's own trail,
-- TRAIL seconds behind it, so it keeps fleeing; logs every state change, the thief's lowest point and whether it died.
local controller = require("lib.controller")

local T = rawget(_G, "THIEF311") or {}
rawset(_G, "THIEF311", T)
T.TRAIL = T.TRAIL or 0.5
T.MIN_GAP = T.MIN_GAP or 450
T.events, T.trail, T.t, T.frames = {}, {}, 0, 0
T.minZ, T.lastState, T.error, T.stopped, T.follow = math.huge, nil, nil, false, false
T.thief = nil

local hit = {}
local function name(o) return o:GetFName():ToString() end
local function event(fmt, ...) T.events[#T.events + 1] = string.format("%7.3f ", T.t) .. string.format(fmt, ...) end

function T.find()
    for _, a in ipairs(FindAllOf("BP_S3_RedThief_LS311_C") or {}) do
        if a:IsValid() and not name(a):match("^Default__") and T.stateName(a) ~= "?" then return a end
    end
end

function T.stateName(thief)
    local ok, s = pcall(function() return thief.FalconEnemy.CurrentState.State.StateName:ToString() end)
    return ok and s or "?"
end
local stateName = T.stateName

function T.step(dt)
    T.t, T.frames = T.t + dt, T.frames + 1
    local thief = T.thief
    if not (thief and thief:IsValid()) then
        if thief then event("thief gone") end
        T.thief = T.find()
        if T.thief then event("thief %s", name(T.thief)) end
        return
    end
    local l = thief:K2_GetActorLocation()
    local s = stateName(thief)
    local cm = thief.CharacterMovement
    if s ~= T.lastState then
        local v = cm.Velocity
        event("%-16s at %.0f,%.0f,%.0f mode %d/%d vel %.0f,%.0f,%.0f", s, l.X, l.Y, l.Z, cm.MovementMode, cm.CustomMovementMode,
            v.X, v.Y, v.Z)
        T.lastState = s
    end
    if l.Z < T.minZ then T.minZ = l.Z end
    local trail = T.trail
    trail[#trail + 1] = { t = T.t, x = l.X, y = l.Y, z = l.Z }
    while #trail > 2 and trail[2].t <= T.t - T.TRAIL do table.remove(trail, 1) end
    if not T.follow then return end
    local pawn = controller.get().Pawn
    if not (pawn and pawn:IsValid()) then return end
    local p = trail[1]
    local gap = math.sqrt((p.x - l.X) ^ 2 + (p.y - l.Y) ^ 2)
    if gap < T.MIN_GAP then
        -- Standing still: walk in from behind along the last heading, stopping MIN_GAP short.
        local q = pawn:K2_GetActorLocation()
        local dx, dy = l.X - q.X, l.Y - q.Y
        local d = math.sqrt(dx * dx + dy * dy)
        if d <= T.MIN_GAP then return end
        local k = math.min(1, 600 * dt / (d - T.MIN_GAP))
        p = { x = q.X + dx * k * (d - T.MIN_GAP) / d, y = q.Y + dy * k * (d - T.MIN_GAP) / d, z = math.max(q.Z, l.Z) }
    end
    for k in pairs(hit) do hit[k] = nil end
    pawn:K2_SetActorLocation({ X = p.x, Y = p.y, Z = p.z + 60 }, false, hit, true)
end

function T.read()
    local thief = T.thief
    local s = (thief and thief:IsValid()) and stateName(thief) or "none"
    local where = ""
    if thief and thief:IsValid() then
        local l = thief:K2_GetActorLocation()
        where = string.format(" at %.0f,%.0f,%.0f", l.X, l.Y, l.Z)
    end
    return string.format("t=%.1f frames=%d state=%s%s minZ=%.0f follow=%s error=%s\n%s", T.t, T.frames, s, where, T.minZ,
        tostring(T.follow), tostring(T.error), table.concat(T.events, "\n"))
end

-- Redefined on every dofile; the loop below is registered once and always calls the newest one.
function T.tick()
    if T.stopped then return end
    local ok, err = pcall(function()
        local dt = 1 / 30
        local pc = controller.get()
        local pawn = pc and pc:IsValid() and pc.Pawn
        if pawn and pawn:IsValid() then
            local okd, d = pcall(function() return UEHelpers.GetGameplayStatics():GetWorldDeltaSeconds(pawn) end)
            if okd and d and d > 0 then dt = d end
        end
        T.step(dt)
    end)
    if not ok and not T.error then T.error = tostring(err) end
end

if not T.looping then
    T.looping = true
    LoopInGameThreadAfterFrames(1, function() T.tick() end)
end
return T.read()