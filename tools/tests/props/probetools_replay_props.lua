-- tools/replay.lua: docs/probe.md. A take is recorded from a model of the game and replayed into the same model.
local H = require("harness")
local M = require("probetools_model")
local REPLAY = "probe:tools/replay.lua"
local LEVEL, ORIGIN = "LS102", { X = 300000, Y = -600000 }
local START = { x = 1234.5, y = -876.25, z = 90 }
local KEY_LAG = 2 -- a posted key sent at the end of frame N runs its action in frame N + 2

local function sign(v) return v > 0 and 1 or (v < 0 and -1 or 0) end
local function param(v) return { get = function() return v end } end

local function object(fields)
    local o = fields or {}
    local address = tonumber(tostring(o):match("0x(%x+)") or tostring(o):match("(%x+)$"), 16)
    function o:IsValid() return true end
    function o:GetAddress() return address end
    function o:GetFName() return param("x") end
    return o
end

-- The player's input component, controller, camera and pawn. game.tick(hardware) runs one engine frame and returns
-- what the game was fed in it.
local function newGame(w)
    local game = { hooks = {}, cam = 0, keys = {}, frame = 0, airLeft = 0, moved = {}, order = {}, teleports = 0 }
    w.env.StaticFindObject = function(path) return object { path = path } end
    w.env.RegisterHook = function(path, callback) game.hooks[path:match(":(.+)$")] = callback end
    local class = object {}
    function class:GetFullName() return "Class /Game/Input.Input_C" end
    local pc, comp, pawn = object { Yaw = 0 }, object {}, object {}
    function comp:GetOuter() return pc end
    function comp:GetClass() return class end
    function pawn:GetClass() return class end
    function pc:SetControlRotation(r) self.Yaw = r.Yaw end
    function pc:GetControlRotation() return { Pitch = -10, Yaw = self.Yaw, Roll = 0 } end
    local camera = object {}
    function camera:GetCameraYaw() return game.cam end
    function camera:SetCameraPitchYaw(_, yaw) game.cam = yaw end
    function camera:ResetBehind() game.cam, pc.Yaw = pawn.yaw, pawn.yaw end
    pawn.FollowCamera, pawn.yaw = camera, 30
    pawn.pos = { X = START.x + ORIGIN.X, Y = START.y + ORIGIN.Y, Z = START.z }
    function pawn:K2_GetActorRotation() return { Pitch = 0, Yaw = self.yaw, Roll = 0 } end
    function pawn:K2_TeleportTo(at)
        game.teleports = game.teleports + 1
        if game.teleports > (game.failTeleports or 0) then self.pos = { X = at.X, Y = at.Y, Z = at.Z } end
    end

    local function add(dx, dy, length)
        local yaw, n = math.rad(pc.Yaw), math.sqrt(dx * dx + dy * dy)
        if n == 0 then return end
        local x, y = dx / n * length, dy / n * length
        game.moved[1] = (game.moved[1] or 0) + x * math.cos(yaw) - y * math.sin(yaw)
        game.moved[2] = (game.moved[2] or 0) + x * math.sin(yaw) + y * math.cos(yaw)
    end
    local function ground()
        local x, y = comp.InputAxisLeftStickX, comp.InputAxisLeftStickY
        if math.abs(x) > 0.1 or math.abs(y) > 0.1 then add(sign(y), sign(x), math.sqrt(x * x + y * y)) end
    end
    local function event(name, prop, air)
        comp[prop] = 0
        comp[name] = function(_, v)
            comp[prop] = v
            if air then
                if game.airLeft > 0 then air(v) else ground() end
                if v ~= 0 then game.order[#game.order + 1] = "stick" end
            end
            if game.hooks[name] then game.hooks[name](param(comp), param(v)) end
        end
    end
    event("InputAxis_LeftStick_X", "InputAxisLeftStickX", function(v) add(0, sign(v), math.abs(v)) end)
    event("InputAxis_LeftStick_Y", "InputAxisLeftStickY", function(v) add(sign(v), 0, math.abs(v)) end)
    event("InputAxis_RightStick_X", "InputAxisRightStickX")
    event("InputAxis_RightStick_Y", "InputAxisRightStickY")
    event("InputAxis_TriggerLeft", "InputAxisTriggerLeft")
    event("InputAxis_TriggerRight", "InputAxisTriggerRight")
    local pressed = {}
    for _, name in ipairs { "FaceBottom", "FaceLeft", "FaceRight", "ShoulderLeft", "ShoulderRight", "TriggerLeft", "TriggerRight" } do
        comp["InputAction_" .. name] = function(_, down)
            pressed[name] = down or nil
            if name == "FaceBottom" then
                game.order[#game.order + 1] = "jump"
                if down then game.airLeft = 6 end
            end
            local hook = game.hooks["InputAction_" .. name]
            if hook then hook(param(comp), param(down)) end
        end
    end
    w.env.FindAllOf = function() return { comp } end

    local rawY, hwButtons = 0, {}
    function game.tick(hw)
        game.frame = game.frame + 1
        for i = #game.keys, 1, -1 do
            local key = game.keys[i]
            if key.due <= game.frame then
                table.remove(game.keys, i)
                if not game.textBox then comp:InputAction_FaceBottom(key.down) end
            end
        end
        for name, down in pairs(hw and hw.buttons or {}) do
            if (hwButtons[name] or false) ~= down then hwButtons[name] = down comp["InputAction_" .. name](comp, down) end
        end
        if hw then comp.InputAxisLeftStickY = rawY end
        comp:InputAxis_LeftStick_X(hw and hw.x or 0)
        comp:InputAxis_LeftStick_Y(hw and hw.y or 0)
        comp:InputAxis_RightStick_X(hw and hw.rx or 0)
        if hw then rawY = hw.y end
        if hw and hw.key then -- a held key: the stored axis ramps up behind the value walking uses
            comp.InputAxisLeftStickX, comp.InputAxisLeftStickY = hw.x * hw.key, hw.y * hw.key
        end
        if pressed.FaceLeft then game.cam = game.cam + 0.2 * (50 - game.cam) elseif hw then game.cam = game.cam + hw.turn end
        pc.Yaw = game.cam
        local fed = { x = game.moved[1] or 0, y = game.moved[2] or 0, storedX = comp.InputAxisLeftStickX,
            storedY = comp.InputAxisLeftStickY, mouse = comp.InputAxisRightStickX, cam = game.cam, charge = pressed.FaceLeft == true,
            flame = pressed.FaceRight == true, jump = pressed.FaceBottom == true, order = table.concat(game.order, " ") }
        game.moved, game.order = {}, {}
        game.airLeft = math.max(0, game.airLeft - 1)
        return fed
    end
    game.pc, game.pawn, game.cmc = pc, pawn, object { Velocity = { X = 0, Y = 0, Z = 0 } }
    return game
end

-- A probe with replay.lua loaded on `game`; p.frame(dt, hardware) is one engine frame and the sample after it.
local function probe(w, config)
    M.files(w)
    local p = { game = newGame(w), spaceDown = 0, origin = { X = ORIGIN.X, Y = ORIGIN.Y }, time = 0, fresh = false }
    w.stubs.config = config or {}
    for _, name in ipairs { "UEHelpers", "lib.chestreset", "lib.actortrace", "lib.playerready", "lib.replaystate", "lib.npcmoves",
        "tools.overlay", "tools.quicksave" } do w.stubs[name] = M.any() end
    w.stubs["lib.actorstart"] = M.any { read = function() return config and config.REPLAY_ACTOR_START and {} or nil end,
        removeAndLog = function() p.removed = true end }
    w.stubs["lib.subworld"] = { character = function() return nil end }
    w.stubs["lib.state"] = {}
    w.stubs["lib.anim"] = { state = function() return { montage = "", position = 0 } end }
    w.stubs["lib.invuln"] = { health = function() return p.health or 4 end }
    w.stubs["lib.levels"] = { current = function() return LEVEL, p.origin end, name = function() return "Town Square" end }
    w.stubs["lib.levelreset"] = M.any {
        reload = function(_, _, done) p.reloading = { left = 3, done = done } return true end,
        update = function()
            p.reloading.left = p.reloading.left - 1
            if p.reloading.left == 0 then
                if p.movedOrigin then p.origin = p.movedOrigin end
                p.reloading.done(p.fresh)
            end
        end,
    }
    local function post(down)
        p.spaceDown = p.spaceDown + (down and 1 or -1)
        p.game.keys[#p.game.keys + 1] = { due = p.game.frame + KEY_LAG, down = down }
    end
    w.stubs["lib.realkeys"] = { SPACE = 32, ready = function() return true end, start = function()
        assert(w.open == 0, "the key helper was started with a trace file open, which it keeps locked")
    end, down = function() post(true) end, up = function() post(false) end }
    p.replay = w.require("tools.replay")
    p.replay.onPlay(function() p.playing = true end)
    p.replay.onFinish(function(summary) p.finished = summary end)
    function p.frame(dt, hw)
        w.clock, p.time = w.clock + dt, p.time + dt
        local fed = p.game.tick(hw)
        local pos = p.game.pawn.pos
        p.replay.update(p.game.pawn, p.game.pc, p.game.cmc, { x = pos.X, y = pos.Y, z = pos.Z, dt = dt, mode = 1, customMode = 0,
            yaw = p.game.pawn.yaw, vx = 0, vy = 0, vz = 0, speed = 0,
            time = H.f32((p.uptime or 0) + p.time), charging = fed.charge, camYaw = p.game.cam, camPitch = -10 }, function() end)
        for _, line in ipairs(w.logs) do assert(not line:find("error", 1, true), line) end
        return fed
    end
    function p.untilPlay(dt)
        for _ = 1, 2000 do
            p.frame(dt)
            if p.playing then return end
            assert(not p.finished, "the run ended before it played")
        end
        error("the run never played")
    end
    return p
end

-- A hand on the controls: smooth and sudden sticks, keys, buttons held a few frames, a camera that keeps turning.
local function hardware(r, count)
    local out, x, y, keys, left = {}, 0, 0, r:bool(0.4), { FaceBottom = -4, FaceRight = -4, FaceLeft = -4 }
    for i = 1, count do
        if i > 3 and r:bool(0.3) then
            if keys then x, y = r:int(-1, 1), r:int(-1, 1)
            else x, y = H.f32(r:float(-1, 1)), H.f32(r:float(-1, 1)) end
        end
        local buttons = {}
        for _, name in ipairs { "FaceBottom", "FaceRight", "FaceLeft" } do
            local n = left[name]
            if n > 1 then n = n - 1 elseif n == 1 then n = -5 elseif n < 0 then n = n + 1 elseif r:bool(0.1) then n = r:int(4, 9) end
            left[name], buttons[name] = n, n > 0
        end
        out[i] = { x = x, y = y, rx = H.f32(r:float(-3, 3)), key = keys and r:pick { 0.3, 0.7, 1 } or nil,
            turn = i > 1 and r:float(-3, 3) or 0, buttons = buttons }
    end
    return out
end

local function record(w, p, hw, dts)
    local fed = {}
    p.replay.requestRecord()
    for i, h in ipairs(hw) do fed[i] = p.frame(dts[i], h) end
    p.replay.requestRecord()
    p.frame(dts[#dts])
    w.files["D:\\replay_takes.txt"] = w.files["D:\\replay_takes.txt"] or ""
    return fed
end

local function sameFrame(got, want, i, sameCamera)
    local at = " on frame " .. i
    if want.order:find("jump", 1, true) then -- a stick held back for Space is turned by the next frame's camera
        H.near(math.sqrt(got.x ^ 2 + got.y ^ 2), math.sqrt(want.x ^ 2 + want.y ^ 2), 1e-5, "movement input's length" .. at)
    else
        H.near(got.x, want.x, 1e-5, "movement input" .. at)
        H.near(got.y, want.y, 1e-5, "movement input" .. at)
    end
    H.near(got.storedX, want.storedX, 1e-7, "stored stick X" .. at)
    H.near(got.storedY, want.storedY, 1e-7, "stored stick Y" .. at)
    H.near(got.mouse, want.mouse, 1e-7, "mouse steering" .. at)
    for _, name in ipairs { "jump", "charge", "flame" } do
        assert(got[name] == want[name], name .. at .. ": " .. tostring(got[name]))
    end
    if sameCamera then H.near(got.cam, want.cam, 0.02, "camera" .. at) end
end

H.property {
    name = "a replay at the take's cap feeds every frame what the recording's had: stick, buttons, jump, camera",
    world = "probe", cases = 40,
    gen = function(r)
        return { fps = r:pick { 30, 60, 120, 320 }, seed = r:int(1, 1e6) }
    end,
    check = function(w, c)
        local p, r = probe(w), H.rng(c.seed)
        local played = M.frames(r, c.fps, 90, 0.15)
        local want = record(w, p, hardware(r, 90), M.frames(r, c.fps, 90, 0.15))
        w.stubs["lib.state"].fpsCap = c.fps
        p.game.airLeft = 0
        p.replay.requestPlay()
        p.untilPlay(1 / c.fps)
        p.frame(played[1])
        for i = 2, 90 do
            local chargeEnded = want[i - 1].charge and not want[i].charge
            sameFrame(p.frame(played[i]), want[i], i, not chargeEnded)
        end
    end,
    breaks = {
        { file = REPLAY, old = "local mid = s.elapsed + r.dt * 0.5", new = "local mid = s.elapsed" },
        { file = REPLAY, old = "local ahead, midNext = s.next, s.elapsed + r.dt * 1.5", new = "local ahead, midNext = s.next, s.elapsed + r.dt * 0.5" },
        { file = REPLAY, old = "if spaceChanges then\n", new = "if false then\n" },
        { file = REPLAY, old = '"%.5f,%.9g,%.9g,%.9g,', new = '"%.5f,%.4f,%.4f,%.4f,' },
        { file = REPLAY, old = "s.stickX, s.stickY = row.rlx or row.lx, row.rly or row.ly", new = "s.stickX, s.stickY = row.lx, row.ly" },
        { file = REPLAY, old = "                    if prop ~= \"InputAxisLeftStickY\" then return end\n", new = "" },
        { file = REPLAY, old = "InputAxisRightStickX = s.curRx or 0 }", new = "InputAxisRightStickX = 0 }" },
        { file = REPLAY, old = "injectAxes = { InputAxisLeftStickX = s.curLx or 0,", new = "injectAxes = r.charging and { InputAxisLeftStickX = s.curLx or 0," },
        { file = REPLAY, old = "driveCamera(pawn, pc, endedRow)", new = "driveCamera(pawn, pc, rows[s.sent])" },
        { file = REPLAY, old = "if not gameTurns and not chargePress then driveCamera", new = "if not chargePress then driveCamera" },
        { file = REPLAY, old = "if not gameTurns and not chargePress then driveCamera", new = "if not gameTurns then driveCamera" },
        { file = REPLAY, old = "if not gameTurns and not chargePress then driveCamera", new = "if false then driveCamera" },
    },
}

H.property {
    name = "a recording's clock keeps the game's time however long the game has run",
    world = "probe", cases = 20,
    gen = function(r) return { uptime = r:float(4096, 40000), fps = r:pick { 30, 60 } } end,
    check = function(w, c)
        local p = probe(w)
        p.uptime = c.uptime
        local hw, dts = {}, {}
        for i = 1, 600 do hw[i], dts[i] = { x = 0, y = 0, rx = 0, turn = 0 }, 1 / c.fps end
        record(w, p, hw, dts)
        for i, row in ipairs(M.csv((M.file(w, "_inputs.csv")))) do H.near(tonumber(row.t), (i - 1) / c.fps, 1e-4, "row " .. i) end
    end,
    breaks = { { file = REPLAY, old = "rec.t = rec.frames == 0 and 0 or rec.t + r.dt", new = "rec.t = r.time - rec.start" } },
}

-- A take written as a file: rows { t, y, jump }, and a trace for trimming when `trace` is given.
local function writeTake(w, id, cap, rows, trace)
    w.files["D:\\replay_takes.txt"] = (w.files["D:\\replay_takes.txt"] or "") .. LEVEL .. " " .. id .. "\n"
    local lines = { string.format("# v1|level=%s|cap=%d|origin=0,0|start=%.3f,%.3f,%.3f|rot=0,30,0|ctrl=-10,77", LEVEL, cap, START.x, START.y, START.z), "columns" }
    for _, row in ipairs(rows) do
        lines[#lines + 1] = string.format("%.5f,0,%.9g,0,0,0,0,%d,0,0,0,0,0,0,0,%.9g,-10,77", row.t, row.y, row.jump and 1 or 0, row.y)
    end
    w.files["D:\\replay_" .. id .. "_inputs.csv"] = table.concat(lines, "\n") .. "\n"
    if trace then
        lines = { "t,dt,x,y,z,yaw,vx,vy,vz,speed,mode,custom_mode,charging" }
        for _, row in ipairs(trace) do
            lines[#lines + 1] = string.format("%.5f,0,%.3f,0,90,0,100,0,0,100,%d,0,%s", row.t, row.x, row.mode, tostring(row.charging))
        end
        w.files["D:\\replay_" .. id .. "_ref.csv"] = table.concat(lines, "\n") .. "\n"
    end
end

H.property {
    name = "a take recorded on a slow clock, with dropped frames, still plays each row on its own frame",
    world = "probe", cases = 20,
    gen = function(r) return { seed = r:int(1, 1e6) } end,
    check = function(w, c)
        local p, r, rows, last = probe(w), H.rng(c.seed), {}, 0
        for i = 1, 600 do
            rows[i] = { frame = last, t = last * 34 / 1024, y = H.f32(r:float(0.2, 1)) }
            last = last + (r:bool(0.02) and 2 or 1)
        end
        writeTake(w, "LS102_1", 30, rows)
        p.replay.requestPlay()
        p.untilPlay(1 / 30)
        p.frame(1 / 30)
        local byFrame = {}
        for _, row in ipairs(rows) do byFrame[row.frame] = row end
        for i = 1, last - 2 do
            local fed = p.frame(1 / 30)
            if byFrame[i] then H.near(fed.storedY, byFrame[i].y, 1e-7, "stick on frame " .. i) end
        end
    end,
    breaks = { { file = REPLAY, old = "take.rows[i].t = frame / take.cap", new = "take.rows[i].t = prevRecorded" } },
}

H.property {
    name = "a Space that a text box takes costs its frames' stick, and never doubles a later one",
    world = "probe", cases = 20,
    gen = function(r) return { press = r:int(10, 30), hold = r:int(4, 10) } end,
    check = function(w, c)
        local p, rows = probe(w), {}
        for i = 0, 60 do rows[#rows + 1] = { t = i / 30, y = 1, jump = i >= c.press and i < c.press + c.hold } end
        writeTake(w, "LS102_1", 30, rows)
        p.replay.requestPlay()
        p.untilPlay(1 / 30)
        p.game.textBox = true
        p.frame(1 / 30)
        local lost = 0
        for i = 1, 55 do
            local fed = p.frame(1 / 30)
            local length = math.sqrt(fed.x ^ 2 + fed.y ^ 2)
            assert(length <= 2 + 1e-6, "frame " .. i .. " moved by " .. length)
            if i > 1 and length < 1.9 then lost = lost + 1 end
        end
        assert(lost <= 6, lost .. " frames without a stick")
    end,
    breaks = {
        { file = REPLAY, old = "    if deferredStick then\n        deferredStick = nil", new = "    if deferredStick then\n        sendDeferredStick()" },
        { file = REPLAY, old = "if s.holdTicks <= 0 then jumpPending = false end", new = "" },
    },
}

H.property {
    name = "Space is let go however a run ends",
    world = "probe",
    gen = function(r) return { at = r:int(2, 60), how = r:pick { "abort", "death", "end", "replace" } } end,
    check = function(w, c)
        local p, rows = probe(w), {}
        for i = 0, 40 do rows[#rows + 1] = { t = i / 30, y = 0, jump = i >= 5 } end
        writeTake(w, "LS102_1", 30, rows)
        p.replay.requestPlay()
        p.untilPlay(1 / 30)
        for _ = 1, c.at do p.frame(1 / 30) end
        if c.how == "abort" then p.replay.requestReplay() elseif c.how == "death" then p.health = 0
        elseif c.how == "replace" then p.replay.requestReset() end
        for _ = 1, c.how == "end" and 60 or 2 do p.frame(1 / 30) end
        assert(p.spaceDown == 0, "Space is still down")
    end,
    breaks = { { file = REPLAY, old = "if s.spaceDown then realkeys.up(realkeys.SPACE) end", new = "" } },
}

H.property {
    name = "a run plays from the take's start and camera, though the level moved and the first teleports did nothing",
    world = "probe", cases = 40,
    gen = function(r) return { fail = r:int(0, 4), off = r:float(6, 400), moved = r:bool() } end,
    check = function(w, c)
        local p = probe(w)
        writeTake(w, "LS102_1", 30, { { t = 0, y = 0 }, { t = 1 / 30, y = 0 } })
        p.game.failTeleports = c.fail
        p.game.pawn.pos.X = p.game.pawn.pos.X + c.off
        if c.moved then p.movedOrigin = { X = 0, Y = 0 } end
        p.replay.requestPlay()
        p.untilPlay(1 / 30)
        H.near(p.game.pawn.pos.X, START.x + p.origin.X, 0.01, "start X")
        H.near(p.game.pawn.pos.Y, START.y + p.origin.Y, 0.01, "start Y")
        H.near(p.game.cam, 77, 0.01, "camera")
        H.near(p.game.pc.Yaw, 77, 0.01, "control rotation")
    end,
    breaks = {
        { file = REPLAY, old = "local PLACE_TOLERANCE = 5", new = "local PLACE_TOLERANCE = 300" },
        { file = REPLAY, old = "if o then s.origin.x, s.origin.y = o.X, o.Y end", new = "" },
        { file = REPLAY, old = "    setCameraHeading(pawn, spot)\nend", new = "    setCameraHeading(pawn, spot)\n    pawn.FollowCamera:ResetBehind(true)\nend" },
    },
}

H.property {
    name = "a trimmed run starts on the latest quiet frame and carries on with the next row",
    world = "probe", cases = 60,
    gen = function(r) return { seed = r:int(1, 1e6), from = r:float(0.4, 4) } end,
    check = function(w, c)
        local p, r = probe(w), H.rng(c.seed)
        local rows, trace, state = {}, {}, {}
        for i = 0, 150 do
            if i % 10 == 0 then state = { mode = r:pick { 1, 1, 3 }, charging = r:bool(0.3), jump = r:bool(0.2) } end
            if i < 10 then state = { mode = 1 } end
            rows[i + 1] = { t = i / 25, y = H.f32(0.2 + i / 400), jump = state.jump }
            trace[i + 1] = { t = i / 25, x = START.x + i * 5, mode = state.mode, charging = state.charging or false }
        end
        writeTake(w, "LS102_1", 25, rows, trace)
        local start
        for i, row in ipairs(trace) do
            if row.t <= c.from + 1e-6 and row.mode == 1 and not row.charging and not rows[i].jump then start = i end
        end
        p.replay.requestPlay(nil, { from = c.from })
        p.untilPlay(1 / 25)
        H.near(p.game.pawn.pos.X - ORIGIN.X, trace[start].x, 0.01, "start X")
        p.frame(1 / 25)
        for i = 1, 5 do
            if not rows[start + i] then break end
            H.near(p.frame(1 / 25).storedY, rows[start + i].y, 1e-7, "stick " .. i .. " frames in")
        end
    end,
    breaks = {
        { file = REPLAY, old = "row.mode == 1 and not row.charging and i and not anyButton(take.rows[i])", new = "row.mode == 1 and i and not anyButton(take.rows[i])" },
        { file = REPLAY, old = "and i and not anyButton(take.rows[i]) and", new = "and i and" },
        { file = REPLAY, old = "s.elapsed = s.startAt.t\n", new = "" },
    },
}

H.property {
    name = "a take asked for by name is played or refused, never replaced by the newest",
    world = "probe",
    gen = function(r) return { ask = r:pick { "LS102_1", "LS102_2", "LS102_9" } } end,
    check = function(w, c)
        local p = probe(w)
        for _, id in ipairs { "LS102_1", "LS102_2" } do writeTake(w, id, 30, { { t = 0, y = 0 }, { t = 1 / 30, y = 0 } }) end
        p.replay.requestPlay(c.ask)
        for _ = 1, 200 do p.frame(1 / 30) end
        assert(p.finished and p.finished.id == c.ask, "ended with " .. tostring(p.finished and p.finished.id))
        assert((p.finished.failed or false) == (c.ask == "LS102_9"), "failed: " .. tostring(p.finished.failed))
    end,
    breaks = { { file = REPLAY, old = "            if known then\n", new = "            if true then\n" } },
}

H.property {
    name = "the key helper is started before the trace file is opened",
    world = "probe",
    check = function(w)
        local p = probe(w)
        writeTake(w, "LS102_1", 30, { { t = 0, y = 0 }, { t = 1 / 30, y = 0 } })
        p.replay.requestPlay()
        p.untilPlay(1 / 30)
    end,
    breaks = { { file = REPLAY, old = '    realkeys.start()\n    local file = io.open(path, "w")', new = '    local file = io.open(path, "w")\n    realkeys.start()' } },
}

H.property {
    name = "an arena entered afresh keeps all its characters",
    world = "probe",
    gen = function(r) return { fresh = r:bool(), reset = r:bool() } end,
    check = function(w, c)
        local p = probe(w, { REPLAY_ACTOR_START = true })
        writeTake(w, "LS102_1", 30, { { t = 0, y = 0 }, { t = 1 / 30, y = 0 } })
        p.fresh = c.fresh
        if c.reset then p.replay.requestReset() else p.replay.requestPlay() end
        for _ = 1, 10 do p.frame(1 / 30) end
        assert((p.removed or false) == not c.fresh, "removed: " .. tostring(p.removed))
    end,
    breaks = {
        { file = REPLAY, old = "respawnAndLog(level, broken, hadFile, pawn)\n        end\n        if run and not fresh then restoreOpened(run, pawn, level, \"after the reload\") end\n        if run and run.phase == \"reload\" then run.phase = \"place\" end\n    end) then\n        log(\"replay: no sublevels to reload; only",
          new = "respawnAndLog(level, broken, hadFile, pawn)\n        end\n        if fresh then actorstart.removeAndLog(run.start, pawn, level) end\n        if run and run.phase == \"reload\" then run.phase = \"place\" end\n    end) then\n        log(\"replay: no sublevels to reload; only" },
    },
}

H.property {
    name = "a run's first played frame reads no file: a stall there moves Spyro on by up to 0.4 s in one step",
    world = "probe",
    check = function(w)
        local p = probe(w, { REPLAY_ACTORS = true })
        local rows, trace = {}, {}
        for i = 0, 60 do
            rows[#rows + 1] = { t = i / 30, y = 0 }
            trace[#trace + 1] = { t = i / 30, x = 0, mode = 1, charging = false }
        end
        writeTake(w, "LS999_20260101_000000", 30, rows, trace)
        w.stubs["lib.state"].fpsCap = 30
        local open, frame, readAt = w.env.io.open, 0, nil
        w.env.io.open = function(path, how)
            if (how or "r"):sub(1, 1) == "r" then readAt = frame end
            return open(path, how)
        end
        p.replay.requestPlay()
        while not p.playing do
            frame = frame + 1
            assert(frame < 2000 and not p.finished, "the run never played")
            p.frame(1 / 30)
        end
        assert(readAt and readAt < frame, "a file was read on the first played frame")
    end,
    breaks = { { file = REPLAY, old = "    local d = s.div\n    if not s.actors then", new = "    readFiles(s)\n    local d = s.div\n    if not s.actors then" } },
}

-- The probe with an overlay that keeps what it shows, and a character with a time of its own.
local function watched(w)
    local p = probe(w)
    local seen = {}
    w.stubs["tools.overlay"].set = function(_, text, recording) seen.text, seen.recording = text, recording end
    w.stubs["tools.overlay"].hide = function() seen.text, seen.recording = nil, nil end
    p.game.pawn.CustomTimeDilation = 1
    function p.game.pawn:K2_SetActorLocation(at) self.pos = { X = at.X, Y = at.Y, Z = at.Z } end
    if not p.game.pawn.K2_GetActorLocation then function p.game.pawn:K2_GetActorLocation() return self.pos end end
    return p, seen
end

H.property {
    name = "on screen: nothing while idle, the keys only with F1, a recording as its framerate and level alone",
    world = "probe",
    gen = function(r) return { rate = r:pick { 30, 60, 320 } } end,
    check = function(w, c)
        local p, seen = watched(w)
        local function run(n) for _ = 1, n do p.frame(1 / c.rate) end end
        run(3)
        assert(seen.text == nil, "idle shows " .. tostring(seen.text))
        p.replay.toggleKeys() run(1)
        assert(seen.text and seen.text:find("Home", 1, true), "F1 shows no keys")
        p.replay.toggleKeys() run(1)
        assert(seen.text == nil, "F1 again leaves the keys up")
        p.replay.requestRecord() run(c.rate + 10)
        assert(seen.recording and seen.text == c.rate .. " FPS  Town Square", "recording shows " .. tostring(seen.text))
    end,
    breaks = {
        { file = REPLAY, old = "    if keysShown then\n", new = "    if true then\n" },
        { file = REPLAY, old = "recording and #lines == 1 and not keysShown", new = "false" },
    },
}

H.property {
    name = "the character stands still exactly while the take picker is open, however it closes",
    world = "probe",
    gen = function(r) return { frames = r:int(1, 5), close = r:pick { "End", "Home", "PgUp" }, again = r:bool() } end,
    check = function(w, c)
        local p, seen = watched(w)
        writeTake(w, "LS102_1", 30, { { t = 0, y = 0 }, { t = 1 / 30, y = 0 } })
        p.frame(1 / 30)
        for _ = 1, c.again and 2 or 1 do
            assert(p.game.pawn.CustomTimeDilation == 1, "held with the picker closed")
            p.replay.requestReplay()
            for _ = 1, c.frames do p.frame(1 / 30) assert(p.game.pawn.CustomTimeDilation < 0.01 and p.game.pawn.CustomTimeDilation > 0, "moves with the picker open") end
            local x = p.game.pawn.pos.X -- the mod or the game moves the character all the same
            p.game.pawn.pos.X, p.game.cmc.Velocity = x + 40, { X = 300, Y = 0, Z = 0 }
            p.frame(1 / 30)
            assert(p.game.pawn.pos.X == x and p.game.cmc.Velocity.X == 0, "carried off with the picker open")
            p.replay.menuUp() p.frame(1 / 30) -- the cancel slot
            if c.close == "End" then p.replay.requestReplay() elseif c.close == "Home" then p.replay.requestRecord() else p.replay.requestReset() end
            p.frame(1 / 30)
            assert(p.game.pawn.CustomTimeDilation == 1, "still held after " .. c.close)
            if c.close ~= "End" then break end
        end
    end,
    breaks = {
        { file = REPLAY, old = "        holdStill(pawn, cmc)\n", new = "" },
        { file = REPLAY, old = "            pawn:K2_SetActorLocation(stilled.at, false, {}, true)\n", new = "" },
        { file = REPLAY, old = "        cmc.Velocity = { X = 0, Y = 0, Z = 0 }\n        local at", new = "        local at" },
        { file = REPLAY, old = "then pawn.CustomTimeDilation = stilled.before end", new = "then end" },
        { file = REPLAY, old = "        if kind == \"record\" then\n            menuOpen = false\n", new = "        if kind == \"record\" then\n" },
    },
}
