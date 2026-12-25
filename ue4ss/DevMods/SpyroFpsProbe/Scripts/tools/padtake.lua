-- Usage (docs/pad-replay.md): pad-record start [arm=1] [std=1], pad-record stop, pad-replay <id>, pad-abort, pad-takes [level].
-- Records the pad every frame, whoever is played and whatever is up, and replays it through a virtual pad (tools/PadPipe).
-- pad_<level>_<stamp>.csv: per segment "# seg,<n>,<level>,<char>,<anchor>,<x>,<y>,<z>,<yaw>,<ctrlPitch>,<ctrlYaw>,<state>,<cut>,<gems>",
-- then rows t,lx,ly,rx,ry,lt,rt,buttons (raw stick -1..1, XInput bits). pad_<id>_ref.csv and _run<cap>_<stamp>.csv are traces.
-- padsession.go / padreplay.go (a session id) arm a recording / a playback at startup, and are read once.
local log = require("lib.log")
local paths = require("lib.paths")
local levels = require("lib.levels")
local controller = require("lib.controller")
local cmd = require("lib.cmd")
local gamestate = require("lib.gamestate")
local skillpoints = require("lib.skillpoints")
local recordflag = require("lib.recordflag")
local nearby = require("lib.nearby")
local realkeys = require("lib.realkeys")
local UEHelpers = require("UEHelpers")

local padtake = {}

local DEAD_ZONE = 0.25
local HELPER = paths.modDir .. "\\PadPipe\\PadPipe.exe"
local READY = paths.modDir .. "\\padpipe.ready"
local SERVER = realkeys.pipeName("spyropad")
local HELD = READY .. ".held" -- the helper's "<times> <seconds>" it held a press back: another window was in front
local SESSION_GO = paths.modDir .. "\\padsession.go"
local REPLAY_GO = paths.modDir .. "\\padreplay.go"
local HELPER_WAIT = 15    -- seconds to wait for the helper's virtual pad
local LEVEL_WAIT = 120    -- seconds a playback waits for a segment's level
local SETTLE_HERE = 1.0   -- seconds on the start spot of a mid-level ("here") segment before it plays
local LEVEL_EVERY = 0.5   -- seconds between level-name reads while a segment runs

local AXES = { "Gamepad_LeftX", "Gamepad_LeftY", "Gamepad_RightX", "Gamepad_RightY",
    "Gamepad_LeftTriggerAxis", "Gamepad_RightTriggerAxis" }
-- XInput button bits, as XINPUT_GAMEPAD's wButtons
local BUTTONS = {
    { "Gamepad_DPad_Up", 0x0001 }, { "Gamepad_DPad_Down", 0x0002 }, { "Gamepad_DPad_Left", 0x0004 },
    { "Gamepad_DPad_Right", 0x0008 }, { "Gamepad_Special_Right", 0x0010 }, { "Gamepad_Special_Left", 0x0020 },
    { "Gamepad_LeftThumbstick", 0x0040 }, { "Gamepad_RightThumbstick", 0x0080 },
    { "Gamepad_LeftShoulder", 0x0100 }, { "Gamepad_RightShoulder", 0x0200 },
    { "Gamepad_FaceButton_Bottom", 0x1000 }, { "Gamepad_FaceButton_Right", 0x2000 },
    { "Gamepad_FaceButton_Left", 0x4000 }, { "Gamepad_FaceButton_Top", 0x8000 },
}

local function gemCount()
    local ok, n = pcall(function()
        local gs = FindFirstOf("FalconGameStateBase")
        if not (gs and gs:IsValid()) then return nil end
        local out = {}
        gs["get player inventory item count"](gs, 1, false, out)
        -- The count includes the HUD's debug extra, which Moneybags does not take.
        return out["item count"] - (gs.debug_extra_treasure or 0)
    end)
    return ok and tonumber(n) or nil
end
local cuts = 0 -- cutscenes started: an intro is several back to back with the game state at 5 throughout
local cutHook = nil -- nil: not tried; true: hooked; false: failed (logged once)
local function hookCuts()
    if cutHook ~= nil then return end
    local ok, err = pcall(function()
        RegisterHook("/Script/MovieScene.MovieSceneSequencePlayer:Play", function(context)
            local okState, cutscene = pcall(function()
                local pc = controller.get()
                return pc:IsValid() and gamestate.current(pc) == gamestate.CUTSCENE
            end)
            if okState and cutscene then cuts = cuts + 1 end
        end)
    end)
    cutHook = ok
    if ok then log("padtake: counting cutscenes (MovieSceneSequencePlayer:Play hooked)")
    else log("padtake: could not hook MovieSceneSequencePlayer:Play (%s); cutscenes anchor on the game state only", tostring(err)) end
end

local keys = nil -- FKey tables, built on first use (FName needs the engine up)
local function keyTables()
    if keys then return keys end
    keys = { axes = {}, buttons = {} }
    for i, name in ipairs(AXES) do keys.axes[i] = { KeyName = FName(name) } end
    for i, b in ipairs(BUTTONS) do keys.buttons[i] = { key = { KeyName = FName(b[1]) }, bit = b[2] } end
    return keys
end

local function rawStick(v)
    if v == 0 then return 0 end
    local s = v < 0 and -1 or 1
    return s * math.min(1, math.abs(v) * (1 - DEAD_ZONE) + DEAD_ZONE)
end

local function readPad(pc)
    local k = keyTables()
    local a = {}
    for i, key in ipairs(k.axes) do
        local ok, v = pcall(pc.GetInputAnalogKeyState, pc, key)
        a[i] = ok and type(v) == "number" and v or 0
    end
    local bits = 0
    for _, b in ipairs(k.buttons) do
        local ok, down = pcall(pc.IsInputKeyDown, pc, b.key)
        if ok and down then bits = bits | b.bit end
    end
    return rawStick(a[1]), rawStick(a[2]), rawStick(a[3]), rawStick(a[4]), a[5], a[6], bits
end

local function stamp() return os.date("%Y%m%d_%H%M%S") end

local function charName(pawn)
    local ok, n = pcall(function() return pawn:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

-- The pawn, its level and the level's origin; the level is read on a pawn change and every LEVEL_EVERY s.
local seen = { address = nil, level = nil, at = 0 }
local function where(pc)
    local pawn = pc:IsValid() and pc.Pawn or nil
    if not (pawn and pawn:IsValid()) then seen.address = nil; return nil end
    local address = pawn:GetAddress()
    local now = os.clock()
    if address ~= seen.address or now >= seen.at then
        seen.address, seen.at = address, now + LEVEL_EVERY
        local level, origin = levels.current(pawn)
        seen.level, seen.origin = level, origin or { X = 0, Y = 0 }
    end
    return pawn, seen.level, seen.origin
end

local function isReady(pawn)
    local pending = levels.pending(pawn)
    return pending == 0
end

-- Columns: cpitch/cyaw control rotation; campitch/camyaw the camera manager's; wall os.clock; cut cutscenes so far; utc
-- the machine-wide Unix time in seconds (the same in every game copy, for comparing two traces), -1 until
-- a pad-record command has calibrated it.
local TRACE_HEADER = "seg,t,x,y,z,yaw,vx,vy,vz,speed,mode,lx,ly,rx,ry,lt,rt,buttons,cpitch,cyaw,campitch,camyaw,wall,state,cut,utc\n"
-- os.time() is whole seconds: waiting out one tick (under a second, once) gives its offset from os.clock().
local utcOffset = nil
local function calibrateClock()
    if utcOffset then return end
    local was, now = os.time(), nil
    for _ = 1, 1e8 do
        now = os.time()
        if now ~= was then utcOffset = now - os.clock(); return end
    end
end
local function sharedClock() return utcOffset and utcOffset + os.clock() or -1 end

local function traceRow(f, seg, t, pawn, o, lx, ly, rx, ry, lt, rt, bits, pc)
    local ok, err = pcall(function()
        local loc, vel = pawn:K2_GetActorLocation(), pawn.CharacterMovement.Velocity
        local cp, cy, kp, ky = 0, 0, 0, 0
        pcall(function()
            local cr = pc:GetControlRotation(); cp, cy = cr.Pitch, cr.Yaw
            local cam = pc.PlayerCameraManager
            if cam and cam:IsValid() then local kr = cam:GetCameraRotation(); kp, ky = kr.Pitch, kr.Yaw end
        end)
        f:write(string.format("%d,%.4f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%s,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%d,%.3f,%.3f,%.3f,%.3f,%.4f,%s,%d,%.4f\n",
            seg, t, loc.X - o.X, loc.Y - o.Y, loc.Z, pawn:K2_GetActorRotation().Yaw, vel.X, vel.Y, vel.Z,
            math.sqrt(vel.X * vel.X + vel.Y * vel.Y), tostring(pawn.CharacterMovement.MovementMode),
            lx, ly, rx, ry, lt, rt, bits, cp, cy, kp, ky, os.clock(), tostring(gamestate.current(pawn)), cuts, sharedClock()))
    end)
    return ok, err
end

-- ---------------------------------------------------------------- recording

local rec = nil      -- { id, file, trace, seg, segT0, segAnchor, frames, armed }
local lastSaved = nil

local function openSession(idLevel)
    local id = string.format("%s_%s", idLevel or "LSxxx", stamp())
    local file = io.open(string.format("%s\\pad_%s.csv", paths.modDir, id), "w")
    local trace = io.open(string.format("%s\\pad_%s_ref.csv", paths.modDir, id), "w")
    if not (file and trace) then return nil, "could not open the session files" end
    file:write(string.format("# v2|started=%s\n", os.date("%Y-%m-%d %H:%M:%S")))
    file:write("t,lx,ly,rx,ry,lt,rt,buttons\n")
    trace:write(TRACE_HEADER)
    return { id = id, file = file, trace = trace, seg = 0, frames = 0, seconds = 0 }
end

local function beginSegment(pc, pawn, level, origin, anchor, state)
    rec.seg = rec.seg + 1
    if level ~= rec.segLevel then skillpoints.hold(pawn, level) end
    if anchor ~= "state" and anchor ~= "cut" then rec.cutBase = cuts end
    rec.segT0, rec.segLevel, rec.segAddress, rec.segState, rec.segCut = os.clock(), level, pawn:GetAddress(), state, cuts - (rec.cutBase or cuts)
    local loc, rot, ctrl = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation(), pc:GetControlRotation()
    rec.file:write(string.format("# seg,%d,%s,%s,%s,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%d,%d\n", rec.seg, level, charName(pawn),
        anchor, loc.X - origin.X, loc.Y - origin.Y, loc.Z, rot.Yaw, ctrl.Pitch, ctrl.Yaw, state or -1, rec.segCut, gemCount() or -1))
    log("padtake: segment %d of %s: %s as %s (%s, game state %s, cutscene %d)", rec.seg, rec.id, level, charName(pawn), anchor, tostring(state), rec.segCut)
end

local function endSegment(why)
    if rec and rec.segT0 then
        log("padtake: segment %d of %s ended after %.1f s (%s)", rec.seg, rec.id, os.clock() - rec.segT0, why)
        rec.seconds = rec.seconds + (os.clock() - rec.segT0)
        rec.segT0 = nil
    end
end

local function stopRecord(why)
    if not rec then return end
    endSegment(why)
    recordflag.set(nil)
    skillpoints.release(true)
    rec.file:close(); rec.trace:close()
    nearby.close(rec.near)
    lastSaved = { id = rec.id, frames = rec.frames, seconds = rec.seconds, segments = rec.seg, std = rec.std, loose = rec.loose or 0, snaps = rec.camSnaps or 0 }
    log("padtake: session %s saved, %d segment(s), %d frames, %.1f s (%s)", rec.id, rec.seg, rec.frames, rec.seconds, why)
    rec = nil
end

local function setCamera(pawn, pc, seg)
    pcall(function() pc:SetControlRotation({ Pitch = seg.ctrlPitch, Yaw = seg.ctrlYaw, Roll = 0 }) end)
    pcall(function()
        local cam = pawn.FollowCamera
        if cam and cam:IsValid() then cam:SetCameraPitchYaw(seg.ctrlPitch, seg.ctrlYaw) end
    end)
end

-- A standard recording (docs/pad-standard.md): at each rest of the character the camera's yaw is eased onto the grid, once.
local CAM_GRID, CAM_REST, CAM_EASE = 5, 0.25, 0.15
local function offGrid(v) return math.abs(v) > 0.001 and math.abs(v) < 0.995 end
local function angle(d) return (d + 180) % 360 - 180 end
local function updateStandard(pc, pawn, state, now, lx, ly, rx, ry, lt, rt)
    if state ~= 3 then rec.rest = nil; return end
    if offGrid(lx) or offGrid(ly) or offGrid(lt) or offGrid(rt) then
        rec.loose = (rec.loose or 0) + 1
        if rec.loose == 30 then log("padtake: WARNING: this recording is not standard (stick %.2f %.2f, triggers %.2f %.2f): the filter is off or the real pad reaches the game too", lx, ly, lt, rt) end
    end
    local vel = pawn.CharacterMovement.Velocity
    if lx ~= 0 or ly ~= 0 or rx ~= 0 or ry ~= 0 or vel.X * vel.X + vel.Y * vel.Y + vel.Z * vel.Z > 1 then rec.rest = nil; return end
    local c = pc:GetControlRotation()
    local r = rec.rest
    -- still: less than 0.1 deg of yaw over the whole CAM_REST window
    if not r or (not r.from and math.abs(angle(c.Yaw - r.yaw)) > 0.1) then rec.rest = { at = now, yaw = c.Yaw }; return end
    if r.done or now - r.at < CAM_REST then return end
    if not r.from then
        r.from, r.yaw = now, c.Yaw
        r.toYaw = math.floor(r.yaw / CAM_GRID + 0.5) * CAM_GRID
    end
    local u = math.min(1, (now - r.from) / CAM_EASE)
    setCamera(pawn, pc, { ctrlPitch = c.Pitch, ctrlYaw = r.yaw + (r.toYaw - r.yaw) * u })
    if u >= 1 then r.done = true; rec.camSnaps = (rec.camSnaps or 0) + 1 end
end

local function updateRecord(pc)
    local pawn, level, origin = where(pc)
    if rec.segT0 then
        if not pawn or pawn:GetAddress() ~= rec.segAddress or level ~= rec.segLevel then
            endSegment(not pawn and "no pawn (loading)" or level ~= rec.segLevel and ("now in " .. tostring(level)) or "a new pawn")
        end
    end
    local state = pawn and gamestate.current(pawn) or nil
    if rec.segT0 and state ~= rec.segState then
        endSegment(string.format("game state %s -> %s", tostring(rec.segState), tostring(state)))
        beginSegment(pc, pawn, level, origin, "state", state)
    elseif rec.segT0 and rec.cutBase and cuts - rec.cutBase ~= rec.segCut then
        endSegment(string.format("cutscene %d started", cuts - rec.cutBase))
        beginSegment(pc, pawn, level, origin, "cut", state)
    end
    if not rec.segT0 then
        if not (pawn and level and isReady(pawn)) then return end
        beginSegment(pc, pawn, level, origin, rec.nextAnchor or "arrival", state)
        rec.nextAnchor = nil
    end
    local t = os.clock() - rec.segT0
    local lx, ly, rx, ry, lt, rt, bits = readPad(pc)
    rec.file:write(string.format("%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%d\n", t, lx, ly, rx, ry, lt, rt, bits))
    traceRow(rec.trace, rec.seg, t, pawn, origin, lx, ly, rx, ry, lt, rt, bits, pc)
    if rec.near then nearby.sample(rec.near, sharedClock(), pawn, origin) end
    rec.frames = rec.frames + 1
    -- a game closed mid-recording keeps all but the last second
    local now = os.clock()
    if now >= (rec.flushAt or 0) then rec.flushAt = now + 1; rec.file:flush(); rec.trace:flush() end
    if rec.std then updateStandard(pc, pawn, state, os.clock(), lx, ly, rx, ry, lt, rt) end
end

-- ---------------------------------------------------------------- the helper

local pipe = nil
local asked = nil -- os.clock() when the key helper was told to start this one, until it answers
local padIndex = 0 -- the virtual pad's XInput number: with several game copies running, each has its own
local pressUntil = nil -- a pad-press experiment holds the pad until then

local function helperStart()
    if pipe or (asked and os.clock() - asked < HELPER_WAIT) then return true end
    local f = io.open(HELPER, "rb")
    if not f then return false, "no helper at " .. HELPER .. " (dotnet build tools/PadPipe, Install-UE4SS -Probe)" end
    f:close()
    os.remove(READY)
    os.remove(HELD)
    -- Through the key helper: anything started from here opens a terminal window.
    if not (realkeys.start() and realkeys.startPad()) then return false, "the key helper could not start the pad helper; try again" end
    asked = os.clock()
    log("padtake: pad helper started")
    return true
end

local function helperIsReady()
    if pipe then return true end
    local f = asked and io.open(READY, "r")
    if not f then return false end
    local text = f:read("a") or ""
    f:close()
    if text == "" then return false end -- still being written
    asked = nil
    if text:match("^error") then return false, text end
    pipe = io.open(SERVER, "r+")
    if not pipe then return false, "the pad helper does not listen: rebuild it (dotnet build tools/PadPipe -c Release -o build/PadPipe)" end
    log("padtake: pad helper ready (%s)", (text:gsub("%s+$", "")))
    padIndex = tonumber(text:match("index (%d+)")) or 0
    return true
end

local function send(line)
    if not pipe then return false end
    local ok = pcall(function() assert(pipe:write(line, "\n")); assert(pipe:flush()) end)
    if not ok then
        log("padtake: pad helper is gone")
        pcall(function() pipe:close() end)
        pipe = nil
    end
    return ok
end

local NEUTRAL = "p 0 0 0 0 0 0 0"
-- The virtual pad's right stick Y comes back with the opposite sign; the left stick's does not.
local function padLine(row)
    return string.format("p %.4f %.4f %.4f %.4f %.4f %.4f %d", row[2], row[3], row[4], -row[5], row[6], row[7], row[8])
end

-- ---------------------------------------------------------------- playback

local play = nil -- { id, segs, k, phase, t0, i, trace, sent, deadline, done, failed, why, tracePath }

local function readSession(id)
    local f = io.open(string.format("%s\\pad_%s.csv", paths.modDir, id), "r")
    if not f then return nil, "no session pad_" .. id .. ".csv" end
    local segs, seg = {}, nil
    for line in f:lines() do
        local n, level, char, anchor, rest = line:match("^# seg,(%d+),([^,]+),([^,]+),([^,]+),(.*)$")
        if n then
            local v = {}
            for x in rest:gmatch("[^,]+") do v[#v + 1] = tonumber(x) end
            seg = { n = tonumber(n), level = level, char = char, anchor = anchor,
                x = v[1], y = v[2], z = v[3], yaw = v[4], ctrlPitch = v[5], ctrlYaw = v[6],
                state = (v[7] and v[7] >= 0) and v[7] or nil, cut = v[8], gems = (v[9] and v[9] >= 0) and v[9] or nil, rows = {} }
            segs[#segs + 1] = seg
        elseif seg and line:match("^%d") then
            local row = {}
            for x in line:gmatch("[^,]+") do row[#row + 1] = tonumber(x) end
            if #row >= 8 then seg.rows[#seg.rows + 1] = row end
        end
    end
    f:close()
    local kept = {}
    -- Only in-play segments are kept. The conversation or cutscene before each goes with it as `pre`, for its presses.
    local pre = nil
    for _, s in ipairs(segs) do
        if #s.rows > 0 and s.state == 3 then s.pre = pre; pre = nil; kept[#kept + 1] = s
        elseif #s.rows > 0 and s.state == 5 then pre = s end
    end
    if #kept == 0 then return nil, "session " .. id .. " has no rows" end
    return kept
end

-- Listens to this game's own virtual pad: another copy's playback comes in on another number.
local function claimPad(pc)
    if padIndex == 0 then return true end
    return pcall(function()
        local statics = UEHelpers.GetGameplayStatics()
        if statics:GetPlayerControllerID(pc) == padIndex then return end
        statics:SetPlayerControllerID(pc, padIndex)
        log("padtake: this game listens to pad %d", padIndex)
    end)
end

local function setCap(pc, cap)
    require("lib.state").fpsCap = cap
    local kismet = UEHelpers.GetKismetSystemLibrary()
    kismet:ExecuteConsoleCommand(pc, "t.MaxFPS " .. math.floor(cap), pc)
    kismet:ExecuteConsoleCommand(pc, "r.VSync 0", pc)
    log("padtake: t.MaxFPS %d, r.VSync 0", cap)
end

-- Where the recording stood still with the stick let go: { from, to, x, y, z, yaw }.
local REST_MIN = 0.7 -- s
local function addRests(seg)
    seg.rests = {}
    local start = nil
    for i, row in ipairs(seg.track or {}) do
        local a = start and seg.track[start]
        local still = row[5] == 1 and row[7]
        if a and still and math.abs(row[2] - a[2]) + math.abs(row[3] - a[3]) + math.abs(row[4] - a[4]) < 0.1 then
            if row[1] - a[1] >= REST_MIN then
                local last = seg.rests[#seg.rests]
                if not last or last.from ~= a[1] then last = { from = a[1] }; seg.rests[#seg.rests + 1] = last end
                last.to, last.x, last.y, last.z, last.yaw = row[1], row[2], row[3], row[4], row[6]
            end
        else
            start = still and i or nil
        end
    end
end

-- The camera the recording had, per segment: { t, pitch, yaw } from the reference trace (cpitch/cyaw columns).
local function readCamera(id, segs)
    local f = io.open(string.format("%s\\pad_%s_ref.csv", paths.modDir, id), "r")
    if not f then return false end
    local bySeg = {}
    for _, s in ipairs(segs) do bySeg[s.n] = s; s.cam = {} end
    local cols = nil
    for line in f:lines() do
        if not cols and line:match("^seg,") then
            cols = {}
            local i = 0
            for name in line:gmatch("[^,]+") do i = i + 1; cols[name] = i end
        elseif cols and cols.cyaw and line:match("^%d") then
            local v, i = {}, 0
            for x in line:gmatch("[^,]+") do i = i + 1; v[i] = x end
            local s = bySeg[tonumber(v[1])]
            if s then
                s.cam[#s.cam + 1] = { tonumber(v[2]), tonumber(v[cols.cpitch]), tonumber(v[cols.cyaw]) }
                s.last = { x = tonumber(v[cols.x]), y = tonumber(v[cols.y]), z = tonumber(v[cols.z]), yaw = tonumber(v[cols.yaw]) }
                s.track = s.track or {}
                s.track[#s.track + 1] = { tonumber(v[2]), s.last.x, s.last.y, s.last.z, tonumber(v[cols.mode]), s.last.yaw,
                    tonumber(v[cols.lx]) == 0 and tonumber(v[cols.ly]) == 0 }
            end
        end
    end
    f:close()
    for _, s in ipairs(segs) do addRests(s) end
    return cols ~= nil and cols.cyaw ~= nil
end

local function finishPlay(why, failed)
    if not play or play.done then return end
    send(NEUTRAL)
    if play.trace then play.trace:close() end
    nearby.close(play.near)
    play.done, play.failed, play.why = true, failed, why
    skillpoints.release(false)
    -- Left in, the virtual pad stays pad 1 and the one of "PadPipe std" comes up as pad 2, unheard.
    -- The read returns once the helper has unplugged the pad and ended: it writes HELD until then.
    if send("q") then pcall(function() pipe:read("a"); pipe:close() end) end
    pipe, asked = nil, nil
    local f = io.open(HELD, "r")
    if f then
        local times, seconds = (f:read("a") or ""):match("(%d+) ([%d.]+)")
        f:close()
        if times then log("padtake: WARNING: another window was in front %s time(s), %s s of input lost; run it again", times, seconds) end
    end
    log("padtake: playback of %s %s (%s)", play.id, failed and "FAILED" or "done", why)
end

local function place(pawn, pc, seg, origin)
    pcall(function() pawn.CharacterMovement:StopMovementImmediately() end)
    local ok, err = pcall(function()
        pawn:K2_TeleportTo({ X = seg.x + origin.X, Y = seg.y + origin.Y, Z = seg.z }, { Pitch = 0, Yaw = seg.yaw, Roll = 0 })
    end)
    if not ok then return false, "teleport failed: " .. tostring(err) end
    setCamera(pawn, pc, seg)
    return true
end

-- Skip presses: Y (SkipCutscene) and A (advance a text box) in turn; the opening movies miss shorter ones.
local SKIP_HOLD, SKIP_EVERY = 0.3, 0.7
local LEAD_FRAMES = tonumber(os.getenv("PADTAKE_LEAD") or "") or 2
local CAM_LEAD = 1
-- s: a conversation still up this long after the recording's own presses ran out gets the periodic Y/A presses
local PRE_GRACE = 1.0
local ANCHOR_MAX = 50 -- units: a run further off than this is lost, and not pulled back (anchor=<s>)
local END_SNAP = 50 -- units: how far from the recording's end a character is put back for a conversation's talk press
local REST_SETTLE = 0.3 -- s into a rest before its position is compared: a run stops a little later or earlier
local CAM_HOLD = 1.0 -- s: the game holds the camera this long after a conversation or a cutscene
-- s in play before a segment starts; 0, as the recording's segment began on the frame the state changed.
local PLAY_SETTLE = 0
local RESUME_SETTLE = 1.5 -- s: the game ignores the pad about a second after it gives control back
local RESUME_MIN = 2 -- s: left this close to its end, a segment is over
local TRAVEL_AFTER = 12 -- s in play in another level before travel=1 goes to the segment's
local RETRY_WITHIN = 1.5 -- a play segment the game leaves this soon (a cutscene starting) is played again afterwards
local SKIP_BUTTONS = { 32768, 4096 } -- XInput Y, A
-- Gems (item type 1): a run drifts and picks up fewer, so a segment collects real ones up to the recording's count.
local GEM_CLASSES = { "BP_S2_Gem_Red_C", "BP_S2_Gem_Green_C", "BP_S2_Gem_Purple_C", "BP_S2_Gem_Yellow_C", "BP_S2_Gem_Blue_C" }
local GEMS_PER_FRAME = 6
local function collectGems(pawn, seg)
    if not seg.gems or play.gemsDone == seg then return end
    local have = gemCount()
    if not have then return end
    if have >= seg.gems then
        if play.gemsFrom then
            log("padtake: segment %d: collected gems %d -> %d (the recording had %d; %d chest(s) broken for them)", seg.n,
                play.gemsFrom, have, seg.gems, play.chestsBroken or 0)
        end
        play.gemsDone, play.gemsFrom, play.gemList = seg, nil, nil
        return
    end
    if not play.gemList then
        play.gemsFrom, play.gemList = play.gemsFrom or have, {}
        for _, cls in ipairs(GEM_CLASSES) do
            for _, a in ipairs(FindAllOf(cls) or {}) do play.gemList[#play.gemList + 1] = a end
        end
    end
    local loc = pawn:K2_GetActorLocation()
    local moved = 0
    while moved < GEMS_PER_FRAME and #play.gemList > 0 do
        local a = table.remove(play.gemList)
        if a:IsValid() and not a.bHidden then
            pcall(function() a:K2_TeleportTo({ X = loc.X, Y = loc.Y, Z = loc.Z }, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
            moved = moved + 1
        end
    end
    if moved == 0 then
        -- No loose gem left: breaks a few chests, never the head-bash rock (a quest's).
        local now = os.clock()
        if play.gemWaitUntil and now < play.gemWaitUntil then return end
        play.gemsBroken = play.gemsBroken or {}
        local broke = 0
        for _, a in ipairs(FindAllOf("BP_TreasureChest_BASE_C") or {}) do
            if broke >= 3 then break end
            if a:IsValid() and not a.bHidden and not play.gemsBroken[a:GetAddress()] then
                local okc, cls = pcall(function() return a:GetClass():GetFName():ToString() end)
                if okc and not cls:find("Headbash") then
                    play.gemsBroken[a:GetAddress()] = true
                    if pcall(function() a["Treasure Chest - Force Break Now"](a, false) end) then broke = broke + 1 end
                end
            end
        end
        if broke == 0 then
            log("padtake: segment %d: gems %d of %d, and no gem or chest left in the level", seg.n, have, seg.gems)
            play.gemsDone, play.gemList = seg, nil
        else
            play.gemList, play.gemWaitUntil = nil, now + 0.5 -- the dropped gems, found again after they spawn
            play.chestsBroken = (play.chestsBroken or 0) + broke
        end
    end
end

local function charOf(pawn)
    local ok, name = pcall(function() return pawn:GetClass():GetFName():ToString() end)
    return ok and name or "?"
end

-- A rest as place() and setCamera() take a segment's start, with the camera the recording had then.
local function restSpot(seg, at)
    local q, pitch, yaw = seg.rests[at.rest], seg.ctrlPitch, seg.ctrlYaw
    for _, c in ipairs(seg.cam or {}) do
        if c[1] > at.t then break end
        pitch, yaw = c[2], c[3]
    end
    return { x = q.x, y = q.y, z = q.z, yaw = q.yaw, ctrlPitch = pitch, ctrlYaw = yaw }
end

-- at=<s>: the first segment starts that far in, from where the recording was then.
local function startAt(seg, at)
    local row = nil
    for _, q in ipairs(seg.track or {}) do
        if q[1] > at then break end
        row = q
    end
    if not row then return nil end
    local n = 1
    while seg.rests[n] and seg.rests[n].from < at do n = n + 1 end
    table.insert(seg.rests, n, { from = row[1], to = row[1], x = row[2], y = row[3], z = row[4], yaw = row[6] })
    return { rest = n, t = row[1] }
end

local function updatePlay(pc, dt)
    if play.done then return end
    local pawn, level, origin = where(pc)
    if play.phase == "helper" then
        local ready, err = helperIsReady()
        if err then return finishPlay("helper: " .. err, true) end
        if ready then
            send(NEUTRAL)
            play.phase, play.deadline = "wait", os.clock() + LEVEL_WAIT
        elseif os.clock() > play.helperDeadline then
            return finishPlay("the pad helper did not get its virtual pad up", true)
        end
        return
    end
    local claimed, cerr = claimPad(pc)
    if not claimed then return finishPlay("could not listen to pad " .. padIndex .. ": " .. tostring(cerr), true) end
    if play.cap and not play.capSet then
        play.capSet = true
        setCap(pc, play.cap)
    end
    local seg = play.segs[play.k]
    if pawn and level and level == seg.level and play.heldLevel ~= level then
        play.heldLevel = level
        skillpoints.hold(pawn, level)
    end
    if play.phase == "wait" then
        local now = os.clock()
        local state = pawn and gamestate.current(pawn) or nil
        -- travel=1: the way there was missed (a portal run past, or a save that loads another level).
        if play.travel and pawn and state == gamestate.IN_PLAY and level and level ~= seg.level then
            play.wrongSince = play.wrongSince or now
            if now - play.wrongSince > TRAVEL_AFTER and play.travelled ~= seg then
                play.travelled, play.deadline = seg, now + LEVEL_WAIT
                log("padtake: segment %d: still in %s; travelling to %s", seg.n, level, seg.level)
                require("tools.quicksave").travel(pawn, seg.level)
            end
        else
            play.wrongSince = nil
        end
        -- The recorded presses of the conversation before this segment, timed from the moment the game entered it.
        if state == gamestate.CUTSCENE and seg.pre and play.preFor ~= seg then
            play.preFor, play.preT0, play.preI, play.preSent = seg, now, 1, nil
            log("padtake: segment %d: playing the recorded presses of the conversation before it (segment %d, %.1f s)",
                seg.n, seg.pre.n, seg.pre.rows[#seg.pre.rows][1] - seg.pre.rows[1][1])
        end
        local pr = seg.pre and play.preFor == seg and seg.pre.rows or nil
        local preT = pr and (now - play.preT0) or nil
        if pr and state == gamestate.CUTSCENE and preT <= pr[#pr][1] - pr[1][1] + PRE_GRACE then
            local pick = pr[1][1] + preT + LEAD_FRAMES * (dt or 0) + 0.5 * (dt or 0)
            while play.preI < #pr and pr[play.preI + 1][1] <= pick do play.preI = play.preI + 1 end
            local line = padLine(pr[play.preI])
            if line ~= play.preSent then send(line); play.preSent = line end
            play.sentHold, play.skipUp = nil, nil
            play.nextSkip = now + SKIP_EVERY
            return
        end
        local r1 = seg.rows[1]
        local hold = string.format("p %.4f %.4f %.4f %.4f %.4f %.4f 0", r1[2], r1[3], r1[4], -r1[5], r1[6], r1[7])
        if play.skipUp and now >= play.skipUp then send(hold); play.skipUp = nil
        elseif not play.skipUp and play.sentHold ~= hold then send(hold) end
        play.sentHold = not play.skipUp and hold or nil
        if state == gamestate.CUTSCENE and not play.skipUp and now >= (play.nextSkip or 0) then
            play.skipN = (play.skipN or 0) + 1
            send("f")
            send(string.format("p 0 0 0 0 0 0 %d", SKIP_BUTTONS[(play.skipN - 1) % #SKIP_BUTTONS + 1]))
            play.sentHold = nil
            play.skipUp, play.nextSkip = now + SKIP_HOLD, now + SKIP_EVERY
            play.skips = (play.skips or 0) + 1
        end
        -- The game may have handed over to another character already: go on to that character's segment.
        if pawn and state == 3 and level == seg.level and charOf(pawn) ~= seg.char then
            local now_char = charOf(pawn)
            for j = play.k + 1, math.min(#play.segs, play.k + 3) do
                local s2 = play.segs[j]
                if s2.level == level and s2.char == now_char then
                    log("padtake: segment %d (%s) skipped: the game has moved on to %s, segment %d", seg.n, seg.char, now_char, s2.n)
                    play.k, seg = j, s2
                    play.retries, play.deadline = 0, now + LEVEL_WAIT
                    break
                end
            end
        end
        local ok = pawn and level == seg.level and state == 3 and charOf(pawn) == seg.char
            and (seg.anchor == "state" or isReady(pawn))
        if not ok then play.okSince = nil
        elseif not play.okSince then play.okSince = now end
        if play.okSince and now - play.okSince >= PLAY_SETTLE and not play.skipUp then
            local loc = pawn:K2_GetActorLocation()
            local spot = play.resume and restSpot(seg, play.resume) or seg
            local off = math.sqrt((loc.X - origin.X - spot.x) ^ 2 + (loc.Y - origin.Y - spot.y) ^ 2 + (loc.Z - spot.z) ^ 2)
            if play.snap and off > 1 then
                send(NEUTRAL); play.sentHold = nil -- a held stick would walk him off the spot while it settles
                local placed, why = place(pawn, pc, spot, origin)
                if not placed then return finishPlay(why, true) end
            end
            log("padtake: segment %d: %.0f units from the recorded start%s, %d skip press(es) since the last one",
                seg.n, off, play.snap and " (placed there)" or "", play.skips or 0)
            play.skips, play.okSince = 0, nil
            play.phase = (play.snap and off > 1) and "settle" or "go"
            play.settleUntil = now + (play.resume and RESUME_SETTLE or 0.2)
            if play.phase ~= "go" then return end
        elseif now > play.deadline then
            return finishPlay(string.format("segment %d: %s as %s in play was not reached in %d s (in %s as %s, state %s)",
                seg.n, seg.level, seg.char, LEVEL_WAIT, tostring(level), pawn and charOf(pawn) or "-", tostring(state)), true)
        end
        if play.phase == "wait" then return end
    end
    if play.phase == "settle" then
        local pawn0 = pc.Pawn
        if pawn0 and pawn0:IsValid() then setCamera(pawn0, pc, play.resume and restSpot(seg, play.resume) or seg) end
        if os.clock() < play.settleUntil then return end
        play.phase = "go"
    end
    if play.phase == "go" then
        send("f")
        play.restAt = 1
        play.phase, play.t0, play.i, play.address = "play", os.clock(), 1, pawn and pawn:GetAddress()
        play.held = math.tointeger(seg.rows[1][8]) or 0
        -- the recording's own frame time (rows per second), for the half-frame pick below
        play.recDt = #seg.rows > 1 and (seg.rows[#seg.rows][1] - seg.rows[1][1]) / (#seg.rows - 1) or nil
        play.ci = 1
        play.heldCam, play.endPlaced = nil, nil
        if play.resume then
            play.t0, play.restAt = os.clock() - play.resume.t, play.resume.rest
            play.lastAnchor, play.held, play.resume = play.resume.t, nil, nil
        end
        log("padtake: PLAYING segment %d of %s: %s, %d rows", seg.n, play.id, seg.level, #seg.rows)
    end    -- the segment ends when its rows run out, or when the game leaves it (a load, a new pawn)
    local t = os.clock() - play.t0
    local rows = seg.rows
    if pawn and pawn:IsValid() then collectGems(pawn, seg) end
    -- rest=1: where the recording stood still, the character is put on its spot and the drift up to there is logged.
    local rest = play.rest and seg.rests and seg.rests[play.restAt]
    if rest and pawn and pawn:IsValid() and t >= rest.from + REST_SETTLE then
        play.restAt = play.restAt + 1
        if t < rest.to then
            local loc = pawn:K2_GetActorLocation()
            local off = math.sqrt((loc.X - origin.X - rest.x) ^ 2 + (loc.Y - origin.Y - rest.y) ^ 2 + (loc.Z - rest.z) ^ 2)
            if off > 1 then
                pcall(function() pawn.CharacterMovement:StopMovementImmediately() end)
                pcall(function()
                    pawn:K2_TeleportTo({ X = rest.x + origin.X, Y = rest.y + origin.Y, Z = rest.z }, { Pitch = 0, Yaw = rest.yaw, Roll = 0 })
                end)
            end
            log("padtake: segment %d: rest at %.1f s: %.1f units off%s", seg.n, rest.from, off, off > 1 and " (put back)" or "")
        end
    end
    -- anchor=<s>: every that many seconds a walking character is put back on the recorded position, and the drift logged.
    if play.anchor and seg.track and pawn and pawn:IsValid() and t - (play.lastAnchor or 0) >= play.anchor then
        local tr = seg.track
        play.ti = play.ti or 1
        while play.ti < #tr and tr[play.ti + 1][1] <= t do play.ti = play.ti + 1 end
        local a, b = tr[play.ti], tr[math.min(#tr, play.ti + 1)]
        local u = (b[1] > a[1]) and math.max(0, math.min(1, (t - a[1]) / (b[1] - a[1]))) or 0
        local r = { t, a[2] + (b[2] - a[2]) * u, a[3] + (b[3] - a[3]) * u, a[4] + (b[4] - a[4]) * u,
            (a[5] == 1 and b[5] == 1) and 1 or 0 }
        local okm, mode = pcall(function() return pawn.CharacterMovement.MovementMode end)
        if okm and tonumber(mode) == 1 and r[5] == 1 then
            play.lastAnchor = t
            local loc = pawn:K2_GetActorLocation()
            local off = math.sqrt((loc.X - origin.X - r[2]) ^ 2 + (loc.Y - origin.Y - r[3]) ^ 2 + (loc.Z - r[4]) ^ 2)
            if off > 0.5 and off <= ANCHOR_MAX then
                local rot = pawn:K2_GetActorRotation()
                pcall(function() pawn:K2_TeleportTo({ X = r[2] + origin.X, Y = r[3] + origin.Y, Z = r[4] }, rot) end)
                play.anchors = (play.anchors or 0) + 1
                play.anchorMax = math.max(play.anchorMax or 0, off)
                play.anchorSum = (play.anchorSum or 0) + off
            elseif off > ANCHOR_MAX then
                play.anchorLost = play.anchorLost or t
            end
        end
    end
    local left = not pawn or pawn:GetAddress() ~= play.address or level ~= seg.level
        or (seg.state ~= nil and gamestate.current(pawn) ~= seg.state)
    if left and t < RETRY_WITHIN and (play.retries or 0) < 3 then
        send(NEUTRAL); play.sent = nil
        play.retries = (play.retries or 0) + 1
        log("padtake: segment %d: the game left it %.1f s in; waiting to play it again", seg.n, t)
        play.phase, play.deadline = "wait", os.clock() + LEVEL_WAIT
        return
    end
    -- rest=1: something came at another time than in the recording (a dragon, a hit): go on from its next rest.
    if left and play.rest and level == seg.level and t < rows[#rows][1] - RESUME_MIN then
        local nextRest = nil
        for i, q in ipairs(seg.rests or {}) do if q.to > t + REST_SETTLE and not nextRest then nextRest = i end end
        if nextRest then
            local q = seg.rests[nextRest]
            send(NEUTRAL); play.sent = nil
            play.resume = { rest = nextRest, t = math.max(q.from, math.min(t, q.to)) }
            log("padtake: segment %d: the game left it at %.1f s (state %s); going on from the rest at %.1f s", seg.n, t,
                tostring(gamestate.current(pawn)), q.from)
            play.phase, play.deadline = "wait", os.clock() + LEVEL_WAIT
            return
        end
    end
    -- Out of the NPC's reach the talk press (Y) opens free look and locks the character, so he is put in reach first.
    local nextSeg = play.segs[play.k + 1]
    if not play.endPlaced and nextSeg and nextSeg.pre and seg.last and pawn and pawn:IsValid()
        and t >= rows[#rows][1] - (LEAD_FRAMES + 1) * (dt or 0) then
        play.endPlaced = true
        local loc = pawn:K2_GetActorLocation()
        local off = math.sqrt((loc.X - origin.X - seg.last.x) ^ 2 + (loc.Y - origin.Y - seg.last.y) ^ 2 + (loc.Z - seg.last.z) ^ 2)
        if off > 1 and off <= END_SNAP then
            pcall(function()
                pawn:K2_TeleportTo({ X = seg.last.x + origin.X, Y = seg.last.y + origin.Y, Z = seg.last.z },
                    { Pitch = 0, Yaw = seg.last.yaw, Roll = 0 })
            end)
        end
        log("padtake: segment %d: %.1f units from where the recording ended before its conversation%s", seg.n, off,
            (off > 1 and off <= END_SNAP) and " (put there)" or "")
    end
    if left or t > rows[#rows][1] + LEAD_FRAMES * (dt or 0) then
        send(NEUTRAL); play.sent = nil; play.retries = 0
        play.lastAddress = play.address
        log("padtake: segment %d ended at %.1f of %.1f s (%s)", seg.n, t, rows[#rows][1], left and "the game left it" or "end of its rows")
        if play.anchor then
            log("padtake: segment %d: %d anchor(s), mean %.1f, largest %.1f units%s", seg.n, play.anchors or 0,
                (play.anchorSum or 0) / math.max(1, play.anchors or 0), play.anchorMax or 0,
                play.anchorLost and string.format("; lost (over %d units) from %.1f s", ANCHOR_MAX, play.anchorLost) or "")
        end
        play.anchors, play.anchorMax, play.anchorSum, play.anchorLost, play.lastAnchor, play.ti = nil, nil, nil, nil, nil, nil
        if play.k >= #play.segs then return finishPlay(string.format("end of the session, %d segment(s)", #play.segs), false) end
        play.k, play.phase, play.deadline = play.k + 1, "wait", os.clock() + LEVEL_WAIT
        if left then play.lastAddress = nil end -- the next segment's pawn is a new one anyway
        return
    end
    -- The pipe, the virtual pad and the next XInput poll take LEAD_FRAMES frames.
    local target = t + LEAD_FRAMES * (dt or 0)
    local pick = target + 0.5 * (play.recDt or dt or 0)
    while play.i < #rows and rows[play.i + 1][1] <= pick do play.i = play.i + 1 end
    local row = rows[play.i]
    if play.i == 1 then play.held = row[8] end
    if play.held and play.held ~= 0 then
        play.held = play.held & math.tointeger(row[8])
        row = { row[1], row[2], row[3], row[4], row[5], row[6], row[7], math.tointeger(row[8]) & ~play.held }
    end
    -- With cam=0: after a conversation or a cutscene the game holds the camera where it likes, whatever the stick does.
    if play.hold and not play.camera and seg.anchor == "state" and t < CAM_HOLD and seg.cam and #seg.cam > 0 then
        play.ci = play.ci or 1
        local camT = t + CAM_LEAD * (dt or 0)
        while play.ci < #seg.cam and seg.cam[play.ci + 1][1] <= camT do play.ci = play.ci + 1 end
        local c = seg.cam[play.ci]
        local ok, rot = pcall(function() return pc:GetControlRotation() end)
        if ok and rot and math.abs((rot.Yaw - c[3] + 180) % 360 - 180) > 1 then
            if not play.heldCam then
                log("padtake: segment %d: camera %.1f deg from the recording's %.2f s in; set to it through the hold",
                    seg.n, (rot.Yaw - c[3] + 180) % 360 - 180, t)
                play.heldCam = true
            end
            setCamera(pawn, pc, { ctrlPitch = c[2], ctrlYaw = c[3] })
        end
    end
    if play.camera and seg.cam and #seg.cam > 0 then
        -- cam=0 plays the recorded right stick instead. Conversations snap the camera at times a replay does not repeat.
        local cam = seg.cam
        play.ci = play.ci or 1
        -- SetControlRotation acts at once, unlike a pad row.
        local camT = t + CAM_LEAD * (dt or 0)
        while play.ci < #cam and cam[play.ci + 1][1] <= camT do play.ci = play.ci + 1 end
        local c = cam[play.ci]
        pcall(function() pc:SetControlRotation({ Pitch = c[2], Yaw = c[3], Roll = 0 }) end)
        row = { row[1], row[2], row[3], 0, 0, row[6], row[7], row[8] }
    end
    local line = padLine(row)
    if line ~= play.sent and not pressUntil then send(line); play.sent = line end
    if play.trace and pawn then
        local lx, ly, rx, ry, lt, rt, bits = readPad(pc)
        traceRow(play.trace, seg.n, t, pawn, origin, lx, ly, rx, ry, lt, rt, bits, pc)
        if play.near then nearby.sample(play.near, sharedClock(), pawn, origin) end
    end
end

local function startPlay(id, opts)
    opts = opts or {}
    local segs, err = readSession(id)
    if not segs then return nil, err end
    local from, to = tonumber(opts.from), tonumber(opts.to)
    if from or to then
        local cut = {}
        for _, s in ipairs(segs) do if s.n >= (from or 0) and s.n <= (to or math.huge) then cut[#cut + 1] = s end end
        if #cut == 0 then return nil, "no segments in that range" end
        segs = cut
    end
    if opts.gems then
        for n, g in tostring(opts.gems):gmatch("(%d+):(%d+)") do
            for _, s in ipairs(segs) do if s.n == tonumber(n) then s.gems = math.max(s.gems or 0, tonumber(g)) end end
        end
    end
    local ok, herr = helperStart()
    if not ok then return nil, herr end
    local path = string.format("%s\\pad_%s_run%d_%s.csv", paths.modDir, id, tonumber(opts.cap) or require("lib.state").fpsCap or 0, stamp())
    play = { id = id, segs = segs, k = 1, phase = "helper", helperDeadline = os.clock() + HELPER_WAIT,
        trace = io.open(path, "w"), tracePath = path, snap = opts.snap ~= "0" and opts.snap ~= false,
        anchor = tonumber(opts.anchor), camera = opts.cam ~= "0", camLoaded = readCamera(id, segs), hold = opts.hold ~= "0",
        rest = opts.rest == "1", travel = opts.travel == "1", cap = tonumber(opts.cap) }
    if opts.near == "1" then
        calibrateClock() -- the positions are matched to the trace on utc
        play.near = nearby.open((path:gsub("%.csv$", "_near.csv")))
    end
    if tonumber(opts.at) then play.resume = startAt(segs[1], tonumber(opts.at)) end
    if play.trace then play.trace:write(TRACE_HEADER) end
    log("padtake: playback of %s armed: %d segment(s), first %s", id, #segs, segs[1].level)
    return segs
end

-- ---------------------------------------------------------------- per frame

local checkedGo = false
local lastClock = nil

local function startRecord(pawn, std, arm)
    local s, err = openSession(pawn and levels.current(pawn) or nil)
    if not s then return nil, err end
    rec = s
    rec.std = std
    -- arm: wait for the next level arrival; else start a segment here, which a replay teleports to
    if not arm then rec.nextAnchor = "here" end
    recordflag.set("pad session " .. rec.id)
    return rec
end

-- Home records pad sessions instead of level takes while a hand session asks for it (pad-record home=1).
local homeOwned, homePressed = false, false
function padtake.ownsHome() return homeOwned end
function padtake.pressHome() homePressed = true end
local function toggleByHome()
    homePressed = false
    if rec then return stopRecord("Home") end
    if play and not play.done then return end
    local pc = controller.get()
    local pawn = pc:IsValid() and pc.Pawn or nil
    if not (pawn and pawn:IsValid()) then return log("padtake: Home: no character to record") end
    local s, err = startRecord(pawn, true)
    log("padtake: Home: %s", s and "recording " .. s.id or err)
end

-- Every frame the probe runs, before its pause and pawn checks (main.lua sample()).
function padtake.tick()
    hookCuts()
    if pressUntil and os.clock() >= pressUntil then
        pressUntil = nil
        send(NEUTRAL)
        if play then play.sent = nil end
    end
    local now = os.clock()
    local dt = lastClock and now - lastClock or 0
    lastClock = now
    if not checkedGo then
        checkedGo = true
        local f = io.open(SESSION_GO, "r")
        if f then
            local std = (f:read("a") or ""):find("std=1", 1, true) ~= nil
            f:close(); os.remove(SESSION_GO)
            local s, err = openSession("S")
            if s then rec = s; rec.std = std; log("padtake: session %s armed from startup (padsession.go)", rec.id)
            else log("padtake: %s", err) end
        end
        f = io.open(REPLAY_GO, "r")
        if f then
            -- "<id> [snap=0] [from=N] [to=M]"
            local line = f:read("l") or ""
            f:close(); os.remove(REPLAY_GO)
            local id, opts = nil, {}
            for tok in line:gmatch("%S+") do
                local k, v = tok:match("^(%w+)=(.*)$")
                if k then opts[k] = v elseif not id then id = tok end
            end
            id = id and id:gsub("^\239\187\191", "") or ""
            local segs, err = startPlay(id, opts)
            if not segs then log("padtake: padreplay.go: %s", err) end
        end
    end
    if homePressed then toggleByHome() end
    if not (rec or (play and not play.done)) then return end
    local pc = controller.get()
    if not pc:IsValid() then return end
    if rec then updateRecord(pc) end
    if play then updatePlay(pc, dt) end
end

function padtake.recording() return rec ~= nil end
function padtake.lastSaved() return lastSaved and lastSaved.id or "none" end
function padtake.playing() return play ~= nil and not play.done end

-- ---------------------------------------------------------------- commands

cmd.register("pad-record", function(ctx, args)
    local want = args[1]
    if args.home then
        homeOwned = args.home == "1"
        return "ok", homeOwned and "Home records pad sessions" or "Home records level takes"
    elseif want == "start" then
        if rec then return "ok", "already recording " .. rec.id end
        calibrateClock()
        local s, err = startRecord(ctx.pawn, args.std == "1", args.arm)
        if not s then return "error", err end
        if args.near == "1" then rec.near = nearby.open(string.format("%s\\pad_%s_near.csv", paths.modDir, rec.id)) end
        return "ok", "recording " .. rec.id .. (args.arm and " (from the next level arrival)" or "")
    elseif want == "stop" then
        if not rec then return "ok", "not recording" end
        stopRecord("stopped by command")
        return "ok", string.format("take=%s frames=%d seconds=%.1f segments=%d", lastSaved.id, lastSaved.frames, lastSaved.seconds, lastSaved.segments)
            .. (lastSaved.std and string.format(" standard: %d frame(s) off it, %d camera stop(s)", lastSaved.loose, lastSaved.snaps) or "")
    end
    return "error", "pad-record start [arm=1]|stop|home=1|home=0"
end, { help = "pad-record start [arm=1] [std=1]|stop - record the gamepad every frame (any character, paused or not), one segment per level arrival" })

cmd.register("pad-replay", function(_, args)
    if rec then return "error", "a pad session is being recorded" end
    if play and not play.done then return "error", "a pad playback is running (pad-abort)" end
    local id = args.take or args[1]
    if not id then return "error", "pad-replay <id>" end
    local segs, err = startPlay(id, args)
    if not segs then return "error", err end
    return "started", string.format("playing %s (%d segment(s), first %s)", id, #segs, segs[1].level), function()
        if play and play.done then
            if play.failed then return "error", play.why end
            return "done", string.format("%s; trace %s", play.why, play.tracePath or "-")
        end
    end, 3600
end, { help = "pad-replay <id> - play a pad session through the virtual pad, each segment once its level is ready" })

-- pad-press <buttons> [hold=s] [lx= ly= rx= ry= lt= rt=]: one press on the virtual pad, released after hold (0.2 s).
cmd.register("pad-press", function(_, args)
    local ok, err = helperStart()
    if not ok then return "error", err end
    local ready, rerr = helperIsReady()
    if not ready then return "error", rerr or "the pad helper is not ready yet; ask again" end
    local function n(k) return tonumber(args[k] or 0) or 0 end
    send("f")
    send(string.format("p %.4f %.4f %.4f %.4f %.4f %.4f %d", n("lx"), n("ly"), n("rx"), n("ry"), n("lt"), n("rt"), tonumber(args[1] or 0) or 0))
    pressUntil = os.clock() + (tonumber(args.hold or 0.2) or 0.2)
    if play then play.sent = nil end
    return "ok", string.format("pressed %s for %.2f s", tostring(args[1]), pressUntil - os.clock())
end)

cmd.register("pad-abort", function()
    if not (play and not play.done) then return "ok", "nothing playing" end
    finishPlay("aborted", true)
    return "ok", "aborted"
end, { help = "pad-abort - stop a pad playback" })

cmd.register("pad-takes", function(_, args)
    local level = args[1] or ""
    local out = {}
    local p = io.popen(string.format('dir /b /o:d "%s\\pad_%s*.csv" 2>nul', paths.modDir, level))
    if p then
        for name in p:lines() do
            local id = name:match("^pad_([%w]+_%d+_%d+)%.csv$")
            if id then out[#out + 1] = id end
        end
        p:close()
    end
    return "ok", #out > 0 and table.concat(out, " ") or "none"
end, { help = "pad-takes [level] - pad session ids, oldest first" })

return padtake
