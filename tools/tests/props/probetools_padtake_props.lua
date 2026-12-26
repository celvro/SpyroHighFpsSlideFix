-- tools/padtake.lua: docs/pad-replay.md, docs/pad-standard.md. Sessions are recorded from a modelled pad and game, then played back.
local H = require("harness")
local M = require("probetools_model")
local PAD = "probe:tools/padtake.lua"
local PIPE_LAG = 2 -- frames from a line sent to the game reading it
local STICK_DEAD_ZONE = 0.25
local Y_BUTTON, A_BUTTON = 0x8000, 0x1000
local ID = "LS102_20000101_000000"
local AXES = { "Gamepad_LeftX", "Gamepad_LeftY", "Gamepad_RightX", "Gamepad_RightY", "Gamepad_LeftTriggerAxis", "Gamepad_RightTriggerAxis" }
local BUTTONS = { Gamepad_FaceButton_Top = Y_BUTTON, Gamepad_FaceButton_Bottom = A_BUTTON }
local CENTRED = { 0, 0, 0, 0, 0, 0, 0 }

local function afterDeadZone(v)
    local size = math.max(0, (math.abs(v) - STICK_DEAD_ZONE) / (1 - STICK_DEAD_ZONE))
    return v < 0 and -size or size
end

-- p.frame(dt, pad) is one engine frame and the tick after it. `pad` is the player's raw pad, nil while the virtual one plays.
-- p.read is what the game read from the pad: { lx, ly, rx, ry, lt, rt, bits }.
local function probe(w)
    M.files(w)
    local p = { state = 3, commands = {}, sent = {}, n = 0, read = CENTRED, teleports = {}, plugged = false, origin = { X = 1000, Y = 2000, Z = 0 } }
    w.files["D:\\PadPipe\\PadPipe.exe"] = "x"
    -- The pad helper: started through the key helper, spoken to on its own pipe; it ends after a "q", which a read waits for.
    w.env.io.popen = function() error("a terminal window opened") end
    w.stubs["lib.realkeys"] = { pipeName = function() return "PAD" end, start = function() return true end,
        startPad = function() p.plugged, w.files["D:\\padpipe.ready"] = true, p.ready or "ready" return true end }
    local open = w.env.io.open
    w.env.io.open = function(path, mode)
        if path ~= "PAD" then return open(path, mode) end
        if p.old then return nil end
        return { write = function(_, line) p.sent[#p.sent + 1] = { at = p.n, line = line } return true end,
            flush = function() return true end, close = function() end,
            read = function()
                assert(p.sent[#p.sent].line == "q", "waits for a helper that was not told to quit")
                p.plugged, w.files["D:\\padpipe.ready.held"] = false, p.held
                return ""
            end }
    end
    w.env.FName = function(name) return name end
    w.env.RegisterHook = function() end
    w.env.FindFirstOf = function() return nil end
    w.env.FindAllOf = function() return {} end
    local pos, follow, pc, pawn = { X = 1500, Y = 2500, Z = 10 }, { yaw = 40 }, { pitch = -12, yaw = 40 }, {}
    p.pos, p.follow, p.pc, p.pawn = pos, follow, pc, pawn
    local function valid() return true end
    follow.IsValid, pc.IsValid, pawn.IsValid = valid, valid, valid
    function follow:SetCameraPitchYaw(_, yaw) self.yaw = yaw end
    function pc:GetControlRotation() return { Pitch = self.pitch, Yaw = self.yaw, Roll = 0 } end
    function pc:SetControlRotation(r) self.pitch, self.yaw = r.Pitch, r.Yaw end
    function pc:GetInputAnalogKeyState(key)
        for i, name in ipairs(AXES) do if name == key.KeyName then return p.read[i] end end
    end
    function pc:IsInputKeyDown(key) return p.read[7] & (BUTTONS[key.KeyName] or 0) ~= 0 end
    pc.Pawn, pawn.FollowCamera = pawn, follow
    pawn.CharacterMovement = { Velocity = { X = 0, Y = 0, Z = 0 }, MovementMode = 1, StopMovementImmediately = function() end }
    function pawn:GetAddress() return 7 end
    function pawn:GetClass() return { GetFName = function() return { ToString = function() return "Spyro_C" end } end } end
    function pawn:K2_GetActorLocation() return { X = pos.X, Y = pos.Y, Z = pos.Z } end
    function pawn:K2_GetActorRotation() return { Pitch = 0, Yaw = 0, Roll = 0 } end
    function pawn:K2_TeleportTo(to)
        p.teleports[#p.teleports + 1] = to
        pos.X, pos.Y, pos.Z = to.X, to.Y, to.Z
    end
    w.stubs["lib.levels"] = { current = function() return "LS102", p.origin end, pending = function() return 0 end }
    w.stubs["lib.controller"] = { get = function() return pc end }
    w.stubs["lib.cmd"] = { register = function(name, run) p.commands[name] = run end }
    w.stubs["lib.gamestate"] = { IN_PLAY = 3, CUTSCENE = 5, current = function() return p.state end }
    w.stubs["lib.state"] = {}
    w.stubs.UEHelpers = {
        GetGameplayStatics = function()
            return { GetPlayerControllerID = function() return p.listensTo or 0 end,
                SetPlayerControllerID = function(_, _, id) p.listensTo = id end }
        end,
    }
    p.padtake = w.require("tools.padtake")

    local function virtualPad()
        local pad
        for _, s in ipairs(p.sent) do
            if s.at <= p.n - PIPE_LAG and s.line:sub(1, 1) == "p" then pad = s.line end
        end
        local v = {}
        for x in (pad or "p 0 0 0 0 0 0 0"):gmatch("[-%d.]+") do v[#v + 1] = tonumber(x) end
        v[4] = -v[4]
        return v
    end
    function p.frame(dt, pad)
        p.n, w.clock = p.n + 1, w.clock + dt
        pad = pad or virtualPad()
        p.read = { pad[5], pad[6], pad[5], pad[6], pad[5], pad[6], math.tointeger(pad[7]) }
        for i = 1, 4 do p.read[i] = afterDeadZone(pad[i]) end
        pc.yaw = follow.yaw
        if p.before then p.before(dt) end
        p.padtake.tick()
        return p.read
    end
    function p.record(args, frames)
        p.commands["pad-record"]({ pawn = pawn }, args)
        for i, f in ipairs(frames) do
            p.state = f.state or 3
            if f.turn then follow.yaw = follow.yaw + f.turn end
            p.frame(f.dt, f.pad)
        end
        p.commands["pad-record"]({}, { "stop" })
    end
    function p.play(args)
        args.take = ID
        local status, text = p.commands["pad-replay"]({}, args)
        assert(status == "started", text)
    end
    function p.logged(text)
        local n = 0
        for _, line in ipairs(w.logs) do if line:find(text, 1, true) then n = n + 1 end end
        return n
    end
    function p.untilPlaying(dt)
        local before = p.logged("PLAYING")
        for _ = 1, 400 do
            p.frame(dt)
            if p.logged("PLAYING") > before then return end
        end
        error("the playback never played: " .. w.logs[#w.logs])
    end
    return p
end

local function sameRead(got, want, i)
    for k = 1, 6 do H.near(got[k], want[k], 5e-4, "axis " .. k .. " on frame " .. i) end
    assert(got[7] == want[7], string.format("buttons on frame %d: %x, expected %x", i, got[7], want[7]))
end

local function script(r, fps, count, pad, noise)
    local frames, dts = {}, M.frames(r, fps, count, noise or 0.06)
    for i = 1, count do frames[i] = { dt = dts[i], pad = pad(i) } end
    return frames
end

H.property {
    name = "a playback gives the game the recorded pad on every frame, the last one's press included",
    world = "probe", cases = 30,
    gen = function(r) return { fps = r:pick { 30, 60 }, seed = r:int(1, 1e6) } end,
    check = function(w, c)
        local p, r = probe(w), H.rng(c.seed)
        local frames = script(r, c.fps, 60, function(i)
            local function axis(low) return r:bool(0.3) and 0 or r:float(low, 1) end
            return { axis(-1), axis(-1), axis(-1), axis(-1), axis(0), axis(0), i == 60 and Y_BUTTON or i > 4 and r:pick { 0, A_BUTTON } or 0 }
        end)
        p.record({ "start" }, frames)
        p.play { cam = "0", hold = "0" }
        p.untilPlaying(1 / c.fps)
        local dts = M.frames(r, c.fps, 60, 0.06)
        for i = 2, 60 do
            local read = p.frame(dts[i])
            if i > PIPE_LAG then
                local want = { table.unpack(frames[i].pad) }
                for k = 1, 4 do want[k] = afterDeadZone(want[k]) end
                sameRead(read, want, i)
            end
        end
    end,
    breaks = {
        { file = PAD, old = "local target = t + LEAD_FRAMES * (dt or 0)", new = "local target = t" },
        { file = PAD, old = "local pick = target + 0.5 * (play.recDt or dt or 0)", new = "local pick = target" },
        { file = PAD, old = "row[4], -row[5], row[6]", new = "row[4], row[5], row[6]" },
        { file = PAD, old = "math.abs(v) * (1 - DEAD_ZONE) + DEAD_ZONE", new = "math.abs(v)" },
        { file = PAD, old = "if left or t > rows[#rows][1] + LEAD_FRAMES * (dt or 0) then", new = "if left or t + LEAD_FRAMES * (dt or 0) > rows[#rows][1] then" },
    },
}

H.property {
    name = "sticks held as a segment begins are held while it is waited for; a button already down is no fresh press",
    world = "probe", cases = 20,
    gen = function(r) return { ry = r:float(0.4, 1), release = r:int(4, 20), again = r:int(25, 35) } end,
    check = function(w, c)
        local p = probe(w)
        p.record({ "start" }, script(H.rng(1), 30, 60, function(i)
            return { 0, 1, 0, c.ry, 0, 0, (i < c.release or i >= c.again) and Y_BUTTON or 0 }
        end, 0))
        p.play { cam = "0", hold = "0" }
        p.state = 4
        for _ = 1, 10 do p.frame(1 / 30) end
        H.near(p.read[2], 1, 5e-4, "left stick while waiting")
        H.near(p.read[4], afterDeadZone(c.ry), 5e-4, "right stick while waiting")
        p.state = 3
        p.untilPlaying(1 / 30)
        for i = 2, 55 do
            local read = p.frame(1 / 30)
            if i < c.again - 1 then assert(read[7] == 0, "pressed on frame " .. i) end
            if i > c.again + 1 then assert(read[7] == Y_BUTTON, "not pressed on frame " .. i) end
        end
    end,
    breaks = {
        { file = PAD, old = "math.tointeger(row[8]) & ~play.held }", new = "math.tointeger(row[8]) }" },
        { file = PAD, old = "r1[4], -r1[5], r1[6]", new = "r1[4], r1[5], r1[6]" },
    },
}

H.property {
    name = "the recorded camera is set for the frame about to run, and the right stick stays out of it",
    world = "probe", cases = 20,
    gen = function(r) return { fps = r:pick { 30, 60 }, seed = r:int(1, 1e6) } end,
    check = function(w, c)
        local p, r = probe(w), H.rng(c.seed)
        local frames, yaw, yaws = script(r, c.fps, 60, function() return { 0, 1, 1, 1, 0, 0, 0 } end, 0), 40, {}
        for i, f in ipairs(frames) do
            f.turn = r:float(1, 3)
            yaw = yaw + f.turn
            yaws[i] = yaw
        end
        p.record({ "start" }, frames)
        p.play {}
        p.untilPlaying(1 / c.fps)
        for i = 2, 57 do
            local read = p.frame(1 / c.fps)
            assert(p.pc.yaw > yaws[i] - 0.01 and p.pc.yaw < yaws[i + 1] + 0.01, "camera of another frame after frame " .. i)
            if i > 4 then assert(read[3] == 0 and read[4] == 0, "right stick on frame " .. i) end
        end
    end,
    breaks = {
        { file = PAD, old = "local CAM_LEAD = 1", new = "local CAM_LEAD = LEAD_FRAMES" },
        { file = PAD, old = "row = { row[1], row[2], row[3], 0, 0, row[6], row[7], row[8] }", new = "" },
    },
}

H.property {
    name = "a segment reached from elsewhere starts on the recorded spot with the recorded camera",
    world = "probe", cases = 20,
    gen = function(r) return { off = r:float(5, 5000), yaw = r:float(-170, 170), old = r:bool(), from = r:int(-4, 4) * 1e5, to = r:int(-4, 4) * 1e5 } end,
    check = function(w, c)
        local p = probe(w)
        p.pos.Z = 10 + c.from
        if not c.old then p.origin.Z = c.from end -- an older recording: world heights in the file
        p.record({ "start" }, script(H.rng(1), 30, 60, function() return CENTRED end, 0))
        p.pos.X, p.pos.Z, p.follow.yaw, p.origin = 5500 + c.off, 10 + c.to, c.yaw, { X = 5000, Y = 2000, Z = c.to }
        p.play { cam = "0", hold = "0" }
        p.untilPlaying(1 / 30)
        p.frame(1 / 30)
        H.near(p.pos.X, 5500, 0.01, "X")
        H.near(p.pos.Z, 10 + c.to, 0.01, "height")
        H.near(p.pc.yaw, 40, 0.01, "camera")
    end,
    breaks = { { file = PAD, old = "Z = seg.z + origin.Z", new = "Z = seg.z" }, { file = PAD, old = "z = heightInLevel(v[3])", new = "z = v[3]" },
        { file = PAD, old = "if cam and cam:IsValid() then cam:SetCameraPitchYaw", new = "if false then cam:SetCameraPitchYaw" } },
}

H.property {
    name = "an anchor leaves a run on the recorded path alone, pulls back a drifted one and gives up a lost one",
    world = "probe", cases = 30,
    gen = function(r) return { fps = r:int(100, 320), off = r:pick { 0, 0, 5, 30, 80 }, speed = r:float(150, 450) } end,
    check = function(w, c)
        local p = probe(w)
        local time, off = 0, 0
        p.before = function(dt)
            time = time + dt
            p.pos.X = 1500 + c.speed * time + off
        end
        local frames = script(H.rng(1), 30, 60, function() return CENTRED end, 0)
        time = -1 / 30
        p.record({ "start" }, frames)
        p.before, p.pos.X = nil, 1500
        p.play { anchor = "0.5" }
        p.untilPlaying(1 / c.fps)
        time, off = 0, c.off
        local placed
        p.before = function(dt)
            if #p.teleports > 0 then placed = placed or off; off = p.teleports[#p.teleports].X - 1500 - c.speed * time; p.teleports = {} end
            time = time + dt
            p.pos.X = 1500 + c.speed * time + off
        end
        for _ = 1, c.fps * 1.5 do p.frame(1 / c.fps) end
        if c.off == 0 or c.off == 80 then assert(not placed, "pulled back from " .. tostring(placed))
        else H.near(off, 0, 1, "drift after the anchor") end
    end,
    breaks = {
        { file = PAD, old = "local u = (b[1] > a[1]) and", new = "local u = false and" },
        { file = PAD, old = "if off > 0.5 and off <= ANCHOR_MAX then", new = "if off > 0.5 then" },
        { file = PAD, old = "if off > 0.5 and off <= ANCHOR_MAX then", new = "if false then" },
    },
}

-- Play until a talk press, a conversation pressed through, then play again.
local function talk(presses)
    return script(H.rng(1), 30, 130, function(i)
        return { 0, 0, 0, 0, 0, 0, i == 60 and Y_BUTTON or i > 60 and i <= 100 and presses[i - 60] or 0 }
    end, 0)
end

H.property {
    name = "a conversation is started from where the recording stood and answered with its presses at their times",
    world = "probe", cases = 30,
    gen = function(r) return { off = r:pick { 0, 8, 40, 90 }, seed = r:int(1, 1e6) } end,
    check = function(w, c)
        local p, r, presses = probe(w), H.rng(c.seed), {}
        for i = 1, 40 do presses[i] = i > 3 and i < 38 and (i // 5 % 2 == 0) and r:pick { A_BUTTON, Y_BUTTON } or 0 end
        local frames = talk(presses)
        for i = 61, 100 do frames[i].state = 5 end
        p.record({ "start" }, frames)
        p.state = 3
        p.play { snap = "0" }
        p.pos.X = 1500 + c.off
        p.untilPlaying(1 / 30)
        for i = 2, 100 do
            if i > 60 then p.state = 5 end
            local read = p.frame(1 / 30)
            if i == 60 then
                assert(read[7] == Y_BUTTON, "no talk press")
                H.near(p.pos.X - 1500, c.off > 50 and c.off or 0, 1, "distance from the recorded end")
            elseif i > 62 then -- within a frame: the playback sees the conversation a frame after it began
                assert(read[7] == presses[i - 60] or read[7] == presses[i - 61], "press on frame " .. i - 60 .. " of the conversation")
            end
        end
    end,
    breaks = {
        { file = PAD, old = "t >= rows[#rows][1] - (LEAD_FRAMES + 1) * (dt or 0)", new = "t >= rows[#rows][1] + LEAD_FRAMES * (dt or 0)" },
        { file = PAD, old = "if off > 1 and off <= END_SNAP then\n", new = "if off > 1 then\n" },
        { file = PAD, old = "local pick = pr[1][1] + preT + LEAD_FRAMES * (dt or 0)", new = "local pick = pr[1][1] + preT" },
    },
}

H.property {
    name = "a segment a cutscene cuts short at its start is played again after it",
    world = "probe", cases = 10,
    gen = function(r) return { after = r:int(5, 35) } end,
    check = function(w, c)
        local p = probe(w)
        p.record({ "start" }, script(H.rng(1), 30, 60, function() return { 0, 1, 0, 0, 0, 0, 0 } end, 0))
        p.play {}
        p.untilPlaying(1 / 30)
        for _ = 1, c.after do p.frame(1 / 30) end
        p.state = 5
        for _ = 1, 20 do p.frame(1 / 30) end
        p.state = 3
        p.untilPlaying(1 / 30)
        for _ = 1, 70 do p.frame(1 / 30) end
        assert(p.logged("done (end of the session") == 1, "not played to its end")
    end,
    breaks = { { file = PAD, old = "local RETRY_WITHIN = 1.5", new = "local RETRY_WITHIN = 0" } },
}

H.property {
    name = "however a playback ends, the pad is centred and then unplugged",
    world = "probe",
    gen = function(r) return { abort = r:bool(), at = r:int(1, 40) } end,
    check = function(w, c)
        local p = probe(w)
        p.record({ "start" }, script(H.rng(1), 30, 60, function() return { 1, 1, 0, 0, 0, 0, A_BUTTON } end, 0))
        p.play {}
        p.untilPlaying(1 / 30)
        for _ = 1, c.abort and c.at or 70 do p.frame(1 / 30) end
        if c.abort then p.commands["pad-abort"]() end
        assert(p.sent[#p.sent].line == "q" and not p.plugged, "the pad is still plugged in")
        assert(p.sent[#p.sent - 1].line == "p 0 0 0 0 0 0 0", "the pad was left on " .. p.sent[#p.sent - 1].line)
    end,
    breaks = {
        { file = PAD, old = 'if send("q") then', new = "if false then" },
        { file = PAD, old = 'pipe:read("a"); pipe:close()', new = "pipe:close()" },
        { file = PAD, old = "send(NEUTRAL)\n    if play.trace then play.trace:close() end", new = "if play.trace then play.trace:close() end" },
    },
}

H.property {
    name = "a pad helper that cannot be reached gives the reason, and the next try starts it again",
    world = "probe", cases = 4,
    gen = function(r) return { old = r:bool() } end,
    check = function(w, c)
        local p = probe(w)
        p.old, p.ready = c.old, not c.old and "error no driver" or nil
        local state, why = p.commands["pad-press"]({}, { "4096" })
        assert(state == "error" and why:find(c.old and "rebuild it" or "error no driver", 1, true), "the reason is missing: " .. tostring(why))
        p.old, p.ready = false, nil
        state, why = p.commands["pad-press"]({}, { "4096" })
        assert(state == "ok", why)
    end,
    breaks = { { file = PAD, old = "    asked = nil\n    if text:match", new = "    if text:match" },
        { file = PAD, old = "    if not pipe then return false, \"the pad helper does not listen", new = "    if false then return false, \"the pad helper does not listen" } },
}

H.property {
    name = "a standard recording's camera rests on a 5 degree heading once it has stopped coasting, its pitch untouched",
    world = "probe", cases = 40,
    gen = function(r) return { fps = r:pick { 30, 60, 120 }, yaw = r:float(-180, 180), spin = r:float(-200, 200), decay = r:float(2, 6) } end,
    check = function(w, c)
        local p, spin = probe(w), c.spin
        p.follow.yaw = c.yaw
        p.before = function(dt)
            spin = spin * math.exp(-c.decay * dt)
            if math.abs(spin) < 0.2 then spin = 0 end
            p.follow.yaw = p.follow.yaw + spin * dt
            p.pc.yaw = p.follow.yaw
        end
        p.record({ "start", std = "1" }, script(H.rng(1), c.fps, c.fps * 6, function() return CENTRED end, 0))
        H.near(p.follow.yaw / 5, math.floor(p.follow.yaw / 5 + 0.5), 0.02, "heading in steps of 5")
        assert(p.pc.pitch == -12, "pitch " .. p.pc.pitch)
    end,
    breaks = {
        { file = PAD, old = "local CAM_GRID, CAM_REST, CAM_EASE = 5, 0.25, 0.15", new = "local CAM_GRID, CAM_REST, CAM_EASE = 5, 0, 0.15" },
        { file = PAD, old = "ctrlPitch = c.Pitch, ctrlYaw = r.yaw +", new = "ctrlPitch = math.floor(c.Pitch / CAM_GRID + 0.5) * CAM_GRID, ctrlYaw = r.yaw +" },
    },
}

H.property {
    name = "with several copies running, a playback listens to its own virtual pad",
    world = "probe", cases = 8,
    gen = function(r) return { index = r:int(0, 3), fps = 30 } end,
    check = function(w, c)
        local p, r = probe(w), H.rng(1)
        p.ready = "ok xbox360 index " .. c.index
        p.record({ "start" }, script(r, c.fps, 30, function() return CENTRED end))
        p.play {}
        p.untilPlaying(1 / c.fps)
        assert((p.listensTo or 0) == c.index, "listens to pad " .. tostring(p.listensTo) .. ", its own is " .. c.index)
    end,
    breaks = { { file = PAD, old = "statics:SetPlayerControllerID(pc, padIndex)", new = "" } },
}

H.property {
    name = "rest=1 puts a drifted character back where the recording stood still, and only there",
    world = "probe", cases = 20,
    gen = function(r) return { drift = r:float(-400, 400), fps = 30, rest = r:bool() } end,
    check = function(w, c)
        local p, r = probe(w), H.rng(3)
        p.before = function(dt) p.pos.X = p.pos.X + p.read[1] * 268 * dt end
        local push = { 1, 0, 0, 0, 0, 0, 0 }
        p.record({ "start" }, script(r, c.fps, 120, function(i) return (i <= 40 or i > 100) and push or CENTRED end))
        local rested
        p.play { rest = c.rest and "1" or "0", cam = "0" }
        p.untilPlaying(1 / c.fps)
        local start = p.pos.X
        for i = 1, 90 do
            p.frame(1 / c.fps)
            if i == 20 then p.pos.X = p.pos.X + c.drift end
            if i == 35 then assert(math.abs(p.pos.X - start - c.drift - 34 * 268 / 30) < 40, "moved outside a rest") end
            if i == 80 then rested = p.pos.X end
        end
        local ran = 40 * 268 / 30
        H.near(rested - start, ran + (c.rest and 0 or c.drift), c.rest and 1.1 + 2 * 268 / 30 or 40, "where he stands in the rest")
    end,
    breaks = { { file = PAD, old = "X = rest.x + origin.X, Y = rest.y + origin.Y", new = "X = rest.x, Y = rest.y" },
        { file = PAD, old = "t >= rest.from + REST_SETTLE", new = "false" } },
}

H.property {
    name = "a segment the game leaves early goes on from the recording's next rest, with the inputs that follow it",
    world = "probe", cases = 12,
    gen = function(r) return { at = r:int(55, 75), away = r:int(20, 90), fps = 30 } end,
    check = function(w, c)
        local p, r = probe(w), H.rng(5)
        p.before = function(dt) p.pos.X = p.pos.X + p.read[1] * 268 * dt end
        local push, back = { 1, 0, 0, 0, 0, 0, 0 }, { -1, 0, 0, 0, 0, 0, 0 }
        p.record({ "start" }, script(r, c.fps, 260, function(i) return i <= 100 and push or i <= 150 and CENTRED or i <= 200 and back or CENTRED end))
        p.play { rest = "1", cam = "0" }
        p.untilPlaying(1 / c.fps)
        local start = p.pos.X
        for _ = 1, c.at do p.frame(1 / c.fps) end
        p.state = 2
        for _ = 1, c.away do p.frame(1 / c.fps) end
        p.state = 3
        p.untilPlaying(1 / c.fps)
        H.near(p.pos.X - start, 100 * 268 / 30, 30, "where he goes on from")
        for _ = 1, 110 do p.frame(1 / c.fps) end
        H.near(p.pos.X - start, 50 * 268 / 30, 40, "after the inputs that follow the rest")
    end,
    breaks = { { file = PAD, old = "if left and play.rest and level == seg.level", new = "if false" },
        { file = PAD, old = "play.t0, play.restAt = os.clock() - play.resume.t, play.resume.rest", new = "" } },
}

H.property {
    name = "at=<s> starts the first segment that far in, where the recording was, with the inputs from there on",
    world = "probe", cases = 12,
    gen = function(r) return { at = r:float(0.5, 2.5), fps = 30 } end,
    check = function(w, c)
        local p, r = probe(w), H.rng(7)
        p.before = function(dt) p.pos.X = p.pos.X + p.read[1] * 268 * dt end
        local push = { 1, 0, 0, 0, 0, 0, 0 }
        p.record({ "start" }, script(r, c.fps, 150, function(i) return i <= 100 and push or CENTRED end))
        local start = p.pos.X - 100 * 268 / 30
        p.play { at = tostring(c.at), cam = "0" }
        p.untilPlaying(1 / c.fps)
        H.near(p.pos.X - start, c.at * 268, 40, "where he starts")
        for _ = 1, 90 do p.frame(1 / c.fps) end
        H.near(p.pos.X - start, 100 * 268 / 30, 50, "where the remaining inputs take him")
    end,
    breaks = { { file = PAD, old = "if tonumber(opts.at) then", new = "if false then" } },
}

H.property {
    name = "every segment asks for a game window in front, and input lost to another window is reported at the end",
    world = "probe", cases = 6,
    gen = function(r) return { lost = r:bool() } end,
    check = function(w, c)
        local p = probe(w)
        p.record({ "start" }, script(H.rng(1), 30, 30, function() return { 0, 1, 0, 0, 0, 0, 0 } end, 0))
        p.play { focus = "0" }
        p.untilPlaying(1 / 30)
        local asked = false
        for _, s in ipairs(p.sent) do asked = asked or s.line:sub(1, 1) == "f" end
        assert(asked, "played without asking for the front")
        p.held = c.lost and "2 1.50" or nil -- complete only once the helper has ended
        for _ = 1, 45 do p.frame(1 / 30) end
        assert(p.logged("done (end of the session") == 1, "not played to its end")
        assert(p.logged("another window was in front 2 time(s), 1.50 s") == (c.lost and 1 or 0), "lost input and the log disagree")
    end,
    breaks = {
        { file = PAD, old = '        send("f")\n        play.restAt = 1', new = "        play.restAt = 1" },
        { file = PAD, old = "if times then log(", new = "if false then log(" },
    },
}

H.property {
    name = "in a hand session Home starts and stops a standard pad session, and the pad filter is told while it runs",
    world = "probe", cases = 5,
    gen = function(r) return { frames = r:int(3, 40) } end,
    check = function(w, c)
        local p, flag = probe(w), "D:\\recording.flag"
        p.commands["pad-record"]({}, { home = "1" })
        assert(p.padtake.ownsHome(), "Home still records level takes")
        p.padtake.pressHome()
        for _ = 1, c.frames do p.frame(1 / 30, CENTRED) end
        assert(p.padtake.recording() and w.files[flag], "not recording, or the filter is not told")
        p.padtake.pressHome()
        p.frame(1 / 30, CENTRED)
        assert(not p.padtake.recording() and not w.files[flag], "still recording, or the filter still told")
        H.near(p.padtake.lastSaved() == ID and 1 or 0, 1, 0, "the saved session")
    end,
    breaks = { { file = PAD, old = "    recordflag.set(nil)\n", new = "" } },
}

H.property {
    name = "every trace row carries the machine-wide clock, so two games' traces can be laid side by side",
    world = "probe", cases = 5,
    gen = function(r) return { fps = r:pick { 30, 320 }, lead = r:float(1, 90) } end,
    check = function(w, c)
        local p, epoch = probe(w), 1600000000
        -- the real system clock: whole seconds, moving on while it is polled
        w.env.os.time = function() w.clock = w.clock + 0.001; return math.floor(epoch + w.clock) end
        w.clock = c.lead
        p.record({ "start" }, script(H.rng(1), c.fps, 40, function() return CENTRED end, 0))
        local rows, last = 0, nil
        for path, text in pairs(w.files) do
            if path:find("_ref.csv", 1, true) then
                assert(text:find("^seg,[^\n]*,cut,utc\n"), "no utc column after the old ones")
                for line in text:gmatch("\n(%d[^\n]*)") do
                    local utc, wall = tonumber(line:match("([^,]+)$")), w.clock
                    rows = rows + 1
                    if last then H.near(utc - last, 1 / c.fps, 0.002, "clock step on row " .. rows) end
                    H.near(utc, epoch + wall - (40 - rows) / c.fps, 0.01, "system time on row " .. rows)
                    last = utc
                end
            end
        end
        assert(rows >= 30, "only " .. rows .. " trace rows")
    end,
    breaks = { { file = PAD, old = "return utcOffset and utcOffset + os.clock() or -1", new = "return os.clock()" } },
}
