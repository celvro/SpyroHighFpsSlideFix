-- Sgt. Byrd's basic moves at one cap: a scripted input sequence played by game time, with Byrd's state and
-- every rocket he fires written per frame. Loaded into the running probe by tools/tests/game/char_byrd.ps1
-- (`eval dofile(...)`), which then sends `byrd-home` once and `byrd-run` per cap.
--
--   byrd-home           remember where Byrd stands now (and his yaw) as every run's start
--   byrd-run [tag=...] [len=s]  put Byrd back on the start, wait until he stands still, play the schedule; done
--                       with the paths of the two CSVs it wrote
--
-- Inputs are real key and mouse-button messages posted to the game window (tools/tests/game/char_keys.ps1),
-- because Spyro 3's sub-characters read the native SP3_Char_* axis mappings: the character input component's
-- Blueprint events, which lib/input.lua calls, move Spyro but not Byrd (first run, 2026-12-13: Byrd never
-- moved). Keyboard as bound in DefaultInput.ini: W/D = SP3_Char_JoyL_Y/X, Space = FaceD, LeftShift = FaceL,
-- left mouse = FaceR. Nothing here touches the HUD or a text box.
local UEHelpers = require("UEHelpers")
local cmd = require("lib.cmd")
local log = require("lib.log")
local paths = require("lib.paths")

local ROCKET_CLASS = "/CPS3341_SgtByrd/Blueprints/BP_CPS3341_RocketProj.BP_CPS3341_RocketProj_C"

-- { from, to, { keys held } } in seconds of game time from the run's start.
local SCHEDULE = {
    { 0.0, 1.0, {} },                       -- stand
    { 1.0, 3.0, { "W" } },                  -- walk forward from rest
    { 3.0, 4.5, {} },                       -- stop
    { 4.5, 6.0, { "D" } },                  -- walk right (turn on the ground)
    { 6.0, 7.0, {} },
    { 7.0, 7.1, { "SPACE" } },              -- one tap: take off
    { 7.1, 10.0, {} },                      -- let go: hover / sink
    { 10.0, 13.0, { "SPACE" } },            -- hold jump: climb
    { 13.0, 16.0, { "W", "SPACE" } },       -- fly forward
    { 16.0, 17.5, { "D", "SPACE" } },       -- turn in the air
    { 17.5, 20.0, {} },                     -- let go: descend
    { 20.0, 20.1, { "LMB" } },              -- one tap of FaceR
    { 20.1, 21.0, {} },
    { 21.0, 21.1, { "SHIFT" } },            -- one tap of FaceL
    { 21.1, 22.0, {} },
    { 22.0, 24.0, { "LMB" } },              -- hold FaceR 2 s
    { 24.0, 24.5, {} },
    { 24.5, 26.5, { "SHIFT" } },            -- hold FaceL 2 s
    { 26.5, 29.0, {} },                     -- rockets fly out
}
-- key -> helper command suffixes
local KEYS = {
    W = { "d 87", "u 87" }, D = { "d 68", "u 68" }, SPACE = { "d 32", "u 32" },
    SHIFT = { "d 16", "u 16" }, LMB = { "md L", "mu L" },
}
local KEY_ORDER = { "W", "D", "SPACE", "SHIFT", "LMB" }
local LENGTH = 29.0

-- `sched=jump`: only the flappy jump, for the jump ramp fix (fixes/byrdjump.lua): two taps and a 1 s hold from a
-- standstill, each landing before the next. char_byrd_jump.ps1 reads the peaks.
local JUMP_SCHEDULE = {
    { 0.0, 1.0, {} },
    { 1.0, 1.1, { "SPACE" } },              -- tap 1
    { 1.1, 4.0, {} },
    { 4.0, 4.1, { "SPACE" } },              -- tap 2
    { 4.1, 7.0, {} },
    { 7.0, 8.0, { "SPACE" } },              -- hold 1 s
    { 8.0, 10.0, {} },
}
local JUMP_LENGTH = 10.0
-- `sched=idle`: no keys at all, for the framerate cost of the run itself (char_byrd_fps.ps1)
local IDLE_SCHEDULE = { { 0.0, 1000.0, {} } }
local schedule = SCHEDULE
local PLACE_SETTLE = 1.5 -- seconds standing still before the schedule starts

local B = rawget(_G, "BYRD_TEST") or {}
rawset(_G, "BYRD_TEST", B)
-- Rockets are pooled: an actor is spawned once and then re-used, its Blueprint's `Deactivated` flag cleared by
-- the Spawn VFX event and set again when it explodes. So a flight is a Deactivated true -> false change (or a new
-- actor seen active), not a new object.
B.objs = B.objs or {}   -- { obj, addr, active, flight } per rocket actor known
B.addrs = B.addrs or {}

local function addRocket(obj)
    local ok, addr = pcall(function() return obj:GetAddress() end)
    if not ok or B.addrs[addr] then return end
    B.addrs[addr] = true
    B.objs[#B.objs + 1] = { obj = obj, addr = addr, active = nil }
end

if not B.hooked then
    local ok, err = pcall(function() NotifyOnNewObject(ROCKET_CLASS, addRocket) end)
    B.hooked = ok
    log("byrd: rocket spawn hook %s", ok and "registered" or ("failed: " .. tostring(err)))
end

local function rocketActive(obj)
    local ok, deactivated = pcall(function() return obj.Deactivated end)
    if ok and type(deactivated) == "boolean" then return not deactivated end
    return true
end

-- The key helper: one PowerShell kept running, fed a line per key change.
local HELPER = (debug.getinfo(1, "S").source:match("^@(.*)[/\\]") or ".") .. "/char_keys.ps1"
local READY = paths.modDir .. "\\charkeys.ready"
local EXE = paths.modDir .. "\\..\\..\\..\\Spyro-Win64-Shipping.exe"
B.down = B.down or {}

local function keysStart()
    if B.pipe then return true end
    os.remove(READY)
    local command = string.format('powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%s" -Exe "%s" -Ready "%s"',
        HELPER, EXE, READY)
    local ok, handle = pcall(io.popen, command, "w")
    if not ok or not handle then
        log("byrd: could not start the key helper: %s", tostring(handle))
        return false
    end
    B.pipe = handle
    return true
end

local function keysReady()
    if not B.pipe then return false end
    local f = io.open(READY, "r")
    if not f then return false end
    f:close()
    return true
end

local function send(line)
    if not B.pipe then return end
    local ok = pcall(function() assert(B.pipe:write(line, "\n")); assert(B.pipe:flush()) end)
    if not ok then
        log("byrd: key helper is gone")
        pcall(function() B.pipe:close() end)
        B.pipe = nil
    end
end

-- Holds exactly the keys in `want` (a set), sending a down or up for each change.
local function setKeys(want)
    for _, k in ipairs(KEY_ORDER) do
        local on = want[k] == true
        if (B.down[k] == true) ~= on then
            send(KEYS[k][on and 1 or 2])
            B.down[k] = on
        end
    end
end

keysStart()

local function stepAt(t)
    for _, s in ipairs(schedule) do
        if t >= s[1] and t < s[2] then return s end
    end
    return nil
end

local function describePawn(pawn)
    local cmc = pawn.CharacterMovement
    local parts = { pawn:GetClass():GetFName():ToString() }
    for _, name in ipairs({ "MaxWalkSpeed", "MaxFlySpeed", "MaxAcceleration", "GravityScale", "AirControl",
                            "BrakingDecelerationWalking", "BrakingDecelerationFlying", "JumpZVelocity" }) do
        local ok, v = pcall(function() return cmc[name] end)
        parts[#parts + 1] = string.format("%s=%s", name, ok and tostring(v) or "?")
    end
    local ok, rr = pcall(function() return cmc.RotationRate end)
    if ok and rr then parts[#parts + 1] = string.format("RotationRate.Yaw=%s", tostring(rr.Yaw)) end
    parts[#parts + 1] = string.format("mode=%d/%d", cmc.MovementMode, cmc.CustomMovementMode)
    return table.concat(parts, " ")
end

cmd.register("byrd-home", function(ctx)
    local pawn = ctx.pawn
    local l, r = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation()
    local cr = ctx.pc:GetControlRotation()
    B.home = { x = l.X, y = l.Y, z = l.Z, yaw = r.Yaw, cpitch = cr.Pitch, cyaw = cr.Yaw }
    return "ok", string.format("home %.1f %.1f %.1f yaw %.1f ctrl %.1f/%.1f | %s", l.X, l.Y, l.Z, r.Yaw, cr.Pitch,
        cr.Yaw, describePawn(pawn))
end, { pawn = true, help = "byrd-home - Byrd's start for byrd-run (tools/tests/game/char_byrd.lua)" })

-- the keys as the game sees them this frame (PlayerController:IsInputKeyDown): posted keys arrive a frame or more
-- after they are sent, so this, not the schedule, is what a run's timing is judged by
local GAME_KEYS = { "W", "D", "SpaceBar", "LeftMouseButton" }
local gameKeyArgs, gameKeysBroken = {}, false
local function gameKeys(pc)
    if gameKeysBroken then return "-1,-1,-1,-1" end
    local ok, out = pcall(function()
        local t = {}
        for i, name in ipairs(GAME_KEYS) do
            gameKeyArgs[i] = gameKeyArgs[i] or { KeyName = FName(name) }
            t[i] = pc:IsInputKeyDown(gameKeyArgs[i]) and 1 or 0
        end
        return table.concat(t, ",")
    end)
    if ok then return out end
    gameKeysBroken = true
    print("[SpyroFpsProbe] byrd: IsInputKeyDown failed: " .. tostring(out) .. "\n")
    return "-1,-1,-1,-1"
end

cmd.register("byrd-run", function(ctx, args)
    if not B.home then return "error", "byrd-home first" end
    local tag, len = "run", LENGTH
    -- lib/cmd.lua hands key=value tokens over as named fields (args.tag), not as list entries
    tag = args.tag or tag
    schedule = args.sched == "jump" and JUMP_SCHEDULE or args.sched == "idle" and IDLE_SCHEDULE or SCHEDULE
    if args.sched == "jump" then len = JUMP_LENGTH end
    len = tonumber(args.len or "") or len
    local statics = UEHelpers.GetGameplayStatics()
    local stamp = os.date("%Y%m%d_%H%M%S")
    local mainPath = string.format("%s\\byrd_%s_%s.csv", paths.modDir, tag, stamp)
    local rocketPath = string.format("%s\\byrd_%s_%s_rockets.csv", paths.modDir, tag, stamp)
    local main = io.open(mainPath, "w")
    local rk = io.open(rocketPath, "w")
    if not (main and rk) then return "error", "cannot write " .. mainPath end
    main:write("t,dt,x,y,z,yaw,vx,vy,vz,mode,cmode,cyaw,cpitch,keyD,keyW,space,lmb,shift,rockets,gW,gD,gSpace,gLmb\n")
    rk:write("t,id,born,x,y,z\n")
    local s = { phase = "place", t = 0, still = 0, frames = 0 }
    local h = B.home
    -- the follow camera feeds the control rotation back each frame, so it is turned too (as tools/replay.lua
    -- does); SetControlRotation alone left a cap-320 run facing where the previous run ended
    local cameraFailed = false
    local function face(pawn, pc)
        pc:SetControlRotation({ Pitch = h.cpitch, Yaw = h.cyaw, Roll = 0 })
        if cameraFailed then return end
        if not pcall(function() pawn.FollowCamera:SetCameraPitchYaw(h.cpitch, h.cyaw) end) then cameraFailed = true end
    end
    local function place(pawn, pc)
        setKeys({})
        pawn:K2_TeleportTo({ X = h.x, Y = h.y, Z = h.z }, { Pitch = 0, Yaw = h.yaw, Roll = 0 })
        pawn.CharacterMovement.Velocity = { X = 0, Y = 0, Z = 0 }
        face(pawn, pc)
    end
    if not keysStart() then return "error", "no key helper" end
    place(ctx.pawn, ctx.pc)
    return "started", "placing Byrd", function(c)
        local pawn, pc = c.pawn, c.pc
        if not (pawn and pawn:IsValid()) then return nil end
        local cmc = pawn.CharacterMovement
        local dt = statics:GetWorldDeltaSeconds(pawn)
        if s.phase == "place" then
            local v = cmc.Velocity
            local speed = math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)
            -- hold the start heading every frame: a teleport made while the last run was still landing came
            -- out facing the other way (2026-12-14: cap 320 started at yaw 86.6 instead of -105)
            local yawOff = math.abs(((pawn:K2_GetActorRotation().Yaw - h.yaw + 180) % 360) - 180)
            -- the actor yaw is not forced here: doing it every frame made it flip by up to 168 deg at 320 and
            -- never settle (2026-12-14); the teleport sets it once and the camera/control rotation hold it
            face(pawn, pc)
            if speed < 1 and cmc.MovementMode == 1 then s.still = s.still + dt else s.still = 0 end
            s.t = s.t + dt
            -- Byrd may rest in a mode other than walking: after 4 s, still is enough
            if s.t > 4 and speed < 1 and cmc.MovementMode ~= 1 then s.still = s.still + dt end
            setKeys({})
            if s.t > 20 then
                main:close()
                rk:close()
                return "error", string.format("Byrd never settled: yaw %.1f (home %.1f, widest %.1f off) ctrl %.1f mode %d/%d speed %.1f still %.2f s camera %s",
                    pawn:K2_GetActorRotation().Yaw, h.yaw, s.maxOff or 0, pc:GetControlRotation().Yaw, cmc.MovementMode,
                    cmc.CustomMovementMode, speed, s.still, cameraFailed and "failed" or "ok")
            end
            if s.t > 12 and not keysReady() then
                main:close()
                rk:close()
                return "error", "the key helper (char_keys.ps1) never wrote " .. READY
            end
            if s.t > 1 then s.maxOff = math.max(s.maxOff or 0, yawOff) end
            if s.still >= PLACE_SETTLE and yawOff <= 2 and keysReady() then
                s.placeMode = string.format("%d/%d yaw=%.1f", cmc.MovementMode, cmc.CustomMovementMode,
                    pawn:K2_GetActorRotation().Yaw)
                face(pawn, pc)
                s.phase, s.t = "play", 0
                s.flights = 0
                -- the actors already in the pool (one walk of the object array, before timing starts)
                for _, obj in ipairs(FindAllOf("BP_CPS3341_RocketProj_C") or {}) do addRocket(obj) end
                for _, rocket in ipairs(B.objs) do
                    rocket.active, rocket.flight, rocket.last = true, nil, nil -- nothing in flight counts as new
                end
                s.pool = #B.objs
            end
            return nil
        end
        -- play: this frame's tick has run with the inputs sent last frame; sample it, then send the next
        s.t = s.t + dt
        s.frames = s.frames + 1
        B.now = s.t
        local l, r = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation()
        local v, cr = cmc.Velocity, pc:GetControlRotation()
        local step = stepAt(s.t) or { 0, 0, {} }
        local held = {}
        for _, k in ipairs(step[3]) do held[k] = true end
        main:write(string.format("%.5f,%.5f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%d,%.3f,%.3f,%g,%g,%d,%d,%d,%d,%s\n",
            s.t, dt, l.X - h.x, l.Y - h.y, l.Z - h.z, r.Yaw, v.X, v.Y, v.Z, cmc.MovementMode, cmc.CustomMovementMode,
            cr.Yaw, cr.Pitch, held.D and 1 or 0, held.W and 1 or 0, held.SPACE and 1 or 0, held.LMB and 1 or 0,
            held.SHIFT and 1 or 0, s.flights, gameKeys(pc)))
        for _, rocket in ipairs(B.objs) do
            if rocket.obj:IsValid() then
                -- flying: not Deactivated and moved since last frame (a parked pool actor does neither)
                local ok, rl = pcall(function() return rocket.obj:K2_GetActorLocation() end)
                local moved = false
                if ok and rl and rocket.last then
                    local dx, dy, dz = rl.X - rocket.last.X, rl.Y - rocket.last.Y, rl.Z - rocket.last.Z
                    moved = dx * dx + dy * dy + dz * dz > 1e-4
                end
                if ok and rl then rocket.last = { X = rl.X, Y = rl.Y, Z = rl.Z } end
                local active = moved and rocketActive(rocket.obj)
                if active and not rocket.active then
                    s.flights = s.flights + 1
                    rocket.flight, rocket.born = s.flights, s.t
                end
                if not rocketActive(rocket.obj) then rocket.flight = nil end
                rocket.active = active
                if active and rocket.flight then
                    rk:write(string.format("%.5f,%d,%.5f,%.3f,%.3f,%.3f\n", s.t, rocket.flight, rocket.born,
                        rl.X - h.x, rl.Y - h.y, rl.Z - h.z))
                end
            else
                rocket.active, rocket.dead = false, true
            end
        end
        if s.t >= len then
            setKeys({})
            main:close()
            rk:close()
            B.now = nil
            local live = {}
            for _, rocket in ipairs(B.objs) do
                if rocket.dead then B.addrs[rocket.addr] = nil else live[#live + 1] = rocket end
            end
            B.objs = live
            return "done", string.format("start mode %s frames=%d fps=%.1f main=%s rockets=%s", tostring(s.placeMode) .. " pool=" .. tostring(s.pool) .. " flights=" .. s.flights,
                s.frames, s.frames / s.t, mainPath, rocketPath)
        end
        setKeys(held)
        return nil
    end, 90
end, { pawn = true, help = "byrd-run [tag=x] [len=s] - Byrd's scripted move sequence from byrd-home (tools/tests/game/char_byrd.lua)" })

log("byrd: commands byrd-home and byrd-run registered")
return "byrd test loaded"
