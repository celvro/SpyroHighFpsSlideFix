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
    -- Paused (a conversation may pause the world): skipped, except in the professor test, which wants to see
    -- what the anim instance holds while it is (those rows have dt 0).
    if A9.lastTime == t and not A9.watchTalk then return end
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
    -- The anim instance's own inputs (native SP3_AnimInstance: BaseState/BaseSubState names and the
    -- BaseInput blend-space vector the locomotion reads), for the "runs while talking" report.
    local bstate, bsub, bx, by = "", "", 0, 0
    local okAnim = pcall(function()
        local anim = pawn.Mesh:GetAnimInstance()
        if anim and anim:IsValid() then
            bstate = anim.BaseState:ToString()
            bsub = anim.BaseSubState:ToString()
            local b = anim.BaseInput
            bx, by = b.X, b.Y
        end
    end)
    if not okAnim then bstate = "?" end
    -- The pose itself: the gap between the two foot bones swings while a run or walk cycle plays and stays still
    -- while he stands (A9.findFeet picks the bones; -1 until it has).
    local feet = -1
    if A9.feet then
        pcall(function()
            local m = pawn.Mesh
            local a, b = m:GetSocketLocation(A9.feet[1]), m:GetSocketLocation(A9.feet[2])
            feet = math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
        end)
    end
    A9.file:write(string.format("%.5f,%.5f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%d,%.3f,%.3f,%.3f,%s,%s,%.3f,%.3f,%d,%.2f\n",
        t, dt, l.X, l.Y, l.Z, v.X, v.Y, v.Z, cmc.MovementMode, rot.Yaw, cr.Yaw, cr.Pitch, camYaw, camPitch,
        A9.shots, pid, px, py, pz, bstate, bsub, bx, by, A9.talking() and 1 or 0, feet))
end

-- Is a conversation's text box up? Only when A9.watchTalk is set (the professor test): the box is looked up
-- with FindAllOf, a whole object-array walk, at most once a second until found, then the widget is reused
-- while it stays valid (CLAUDE.md: never poll a lookup that can miss).
-- Each new text box is reported by NotifyOnNewObject (registered once per load of this file); talking() only
-- reads the newest one. 2026-12-14: a FindAllOf("UI_Dialogue_C") once a second while no box was up walked the whole
-- object array (~10 ms) and cost the cap-320 walk-in 7 frames over 8 ms.
if not A9.boxWatched then
    A9.boxWatched = true
    pcall(NotifyOnNewObject, "/UserInterface/MenuScreens/UI_Dialogue.UI_Dialogue_C", function(box)
        A9.box = box
    end)
end

function A9.talking()
    if not A9.watchTalk then return false end
    if not A9.boxLooked then
        -- once: a box made before this file was loaded
        A9.boxLooked = true
        for _, b in ipairs(FindAllOf("UI_Dialogue_C") or {}) do
            pcall(function()
                if b:IsValid() and not b:GetFName():ToString():match("^Default__") then A9.box = b end
            end)
        end
    end
    local box = A9.box
    if not (box and box:IsValid()) then return false end
    local ok, yes = pcall(function() return box.closed ~= true and box:IsVisible() == true end)
    return ok and yes
end

-- Every visible user widget's class, once (called by the professor test when no text box was seen).
function A9.widgets()
    local seen, out = {}, {}
    for _, w in ipairs(FindAllOf("UserWidget") or {}) do
        pcall(function()
            if w:IsValid() and w:IsVisible() == true then
                local c = w:GetClass():GetFName():ToString()
                if not seen[c] then seen[c] = true; out[#out + 1] = c end
            end
        end)
    end
    table.sort(out)
    return #out > 0 and table.concat(out, " ") or "none"
end

-- Agent 9's two foot bones (names with "foot" and l/r), as FNames for GetSocketLocation; for the pose column.
function A9.findFeet()
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    if not (pawn and pawn:IsValid()) then return "no pawn" end
    local m = pawn.Mesh
    local l, r, names = nil, nil, {}
    for i = 0, m:GetNumBones() - 1 do
        local n = m:GetBoneName(i):ToString()
        local low = n:lower()
        if low:find("foot") or low:find("ankle") then
            names[#names + 1] = n
            if not l and (low:match("^l_") or low:match("_l$") or low:match("_l_") or low:find("left")) then l = m:GetBoneName(i) end
            if not r and (low:match("^r_") or low:match("_r$") or low:match("_r_") or low:find("right")) then r = m:GetBoneName(i) end
        end
    end
    if not (l and r) then return "no foot pair among: " .. table.concat(names, " ") end
    A9.feet = { l, r }
    return "feet " .. l:ToString() .. " " .. r:ToString() .. " (of " .. table.concat(names, " ") .. ")"
end

-- The anim instance's BaseState, for leaving free look before a run.
function A9.baseState()
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    local ok, s = pcall(function() return pawn.Mesh:GetAnimInstance().BaseState:ToString() end)
    return ok and s or "?"
end

-- Distance from Agent 9 to the Professor (A9.prof, found by A9.profSpot).
function A9.profDist()
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    local p = A9.prof
    if not (pawn and pawn:IsValid() and p and p:IsValid()) then return -1 end
    local a, b = pawn:K2_GetActorLocation(), p:K2_GetActorLocation()
    return math.floor(math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2) + 0.5)
end

function A9.start(name)
    if A9.file then pcall(function() A9.file:close() end) end
    local path = paths.modDir .. "\\a9_" .. name .. ".csv"
    A9.file = assert(io.open(path, "w"))
    A9.path = path
    A9.file:write("t,dt,x,y,z,vx,vy,vz,mode,yaw,cyaw,cpitch,camyaw,campitch,shots,pid,px,py,pz,bstate,bsub,bx,by,talk,feet\n")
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

-- A height map around (cx, cy, cz): one character per `step` units, rows north (+Y) first, columns +X to the
-- right. '.' within 10 of cz, '+'/'-' within 60 above/below, '^'/'v' further, ' ' no ground within 1500 below,
-- '~' inside a BP_SwimTriggerVolume's bounds (water: Agent 9 cannot swim). Returns the rows joined by '|'.
function A9.groundMap(cx, cy, cz, radius, step)
    local pc = controller.get()
    local pawn = pc.Pawn
    local lib = UEHelpers.GetKismetSystemLibrary()
    local water = {}
    for _, v in ipairs(FindAllOf("BP_SwimTriggerVolume_C") or {}) do
        if v:IsValid() then
            local o, e = {}, {}
            v:GetActorBounds(false, o, e)
            water[#water + 1] = { o.X - e.X, o.X + e.X, o.Y - e.Y, o.Y + e.Y, o.Z - e.Z, o.Z + e.Z }
        end
    end
    A9.water = water
    local rows = {}
    for y = cy + radius, cy - radius, -step do
        local line = {}
        for x = cx - radius, cx + radius, step do
            local hit = {}
            local blocked = lib:LineTraceSingle(pawn, { X = x, Y = y, Z = cz + 400 }, { X = x, Y = y, Z = cz - 1500 },
                0, false, {}, 0, hit, true, { R = 1, G = 0, B = 0, A = 1 }, { R = 0, G = 1, B = 0, A = 1 }, 0)
            local ch = " "
            if blocked == true then
                local h = hit.OutHit or hit
                local z = (h.Location or h.ImpactPoint).Z
                local d = z - cz
                if math.abs(d) <= 10 then ch = "." elseif d > 0 and d <= 60 then ch = "+" elseif d < 0 and d >= -60 then ch = "-"
                elseif d > 0 then ch = "^" else ch = "v" end
                for _, b in ipairs(water) do
                    if x >= b[1] and x <= b[2] and y >= b[3] and y <= b[4] and z <= b[6] + 5 and z >= b[5] - 50 then ch = "~" end
                end
            end
            line[#line + 1] = (math.abs(x - cx) < step / 2 and math.abs(y - cy) < step / 2) and "@" or ch
        end
        rows[#rows + 1] = table.concat(line)
    end
    return table.concat(rows, "|")
end

-- Agent 9 walks along the camera's forward, not his own yaw (setting actor or control rotation does not turn the
-- camera), so the Professor test puts him `dist` behind the Professor on the camera's line, when that line is dry
-- ground at the Professor's feet level. Returns "at spot ..." or "turn <deg> ..." (the camera turn, in yaw degrees,
-- that would bring the line onto the nearest dry ray) or an error text.
function A9.profSpot(dist)
    local ground = require("lib.ground")
    -- pc and pawn are the eval environment's, not this file's globals (2026-12-14: nil here, so every trace missed)
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    if not (pawn and pawn:IsValid()) then return "no pawn" end
    local p = A9.prof
    if not (p and p:IsValid()) then
        p = FindFirstOf("BP_LS333_TheProfessor_C")
        if not (p and p:IsValid()) then return "no professor" end
        A9.prof = p
    end
    local pl = p:K2_GetActorLocation()
    local feet = ground.zAt(pawn, pl.X, pl.Y, pl.Z, 50, 400) or ground.zAt(pawn, pl.X, pl.Y, pl.Z, 300, 2000)
    if not feet then
        A9.prof = nil -- found again next time, in case this one was stale
        return string.format("no ground under the professor at %.0f %.0f %.0f", pl.X, pl.Y, pl.Z)
    end
    local function dry(a)
        local r = math.rad(a)
        local gz
        for d = 100, dist + 50, 50 do
            local z = ground.zAt(pawn, pl.X + math.cos(r) * d, pl.Y + math.sin(r) * d, feet, 150, 300)
            if not z or math.abs(z - feet) > 25 then return nil end
            gz = z
        end
        return gz
    end
    local cy = pc.PlayerCameraManager:GetCameraRotation().Yaw
    local ray = cy + 180
    local gz = dry(ray)
    if not gz then
        local best
        for k = 0, 350, 10 do
            if dry(k) then
                local d = (k - ray + 540) % 360 - 180
                if not best or math.abs(d) < math.abs(best) then best = d end
            end
        end
        if not best then return string.format("no dry ray around the professor (feet %.0f)", feet) end
        return string.format("turn %.1f (camera %.1f, line %.1f wet)", best, cy, ray)
    end
    local r = math.rad(ray)
    local half = pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
    pawn:K2_SetActorLocation({ X = pl.X + math.cos(r) * dist, Y = pl.Y + math.sin(r) * dist, Z = gz + half + 2 }, false, {}, true)
    pawn:K2_SetActorRotation({ Pitch = 0, Yaw = cy, Roll = 0 }, true)
    pawn.CharacterMovement.Velocity = { X = 0, Y = 0, Z = 0 }
    return string.format("at spot: professor %.0f %.0f feet %.0f, camera %.1f, ray %.1f, ground %.0f", pl.X, pl.Y, feet, cy, ray, gz)
end

return "A9 loaded"
