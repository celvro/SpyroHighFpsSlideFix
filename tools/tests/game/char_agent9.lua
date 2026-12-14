-- Agent 9 per-frame recorder for tools/tests/game/char_agent9.ps1, loaded into the probe with
-- `eval return dofile([[<this file>]])`. Defines the global A9:
--   A9.start(name)  opens a9_<name>.csv in the probe folder and records one row per unpaused frame
--   A9.mark(text)   writes a "# mark" line (the host script labels each input phase this way)
--   A9.stop()       closes the file, returns its path
-- Rows: t, dt, x, y, z, vx, vy, vz, mode, yaw (actor), cyaw/cpitch (control rotation), camyaw/campitch
-- (the camera manager's), shots (projectiles spawned so far), then the newest live projectile's id, x, y, z.
-- Shots come from a hook on the gun's OnSpawnProj handler (BP_CPS3342_Agent9Gun_C), registered once per
-- launch; it runs after the Blueprint body (CLAUDE.md), which is fine: it only counts and keeps the actor.
-- Agent 9 reads his controls natively (SP3_Char_* axes), so nothing here presses anything: the host posts
-- real keys and mouse buttons to the game window.
local UEHelpers = require("UEHelpers")
local controller = require("lib.controller")
local paths = require("lib.paths")

local GUN_FN = "/CPS3342_Agent9/Blueprints/BP_CPS3342_Agent9Gun.BP_CPS3342_Agent9Gun_C:" ..
    "BndEvt__ProjLauncher_K2Node_ComponentBoundEvent_0_SP3LauncherEvtSigOnSpawnProj__DelegateSignature"
local TRACK_FOR = 0.6 -- seconds a projectile's position is written after it spawns

local A9 = rawget(_G, "A9") or {}
rawset(_G, "A9", A9)

A9.file = A9.file
A9.recording = false
A9.shots = 0
A9.projs = {}      -- { obj, id, t0 } newest last
A9.lastTime = nil
A9.loopStarted = A9.loopStarted or false
A9.lastShotFrame = nil

local function now(pawn)
    return UEHelpers.GetGameplayStatics():GetTimeSeconds(pawn)
end

local function onSpawn(context, proj)
    if not A9.recording then return end
    local ok, actor = pcall(function() return proj:get() end)
    if not (ok and actor and actor:IsValid()) then return end
    local addr = actor:GetAddress()
    -- the hook is registered as pre and post (Blueprint hooks fire once, after the body): count once
    if A9.lastShotAddr == addr then return end
    A9.lastShotAddr = addr
    A9.shots = A9.shots + 1
    A9.projs[#A9.projs + 1] = { obj = actor, id = A9.shots, t0 = A9.lastTime or 0 }
    if A9.file then A9.file:write(string.format("# shot %d t=%.4f\n", A9.shots, A9.lastTime or 0)) end
end

function A9.hook()
    if A9.hooked then return "hooked already" end
    local fn = StaticFindObject(GUN_FN)
    if not (fn and fn:IsValid()) then return "gun handler not found (is Agent 9 holding his gun?)" end
    local ok, err = pcall(function()
        RegisterHook(GUN_FN, onSpawn, onSpawn)
    end)
    if not ok then return "RegisterHook failed: " .. tostring(err) end
    A9.hooked = true
    return "hooked"
end

local function row()
    local pc = controller.get()
    if not (pc and pc:IsValid()) then return end
    local pawn = pc.Pawn
    if not (pawn and pawn:IsValid()) then return end
    local t = now(pawn)
    if A9.lastTime == t then return end -- paused
    local dt = A9.lastTime and (t - A9.lastTime) or 0
    A9.lastTime = t
    local cmc = pawn.CharacterMovement
    local l = pawn:K2_GetActorLocation()
    local v = cmc.Velocity
    local rot = pawn:K2_GetActorRotation()
    local cr = pc:GetControlRotation()
    local camYaw, camPitch = 0, 0
    local cm = pc.PlayerCameraManager
    if cm and cm:IsValid() then
        local c = cm:GetCameraRotation()
        camYaw, camPitch = c.Yaw, c.Pitch
    end
    local pid, px, py, pz = 0, 0, 0, 0
    for i = #A9.projs, 1, -1 do
        local p = A9.projs[i]
        if not p.obj:IsValid() or t - p.t0 > TRACK_FOR then
            table.remove(A9.projs, i)
        elseif pid == 0 then
            local pl = p.obj:K2_GetActorLocation()
            pid, px, py, pz = p.id, pl.X, pl.Y, pl.Z
        end
    end
    A9.file:write(string.format("%.5f,%.5f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%d,%.3f,%.3f,%.3f\n",
        t, dt, l.X, l.Y, l.Z, v.X, v.Y, v.Z, cmc.MovementMode, rot.Yaw, cr.Yaw, cr.Pitch, camYaw, camPitch,
        A9.shots, pid, px, py, pz))
end

function A9.start(name)
    if A9.file then pcall(function() A9.file:close() end) end
    local path = paths.modDir .. "\\a9_" .. name .. ".csv"
    A9.file = assert(io.open(path, "w"))
    A9.path = path
    A9.file:write("t,dt,x,y,z,vx,vy,vz,mode,yaw,cyaw,cpitch,camyaw,campitch,shots,pid,px,py,pz\n")
    A9.shots, A9.projs, A9.lastTime, A9.lastShotAddr = 0, {}, nil, nil
    A9.recording = true
    if not A9.loopStarted then
        A9.loopStarted = true
        -- LoopInGameThreadAfterFrames never stops in this UE4SS build (docs/probe.md), so it idles on the flag.
        LoopInGameThreadAfterFrames(1, function()
            if not A9.recording then return false end
            local ok, err = pcall(row)
            if not ok and not A9.errored then
                A9.errored = true
                if A9.file then A9.file:write("# error " .. tostring(err) .. "\n") end
            end
            return false
        end)
    end
    return path
end

function A9.mark(text)
    if A9.file then A9.file:write(string.format("# mark %s t=%.4f\n", text, A9.lastTime or 0)) end
    return text
end

function A9.stop()
    A9.recording = false
    if A9.file then A9.file:close() end
    A9.file = nil
    return A9.path
end

-- What the host needs before it starts: who is playing, and Agent 9's movement settings.
function A9.info()
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    if not (pawn and pawn:IsValid()) then return "no pawn" end
    local cmc = pawn.CharacterMovement
    local l = pawn:K2_GetActorLocation()
    local out = { string.format("class=%s", pawn:GetClass():GetFName():ToString()),
        string.format("pos=%.1f,%.1f,%.1f yaw=%.1f mode=%d", l.X, l.Y, l.Z, pawn:K2_GetActorRotation().Yaw, cmc.MovementMode) }
    for _, prop in ipairs({ "MaxWalkSpeed", "MaxAcceleration", "BrakingDecelerationWalking", "GroundFriction",
        "BrakingFrictionFactor", "bUseSeparateBrakingFriction", "JumpZVelocity", "GravityScale", "AirControl",
        "RotationRate", "bOrientRotationToMovement", "bUseControllerDesiredRotation" }) do
        local ok, val = pcall(function() return cmc[prop] end)
        if ok and type(val) == "userdata" and prop == "RotationRate" then
            val = string.format("(%.1f,%.1f,%.1f)", val.Pitch, val.Yaw, val.Roll)
        end
        out[#out + 1] = prop .. "=" .. tostring(ok and val or "?")
    end
    return table.concat(out, " ")
end

return "A9 loaded"
