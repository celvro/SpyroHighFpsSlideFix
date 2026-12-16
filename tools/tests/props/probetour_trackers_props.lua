-- trackers/*.lua: docs/probe.md and the findings docs their headers name
local H = require("harness")
local M = require("engine_model")
local CAMERA, CHARGE, MOVEMENT = "probe:trackers/camera.lua", "probe:trackers/charge.lua", "probe:trackers/movement.lua"
local GEM, NAN = "probe:trackers/gemthief.lua", "probe:trackers/nanspeed.lua"
local STALLS, GLIDE = "probe:trackers/stalls.lua", "probe:trackers/glide.lua"

local function tracker(w, name)
    w.logs = {}
    w.stubs["lib.log"] = function(text, ...) w.logs[#w.logs + 1] = string.format(text, ...) end
    w.stubs["lib.trace"] = { flush = function() end }
    w.stubs["lib.levels"] = { current = function() return "LS101" end }
    w.stubs["lib.paths"] = { modDir = "mod", stamp = "stamp", stalls = "stalls" }
    w.stubs["lib.dump"] = { object = function() return {} end, write = function() end, logDiff = function() end }
    w.stubs["lib.anim"] = { instance = function(a) return a.anim end, mesh = function() end, diagnose = function() return "" end }
    w.stubs.UEHelpers = { GetGameplayStatics = function() return { GetTimeSeconds = function() return w.time end } end }
    w.env.io = { open = function() return nil end }
    w.env.FindAllOf = function() return {} end
    w.env.StaticFindObject = function() return M.object {} end
    w.hooks = {}
    w.env.RegisterHook = function(path, callback) w.hooks[path:match("[^:]+$")] = callback end
    w.state = w.require("lib.state")
    return w.require("trackers." .. name)
end

local function logged(w, start)
    local found = {}
    for _, line in ipairs(w.logs) do if line:find(start, 1, true) == 1 then found[#found + 1] = line end end
    return found[1], #found
end

local function value(line, key) return tonumber((line:match("%f[%w]" .. key .. "=([-+]?[%d.]+)"))) end

local ROW = { x = 0, y = 0, z = 0, vx = 0, vy = 0, vz = 0, yaw = 0, velYaw = 0, accelYaw = 0, camYaw = 0, speed = 0, mode = 1, customMode = 0,
    gravityScale = 1, inputX = 0, inputY = 0, stickX = 0, stickY = 0, mouseRaw = 0, yawRate = 0, camRate = 0, camOffset = 0,
    camCtrInterp = 3.5, floorNz = 1, dustAddress = 0 }
local function row(time, dt, more)
    local r = { time = time, dt = dt }
    for k, v in pairs(ROW) do r[k] = v end
    for k, v in pairs(more) do r[k] = v end
    return r
end

local function fps(r) return r:int(30, 400) end

H.property {
    name = "a jump's height and rise are measured from the ground it left, at every framerate",
    world = "probe",
    gen = function(r) return { fps = fps(r), hold = r:float(0.1, 0.3), speed = r:float(150, 400), from = r:pick { "ground", "water", "glide-hover" } } end,
    check = function(w, c)
        local movement, dt = tracker(w, "movement"), 1 / c.fps
        local mode = c.from == "ground" and 1 or 5
        local launch = row(1, dt, { z = 50, mode = mode, vz = c.from == "glide-hover" and -100 or 0 })
        w.state.recent = { launch }
        local z, vz, t, top = 50, c.speed, 1, 50
        local held = 0
        movement.update(launch, mode == 1)
        w.state.prevRow = launch
        repeat
            t, z = t + dt, z + vz * dt
            held = held + dt
            local r = row(t, dt, { z = z, vz = vz, mode = 3, gravityScale = held <= c.hold and 0 or 1 })
            top = math.max(top, z)
            movement.update(r, false)
            w.state.prevRow = r
            if held > c.hold then vz = vz - 980 * dt end
        until z <= 50
        movement.update(row(t + dt, dt, { z = 50 }), true)
        for _, kind in ipairs { "seg ", "rise " } do
            local line = assert(logged(w, kind), "no " .. kind .. "line")
            H.near(value(line, "apex"), top - 50, 0.02, kind .. "apex")
        end
        assert(logged(w, "rise "):find("kind=" .. c.from, 1, true), logged(w, "rise "))
    end,
    breaks = {
        { file = MOVEMENT, old = "s = newStats(state.prevRow or r)", new = "s = newStats(r)" },
        { file = MOVEMENT, old = "launchTime = prev.time, launchZ = prev.z", new = "launchTime = r.time, launchZ = r.z" },
        { file = MOVEMENT, old = '(n > 0 and sum / n < GLIDE_SINK_SPEED) and "glide-hover" or "water"', new = '"water"' },
    },
}

H.property {
    name = "a charge's start speed and time to 400 come from the last frame before it, at every framerate",
    world = "probe",
    gen = function(r) return { fps = fps(r), from = r:float(0, 100), accel = r:float(500, 3000) } end,
    check = function(w, c)
        local charge, dt = tracker(w, "charge"), 1 / c.fps
        local prev = row(1, dt, { speed = c.from })
        for i = 1, 2 * c.fps do
            local r = row(1 + i * dt, dt, { speed = math.min(c.from + c.accel * i * dt, 450), charging = true })
            charge.update(r, prev)
            prev = r
        end
        charge.update(row(4, dt, {}), prev)
        local line = logged(w, "charge ")
        H.near(value(line, "startSpeed"), c.from, 0.06, "start speed")
        H.near(value(line, "t400"), (400 - c.from) / c.accel, c.accel * dt * dt, "time to 400")
    end,
    breaks = { { file = CHARGE, old = "local start = prev or r", new = "local start = r" } },
}

-- Runs a charge of `seconds` whose rows come from make(t), and ends it.
local function chargeRun(w, seconds, rate, make)
    local charge, dt, prev = tracker(w, "charge"), 1 / rate, nil
    w.require("trackers.camera").updateDump(M.object { FollowCamera = M.object { m_ctrDecelAngle = 20, m_ctrDecelAngleTurnModifier = 1 } }, row(0, dt, { charging = true }))
    for i = 0, math.floor(seconds * rate) do
        local r = row(1 + i * dt, dt, make(i * dt))
        r.charging = true
        charge.update(r, prev)
        prev = r
    end
    charge.update(row(prev.time + dt, dt, {}), prev)
end

H.property {
    name = "a camera closing at speed k is measured at k, at every framerate",
    world = "probe",
    gen = function(r) return { fps = fps(r), k = r:float(2, 6), offset = r:float(15, 60) * r:pick { -1, 1 } } end,
    check = function(w, c)
        chargeRun(w, 3, c.fps, function(t) return { camOffset = c.offset * math.exp(-c.k * t) } end)
        local line = assert(logged(w, "camlock "), "no camlock line")
        H.near(value(line, "k50") / c.k, 1, 0.03, "k50 ratio")
        H.near(value(line, "k90") / c.k, 1, 0.03, "k90 ratio")
    end,
    breaks = { { file = CAMERA, old = "math.min(math.max(f, 0), 1) - l.startTime", new = "1 - l.startTime" } },
}

local CHASES = {
    { stuck = false, row = function(t) return { camOffset = 40 * math.exp(-3.5 * t) } end },
    { stuck = true, row = function(t) return { camOffset = 33 + 7 * t, yawRate = 130, camRate = 123, stickX = 1 } end },
    { stuck = true, row = function() return { camOffset = 40 } end },
    { stuck = false, row = function(t) return { camOffset = 33 + 30 * t, yawRate = 210, camRate = 180, mouseRaw = 3 } end },
    { stuck = false, row = function(t) return { camOffset = 33 + 30 * t, yawRate = 210, camRate = 180, mouseRaw = 0 / 0 } end },
    { stuck = false, row = function() return { camOffset = 40, yawRate = 100, camRate = 100, stickX = 0.8 } end },
}

H.property {
    name = "a camera is called stuck when it falls behind below its cap or stays off a steady back, not when it is outrun or steered",
    world = "probe", cases = 40,
    gen = function(r) return { fps = fps(r), chase = r:int(1, #CHASES) } end,
    check = function(w, c)
        local chase = CHASES[c.chase]
        chargeRun(w, 4, c.fps, chase.row)
        assert((logged(w, "camstuck ") ~= nil) == chase.stuck, "chase " .. c.chase .. ": " .. tostring(logged(w, "camstuck ")))
    end,
    breaks = {
        { file = CAMERA, old = "and rate < CAMSTUCK_MAX_RATE then", new = "then" },
        { file = CAMERA, old = "\n        or math.abs(r.yawRate) > CAMSTUCK_NOLOCK_MAX_YAW_RATE", new = "" },
    },
}

H.property {
    name = "the phase test keeps the scale of the charge's first frame, and logs flips only, a bounded number of them",
    world = "probe",
    gen = function(r) return { fps = fps(r), first = r:float(50, 90), flips = r:pick { 0, 1, 60 } } end,
    check = function(w, c)
        local threshold = math.min(c.first / 90, 1) * 20
        chargeRun(w, 3, c.fps, function(t)
            local inside = c.flips == 1 and t > 1 or c.flips == 60 and t > 0 and math.floor(t * 20) % 2 == 1
            return { camOffset = t == 0 and c.first or (inside and threshold - 1 or threshold + 1), stickX = 1 }
        end)
        local _, lines = logged(w, "camphase ")
        assert(lines == math.min(c.flips, 20), lines .. " lines for " .. c.flips .. " flips")
    end,
    breaks = {
        { file = CAMERA, old = "math.min(math.abs(c.camOffset0 or 0)", new = "math.min(math.abs(r.camOffset or 0)" },
        { file = CAMERA, old = "if p.phaseB == c.phaseB then return end", new = "" },
        { file = CAMERA, old = "if c.phaseLines >= CAMPHASE_MAX_LINES then return end", new = "" },
    },
}

local function thief(w, born)
    local real = { CharacterMovement = M.object { Velocity = M.vec(300), RequestedVelocity = M.vec(), MovementMode = 1 },
        anim = { Speed = 300, Time = 0.003 } }
    local a = M.object({}, "BP_CES1012_GemThief_C")
    return setmetatable(a, { __index = function(_, k)
        if real[k] and w.time < born + 1 then w.early = k end
        return real[k]
    end }), real
end

H.property {
    name = "a new character is left alone for its first second, and the level-wide sweep until it is asked for",
    world = "probe", cases = 20,
    gen = function(r) return { name = r:pick { "gemthief", "nanspeed" }, fps = fps(r), asked = r:bool() } end,
    check = function(w, c)
        local module = tracker(w, c.name)
        w.time = 5
        local actor = thief(w, c.asked and 5 or (c.name == "nanspeed" and math.huge or 5))
        if c.asked and c.name == "nanspeed" then module.toggle() end
        module.onNewObject(actor)
        for _ = 1, 2 * c.fps do
            module.update(row(w.time, 1 / c.fps, {}))
            w.time = w.time + 1 / c.fps
        end
        assert(not w.early, "read " .. tostring(w.early))
        assert(not logged(w, c.name .. " error"), logged(w, c.name .. " error"))
    end,
    breaks = {
        { file = GEM, old = "elseif r.time >= e.readyAt then", new = "else" },
        { file = NAN, old = "nextScan = time + GRACE", new = "nextScan = time" },
        { file = NAN, old = "local running = false", new = "local running = true" },
    },
}

H.property {
    name = "healing a poisoned animation waits for a finite velocity and then holds",
    world = "probe", cases = 20,
    gen = function(r) return { name = r:pick { "gemthief", "nanspeed" }, fps = fps(r), badFor = r:float(0.2, 1) } end,
    check = function(w, c)
        local module = tracker(w, c.name)
        local _, owner, index = H.upvalue(module.update, "HEAL")
        debug.setupvalue(owner, index, true)
        w.time = 5
        local actor, real = thief(w, 0)
        module.onNewObject(actor)
        if c.name == "nanspeed" then module.toggle() end
        while w.time < 9 do
            local bad = w.time > 6.5 and w.time < 6.5 + c.badFor
            real.CharacterMovement.Velocity = M.vec(bad and 0 / 0 or 300)
            if bad then real.anim.Speed = 0 / 0 end
            module.update(row(w.time, 1 / c.fps, {}))
            if logged(w, c.name .. " healed") then assert(real.anim.Speed == 300, "healed with " .. real.anim.Speed) end
            w.time = w.time + 1 / c.fps
        end
        assert(logged(w, c.name .. " healed"), "never healed")
    end,
    breaks = {
        { file = GEM, old = "finiteNumber(speed) and pcall(", new = "pcall(" },
        { file = NAN, old = "if HEAL and instance and finite(speed) and not", new = "if HEAL and instance and not" },
    },
}

local WALKERS = {
    { flagged = true, mode = 1, accel = 1000, speed = function() return 0 end },
    { flagged = false, mode = 1, accel = 1000, speed = function(t) return math.min(1000 * t, 200) end },
    { flagged = false, mode = 1, request = 200, speed = function() return 0 end },              -- a finished move's leftover request
    { flagged = false, mode = 6, speed = function() return 60 end },                            -- cruises far below its "max"
    { flagged = true, mode = 6, speed = function() return 0 end },
    { flagged = true, mode = 1, accel = 1000, speed = function(t) return math.min(50 * t, 60) end },
}

H.property {
    name = "a character is flagged when it wants to move and doesn't, not for a stale request or a slow custom mode",
    world = "probe", cases = 60,
    gen = function(r) return { fps = fps(r), walker = r:int(1, #WALKERS) } end,
    check = function(w, c)
        local stalls, case, dt = tracker(w, "stalls"), WALKERS[c.walker], 1 / c.fps
        local cmc = M.object { MaxWalkSpeed = 200, MaxCustomMovementSpeed = 600, MaxAcceleration = 1000, MovementMode = case.mode,
            RequestedVelocity = M.vec(case.request), Acceleration = M.vec(case.accel), Velocity = M.vec() }
        stalls.onNewObject(M.object({ CharacterMovement = cmc, K2_GetActorLocation = function() return M.vec() end }, "Enemy"))
        local pawn, prev = M.object {}, nil
        for i = 0, 2 * c.fps do
            local r = row(1 + i * dt, dt, {})
            cmc.Velocity = M.vec(case.speed(i * dt))
            if i == 2 * c.fps then cmc.MovementMode = 0 end
            stalls.update(r, prev, pawn)
            prev = r
        end
        assert(not logged(w, "stalls error"), logged(w, "stalls error"))
        assert((logged(w, "stall ") ~= nil) == case.flagged, "walker " .. c.walker .. ": " .. tostring(logged(w, "stall ")))
    end,
    breaks = {
        { file = STALLS, old = "((rx ~= 0 or ry ~= 0) and changed)", new = "(rx ~= 0 or ry ~= 0)" },
        { file = STALLS, old = "local slow = run.mode ~= 6 and", new = "local slow =" },
    },
}

H.property {
    name = "a glide has the press that started it and its own takeoff's wait, and drops are timed between frames",
    world = "probe",
    gen = function(r) return { fps = fps(r), ledge = r:bool() } end,
    check = function(w, c)
        local glide, dt = tracker(w, "glide"), 1 / c.fps
        w.time = 1
        glide.register()
        local pos, vel = M.vec(), M.vec()
        local character = M.object { CharacterMovement = { Velocity = vel }, K2_GetActorLocation = function() return pos end }
        w.state.pawnAddress = character:GetAddress()
        local ability = { get = function() return { OwnerCharacter = character } end }
        local function event(name, v) w.hooks[name](ability, v and { get = function() return v end }) end
        local prev = row(1, dt, {})
        if c.ledge then w.time = 0.2 end -- the wait is an earlier jump's: walking off a ledge starts none
        event("StartWaitForGlide", 0.3)
        w.time = 1
        glide.update(prev, nil, true)
        local pressed
        for i = 1, 3 * c.fps do
            w.time = 1 + i * dt
            pos.X, pos.Z = 300 * i * dt, -100 * i * dt
            if not pressed and i * dt >= 0.5 then
                pressed = w.time - 1
                event("OnStartGlide") -- its hook runs before that of the press it happened in
                event("OnGlideRequested")
            end
            local r = row(w.time, dt, { x = pos.X, z = pos.Z, mode = pressed and 5 or 3, speed = 300, vz = -100 })
            glide.update(r, prev, false)
            prev = r
        end
        glide.update(row(w.time + dt, dt, { x = pos.X, z = pos.Z }), prev, true)
        local line = assert(logged(w, "glide 1 "), "no glide line")
        H.near(value(line, "request") or math.huge, pressed, 0.001, "press")
        assert((value(line, "wait") == 0.3) == not c.ledge, line)
        local distance, time = logged(w, "glideair "):match("dist@%-200=([%d.]+)/([%d.]+)s")
        H.near(tonumber(distance), 600, 0.1, "distance 200 below takeoff")
        H.near(tonumber(time), 2, 0.001, "time 200 below takeoff")
    end,
    breaks = {
        { file = GLIDE, old = 'if e.event == "request" then handleEvent(e, r) end\n    end\n    for _, e in ipairs(pending) do\n        if e.event ~= "request" then handleEvent(e, r) end', new = "handleEvent(e, r)" },
        { file = GLIDE, old = "lastWait and lastWait.time >= base.time - 0.1 and lastWait or nil", new = "lastWait" },
        { file = GLIDE, old = "local f = (prev.z - level) / (prev.z - r.z)", new = "local f = 1" },
    },
}

H.property {
    name = "a jump does not end a super charge, landing without its movement attributes does",
    world = "probe", cases = 20,
    gen = function(r) return { mode = r:pick { 1, 3 }, stage = r:pick { -1, 0, 3 } } end,
    check = function(w, c)
        local supercharge = tracker(w, "supercharge")
        w.env.StaticFindObject = function() error("no ability system") end
        w.state.prevRow = { superStage = c.stage }
        local stage = supercharge.stage(M.object {}, row(1, 0.01, { mode = c.mode, maxAccel = 1000, maxWalkSpeed = 268.5 }))
        assert(stage == (c.mode == 3 and c.stage or nil), "stage " .. tostring(stage))
    end,
    breaks = {
        { file = "probe:trackers/supercharge.lua", old = 'if prev and prev.superStage and not isGrounded(r.mode) then return prev.superStage, "attributes" end', new = "" },
        { file = "probe:trackers/supercharge.lua", old = "prev.superStage and not isGrounded(r.mode) then", new = "prev.superStage then" },
    },
}
