-- tools/worldtour/drive.lua, arrive.lua, play.lua, worldtour.lua: docs/probe.md "World tour"
local H = require("harness")
local M = require("engine_model")
local DRIVE, ARRIVE = "probe:tools/worldtour/drive.lua", "probe:tools/worldtour/arrive.lua"
local PLAY, TOUR = "probe:tools/worldtour/play.lua", "probe:tools/worldtour/worldtour.lua"

-- The tour's modules on stand-ins for lib/*. w.talking, w.level, w.dropAt (x of a cliff) and w.actors steer the world.
local function tour(w)
    w.level, w.actors, w.logs, w.travels, w.scans, w.clock, w.reloads = "LS101", {}, {}, {}, 0, 0, 0
    w.stubs["lib.log"] = function(text, ...) w.logs[#w.logs + 1] = string.format(text, ...) end
    w.stubs["lib.paths"] = { modDir = "mod", stamp = "stamp" }
    w.stubs["lib.ground"] = { zAt = function(_, x, _, z) return not (w.dropAt and x > w.dropAt) and z or nil end }
    w.stubs["lib.levels"] = { current = function() return w.level, M.vec() end }
    w.stubs["lib.igc"] = { active = function() return w.talking end, close = function() end, forget = function() end }
    w.stubs["lib.invuln"] = { health = function() return 5 end, update = function() end, clear = function() end }
    w.stubs["lib.subworld"] = { character = function() return "Spyro" end }
    w.stubs["lib.gameswap"] = { begin = function(game) w.swappedTo = game; w.letGo() end, finished = function() end }
    w.stubs["lib.anim"] = { hold = function() return {} end, release = function() end,
        state = function() return { enemyState = "Idle", montage = "none" } end }
    w.held = { axes = {}, buttons = {} }
    w.stubs["lib.input"] = { BUTTONS = { jump = true, charge = true, flame = true }, apply = function() end,
        hold = function(axes) w.held.axes = axes end, clear = function() w.held.axes = {} end,
        press = function(b) w.held.buttons[b] = true end, release = function(b) w.held.buttons[b] = nil end }
    w.stubs["tools.routes"] = { place = function(s) return s.x, s.y, s.z end, load = function() end, all = function() return {} end }
    w.letGo = function() end
    w.stubs["tools.quicksave"] = { travelling = function() return false end, reloading = function() return false end,
        travel = function(_, level) w.letGo(); w.travels[#w.travels + 1] = level; return not w.noTravel end,
        request = function() w.letGo(); w.reloads = w.reloads + 1 end }
    w.env.os = setmetatable({ clock = function() return w.clock end, remove = function() end }, { __index = os })
    w.env.io = { open = function() return nil end }
    w.env.FindAllOf = function(class)
        w.scans = w.scans + 1
        return class == "PhasmidCharacter" and w.actors or {}
    end
    w.drive = w.require("tools.worldtour.drive")
    return w
end

local function actor(class, x, y, state)
    local a = M.object({ x = x or 0, y = y or 0, yaw = 0, CharacterMovement = {}, CustomTimeDilation = 1 }, class)
    function a:K2_GetActorLocation() return M.vec(self.x, self.y) end
    function a:GetActorForwardVector() return M.vec(math.cos(math.rad(self.yaw)), math.sin(math.rad(self.yaw))) end
    function a:K2_TeleportTo(to, rotation) self.x, self.y, self.yaw = to.X, to.Y, rotation.Yaw end
    function a:K2_SetActorRotation(rotation) self.yaw = rotation.Yaw end
    a.FalconEnemy = { BP_GetCurrentStateName = function() return { ToString = function() return state or "Idle" end } end }
    return a
end

local function controller()
    local pc = M.object { yaw = 0 }
    function pc:GetControlRotation() return { Yaw = self.yaw } end
    function pc:SetControlRotation(rotation) self.yaw = rotation.Yaw end
    return pc
end

local function row(pawn, dt, more)
    local r = { dt = dt, x = pawn.x, y = pawn.y, z = 0, yaw = pawn.yaw, mode = 1, speed = 0, camYaw = 0, camPitch = 0, camDist = 150, camHeight = 0 }
    for k, v in pairs(more or {}) do r[k] = v end
    return r
end

local function runOf(stop, more)
    stop.level, stop.note = stop.level or "LS101", stop.note or "BP_CES1_Gnorc_C"
    local run = { index = 1, elapsed = 0, samples = 0, nextSample = 0, settled = 0, step = { cap = 30, pass = 1, entry = { id = 1, stop = stop } } }
    for k, v in pairs(more or {}) do run[k] = v end
    return run
end

-- What the stick and buttons do in each situation; `walks` is whether the stick stays pushed.
local WALKS = {
    { script = "walk", distance = 300, speed = 200, walks = true },
    { script = "walk", distance = 90, speed = 200, walks = false },
    { script = "walk", distance = 250, speed = 0, walks = false },           -- against its collision
    { script = "walk", distance = 900, speed = 0, walks = true },
    { script = "walk", distance = 900, speed = 200, drop = 100, walks = false },
    { script = "enterPlay", distance = 90, speed = 200, walks = true },
    { script = "enterPlay", distance = 90, speed = 200, talking = true, walks = false },
    { script = "charge", distance = 60, speed = 0, walks = true },
    { script = "charge", distance = 900, speed = 400, drop = 100, walks = false },
    { script = "charge", distance = 80, speed = 400, drop = 150, walks = true }, -- the target is on this side of the drop
}

H.property {
    name = "he walks until he reaches his target, its collision, a conversation or a drop, a charge runs on to its target, and the buttons carry on",
    world = "probe", cases = #WALKS * 4,
    gen = function(r) return { case = WALKS[r:int(1, #WALKS)], angle = r:float(-60, 60) } end,
    check = function(w, c)
        tour(w)
        local s = c.case
        local pawn, target = actor("Spyro"), actor("BP_CES1_Gnorc_C")
        target.x, target.y = s.distance * math.cos(math.rad(c.angle)), s.distance * math.sin(math.rad(c.angle))
        w.dropAt, w.talking = s.drop, s.talking
        local run = runOf({ script = s.script }, { target = target, elapsed = 2 })
        w.drive.frame(run, pawn, controller(), { axes = { leftY = 1 }, hold = { "jump" } }, 0, row(pawn, 1 / 30, { speed = s.speed }))
        assert((next(w.held.axes) ~= nil) == s.walks, s.walks and "stopped walking" or "kept walking")
        assert(w.held.buttons.jump, "let go of the button")
    end,
    breaks = {
        { file = DRIVE, old = "local edgeAhead = (chase or not run.arrived) and atEdge(pawn, r)", new = "local edgeAhead = false" },
        { file = DRIVE, old = "or edge or blocked or reached or talking", new = "or edge or reached or talking" },
        { file = DRIVE, old = "(talks and TALK_ARRIVE or ARRIVE)", new = "ARRIVE" },
        { file = DRIVE, old = "if chase then blocked = false end", new = "" },
        { file = DRIVE, old = "local reached = not chase and distance", new = "local reached = distance" },
        { file = DRIVE, old = "edgeAhead and chase and distance > LOOK_AHEAD", new = "edgeAhead and chase" },
        { file = DRIVE, old = "for _, button in ipairs(phase.hold or {}) do", new = "for _, button in ipairs(not arrived and phase.hold or {}) do" },
    },
}

H.property {
    name = "the stick points at the target whichever way the camera faces",
    world = "probe",
    gen = function(r) return { camera = r:float(-180, 180), target = r:float(-180, 180), distance = r:float(110, 2000) } end,
    check = function(w, c)
        tour(w)
        local pawn, pc = actor("Spyro"), controller()
        pc.yaw = c.camera
        local target = actor("E", c.distance * math.cos(math.rad(c.target)), c.distance * math.sin(math.rad(c.target)))
        w.drive.frame(runOf({ script = "walk" }, { target = target }), pawn, pc, { axes = { leftY = 1 } }, 0, row(pawn, 1 / 30, { speed = 200 }))
        local stick = math.deg(math.atan(w.held.axes.leftX or 0, w.held.axes.leftY))
        H.near((c.camera + stick - c.target + 180) % 360 - 180, 0, 1e-3, "degrees off the target")
    end,
    breaks = { { file = DRIVE, old = "loc.X - r.x)) - yaw)", new = "loc.X - r.x)))" } },
}

H.property {
    name = "a stop is sent at the nearest living one of its kind, and only the other enemies near it are slowed, and only while they live",
    world = "probe",
    gen = function(r)
        local list = {}
        for i = 1, r:int(2, 10) do
            list[i] = { class = r:pick { "BP_CES1_Gnorc_C", "BP_CES2_Ram_C", "BP_CNS3_Npc_C" }, x = r:int(10, 5000), dead = r:bool(0.3), freed = r:bool(0.3) }
        end
        return { list = list }
    end,
    check = function(w, c)
        tour(w)
        local nearest
        for i, a in ipairs(c.list) do
            w.actors[i] = actor(a.class, a.x, 0, a.dead and "LaunchToDeath" or "Idle")
            if a.class == "BP_CES1_Gnorc_C" and not a.dead then nearest = math.min(nearest or math.huge, a.x) end
        end
        local target, others = w.drive.findTarget(actor("Spyro"), { note = "BP_CES1_Gnorc_C" }, 0, 0)
        assert((target and target.x) == nearest, "sent at the one " .. tostring(target and target.x) .. " away")
        local frozen = w.drive.freeze(others)
        assert(not target or target.CustomTimeDilation == 1, "the target is slowed")
        for i, a in ipairs(w.actors) do
            local dilation = a.CustomTimeDilation
            assert(dilation > 0, "a zero time step")
            if c.list[i].class == "BP_CNS3_Npc_C" then assert(dilation == 1, "an NPC is slowed") end
            if c.list[i].freed then
                a.valid = false
                a.CustomTimeDilation = nil
                setmetatable(a, { __newindex = function() w.touched = true end })
            end
        end
        w.drive.thaw(frozen)
        assert(not w.touched, "touched a freed actor")
        for i, a in ipairs(w.actors) do assert(c.list[i].freed or a.CustomTimeDilation == 1, "left slowed") end
    end,
    breaks = {
        { file = DRIVE, old = "if not dead and (not bestDist", new = "if (not bestDist" },
        { file = DRIVE, old = "if not best or actor:GetAddress() ~= best:GetAddress() then", new = "if true then" },
        { file = DRIVE, old = "BYSTANDER_DILATION = 0.05", new = "BYSTANDER_DILATION = 0" },
        { file = DRIVE, old = "if entry.actor:IsValid() then pcall", new = "if true then pcall" },
    },
}

H.property {
    name = "a level that keeps the input is loaded again twice, then given up on",
    world = "probe",
    check = function(w)
        tour(w)
        local arrive = w.require("tools.worldtour.arrive")
        local pawn = actor("Spyro")
        local run = runOf { script = "walk", x = 0, y = 0, z = 0, yaw = 0, ctrlPitch = 0 }
        for _ = 1, 3 do
            run.lockedStops = arrive.LOCKED_STOPS
            arrive.start(run, pawn, controller(), {})
        end
        assert(#w.travels == 2, #w.travels .. " reloads")
        assert(run.phase == "next" and run.skipLevel == "LS101", "plays on with the input gone")
    end,
    breaks = {
        { file = ARRIVE, old = "if locked and run.reloads >= MAX_RELOADS then", new = "if false then" },
        { file = ARRIVE, old = "        run.skipLevel = stop.level\n        run.phase = \"next\" --", new = "        run.phase = \"next\" --" },
    },
}

H.property {
    name = "another game is entered through its game select, another level by travelling, and nothing of the old level is kept",
    world = "probe",
    gen = function(r) return { from = r:pick { "LS101", "LS205" }, to = r:pick { "LS102", "LS204", "LS301" } } end,
    check = function(w, c)
        tour(w)
        w.level = c.from
        local run = runOf({ level = c.to, script = "walk" }, { target = {}, targetHeld = {}, frozen = {} })
        function w.letGo() assert(not (run.target or run.targetHeld or run.frozen), "still holds on to the level's actors") end
        w.require("tools.worldtour.arrive").start(run, actor("Spyro"), controller(), {})
        if c.from:sub(3, 3) == c.to:sub(3, 3) then
            assert(w.travels[1] == c.to and not w.swappedTo, "did not travel")
        else
            assert(w.swappedTo == tonumber(c.to:sub(3, 3)) and #w.travels == 0, "travelled into another game")
        end
    end,
    breaks = {
        { file = ARRIVE, old = "if want and have and want ~= have then", new = "if false then" },
        { file = ARRIVE, old = "        letGo(run)\n        if not quicksave", new = "        if not quicksave" },
        { file = ARRIVE, old = "        letGo(run)\n        switchGame(want)", new = "        switchGame(want)" },
    },
}

H.property {
    name = "he is only teleported out of a conversation that will not end, and a hit's victims are put back before the next attack",
    world = "probe",
    gen = function(r) return { ends = r:pick { 0, 5, 1000 }, script = r:pick { "walk", "flame", "charge" }, dirty = r:bool() } end,
    check = function(w, c)
        tour(w)
        local arrive, pawn = w.require("tools.worldtour.arrive"), actor("Spyro", 7, 7)
        local run = runOf({ script = c.script, x = 900, y = 0, z = 0, yaw = 0, ctrlPitch = 0 }, { dirty = c.dirty })
        while run.phase ~= "settle" do
            w.talking = w.clock < c.ends
            if run.phase == "refresh" then arrive.refresh(run, pawn, controller(), {}) else arrive.start(run, pawn, controller(), {}) end
            w.clock = w.clock + 0.5
            assert(w.clock < 60, "never teleported")
            assert(pawn.x == 7 or not w.talking or w.clock > 30, "teleported out of a conversation")
        end
        assert(w.reloads == ((c.dirty and c.script ~= "walk") and 1 or 0), w.reloads .. " enemy reloads")
    end,
    breaks = {
        { file = ARRIVE, old = "if igc.active(stop.level) then", new = "if false then" },
        { file = ARRIVE, old = "if now < run.clearing then", new = "if true then" },
        { file = ARRIVE, old = "if run.dirty and scripts.approach(stop.script) then", new = "if false then" },
        { file = ARRIVE, old = "if run.dirty and scripts.approach(stop.script) then", new = "if run.dirty then" },
    },
}

local function player(w)
    tour(w)
    w.stubs["tools.worldtour.plan"] = { saveProgress = function() end }
    w.stubs["tools.worldtour.samples"] = { due = function() end, take = function() end }
    return w.require("tools.worldtour.play")
end

H.property {
    name = "a script starts on its spot with his feet on the ground, or not at all",
    world = "probe",
    gen = function(r) return { landsAt = r:float(0, 6), arrivesAt = r:float(0, 6), dt = 1 / r:int(30, 320) } end,
    check = function(w, c)
        local play, pawn = player(w), actor("Spyro")
        local run = runOf({ script = "walk" }, { phase = "settle", spot = { x = 3000, y = 0, z = 0 } })
        local t = 0
        while run.phase == "settle" do
            t = t + c.dt
            pawn.x = t >= c.arrivesAt and 3000 or 0
            play.settle(run, row(pawn, c.dt, { mode = t < c.landsAt and 3 or 1 }), pawn, controller(), {})
            assert(t < 7, "settles for ever")
        end
        local ready = math.max(c.landsAt, c.arrivesAt, 1)
        if run.phase == "play" then assert(t >= ready - 1e-6 and run.x0 == 3000, "started early") else assert(ready > 4 - 2 * c.dt, "dropped a good stop") end
    end,
    breaks = {
        { file = PLAY, old = "if run.spot then\n        local dx", new = "if false then\n        local dx" },
        { file = PLAY, old = "if r.mode == 3 then\n        if run.settled", new = "if false then\n        if run.settled" },
    },
}

-- Plays the stop until its phase leaves "play"; moves(t) is his speed. Returns the seconds it lasted.
local function playOut(w, play, run, pawn, moves, more)
    local t, dt, pc = 0, 1 / 30, controller()
    run.phase, run.x0, run.y0, run.z0 = "play", pawn.x, pawn.y, 0
    while run.phase == "play" do
        play.step(run, pawn, pc, {}, row(pawn, dt, { speed = moves(t), camDist = more and more.camDist }))
        t = t + dt
        assert(t < 60, "plays for ever")
    end
    return t
end

H.property {
    name = "a Spyro who never moved ends his stop as locked, one who hit a wall or has a lead stop's ability to show plays it out",
    world = "probe", cases = 60,
    gen = function(r) return { who = r:pick { "free", "wall", "held", "lead", "cinematic" }, script = r:pick { "charge", "glide" }, before = r:int(0, 1) } end,
    check = function(w, c)
        local play, scripts = player(w), w.require("tools.worldtour.scripts")
        local run = runOf({ script = c.script }, { lockedStops = c.before })
        run.step.measure = c.who == "lead"
        local t = playOut(w, play, run, actor("Spyro"), function(t)
            return (c.who == "free" or c.who == "wall" and t < 0.8) and 200 or 0
        end, { camDist = c.who == "cinematic" and 2900 or 150 })
        local cut = c.who == "held" or c.who == "cinematic"
        assert((t < scripts.duration(c.script)) == cut, c.who .. " played for " .. t)
        local locked = c.who == "cinematic" and 3 or c.who == "held" and c.before + 1 or 0
        assert(c.who == "cinematic" and run.lockedStops >= 2 or run.lockedStops == locked, c.who .. " leaves " .. run.lockedStops .. " locked stops")
    end,
    breaks = {
        { file = PLAY, old = "(r.camDist or 0) > CINEMATIC_CAM_DIST then", new = "false then" },
        { file = PLAY, old = "if run.step.measure then", new = "if false then" },
        { file = PLAY, old = "elseif run.everMoved then", new = "elseif false then" },
    },
}

H.property {
    name = "each stop's line says the framerate that stop ran at",
    world = "probe",
    gen = function(r) return { first = r:int(30, 320), second = r:int(30, 320) } end,
    check = function(w, c)
        local play, run, pawn, pc = player(w), runOf({ script = "flame" }), actor("Spyro"), controller()
        local function stop(fps)
            run.phase, run.elapsed, run.x0, run.y0, run.z0 = "play", 0, 0, 0, 0
            while run.phase == "play" do play.step(run, pawn, pc, {}, row(pawn, 1 / fps)) end
            assert(w.logs[#w.logs]:find("ran at " .. fps .. " FPS", 1, true), w.logs[#w.logs])
        end
        stop(c.first)
        stop(c.second)
        -- A kill retry that ends in a skipped stop, before the next one.
        run.phase, run.elapsed = "play", 0
        play.step(run, pawn, pc, {}, row(pawn, 1))
        run.phase, run.settled = "settle", 1000
        play.settle(run, row(pawn, 1 / 30, { mode = 3 }), pawn, pc, {})
        assert(run.phase == "next", "the stop over a drop was not skipped")
        stop(c.first)
    end,
    breaks = {
        { file = PLAY, old = "run.playFrames, run.playTime = nil, nil\n", new = "" },
        { file = PLAY, old = "run.playFrames, run.playTime, run.phase = nil, nil, \"next\"", new = "run.phase = \"next\"" },
    },
}

H.property {
    name = "only a stop that pushes the stick can clear the locked count",
    world = "probe",
    gen = function(r) return { script = r:pick { "flame", "hop", "jump", "idle", "walk" } } end,
    check = function(w, c)
        local run = runOf({ script = c.script }, { lockedStops = 1 })
        playOut(w, player(w), run, actor("Spyro"), function() return c.script == "walk" and 200 or 0 end)
        assert(run.lockedStops == (c.script == "walk" and 0 or 1), run.lockedStops .. " locked stops after " .. c.script)
    end,
    breaks = { { file = PLAY, old = "elseif scripts.walks(entry.stop.script) then", new = "else" } },
}

H.property {
    name = "a stop waits for the conversation it started, up to a limit",
    world = "probe", cases = 30,
    gen = function(r) return { ends = r:float(7, 60) } end,
    check = function(w, c)
        local run, play = runOf({ script = "walk" }), player(w)
        local length = w.require("tools.worldtour.scripts").duration("walk")
        local t = playOut(w, play, run, actor("Spyro"), function(t) w.talking = t < c.ends return 200 end)
        H.near(t, math.min(c.ends, length + 25), 0.2, "stop length")
    end,
    breaks = { { file = PLAY, old = "if igc.active(level) then\n        igc.close(pc, pawn, level) --", new = "if false then\n        igc.close(pc, pawn, level) --" } },
}

H.property {
    name = "a kill stop tries its whole plan from wherever the last try left him, and the next pass starts the plan over",
    world = "probe", cases = 20,
    gen = function(r) return { drift = r:float(0, 1500), script = r:pick { "killFlame", "killCharge" } } end,
    check = function(w, c)
        local play = player(w)
        local pawn, target = actor("Spyro", -100), actor("BP_CES1_Gnorc_C")
        local order = { c.script, "killFlame", "killCharge" }
        local run = runOf({ script = order[1], killPlan = order, killMethod = "none" }, { target = target, phase = "settle", spot = { x = -100, y = 0, z = 0 } })
        local tried, t, pc, dt = { order[1] }, 0, controller(), 1 / 30
        while run.phase ~= "next" do
            local was = run.step.entry.stop.script
            local try = run.killTry or 1
            if run.phase == "settle" then play.settle(run, row(pawn, dt), pawn, pc, {})
            elseif run.phase == "approach" then play.approach(run, pawn, pc, {}, row(pawn, dt))
            else play.step(run, pawn, pc, {}, row(pawn, dt, { speed = 200 })) end
            if (run.killTry or 1) > try then tried[#tried + 1] = run.step.entry.stop.script end
            if run.phase == "play" and run.elapsed > 1 and not run.drifted then pawn.x, run.drifted = pawn.x - c.drift, true end
            if run.phase == "settle" then run.drifted = nil end
            t = t + dt
            assert(t < 120, "never ends, in " .. run.phase .. " of " .. was)
        end
        assert(table.concat(tried, ",") == table.concat(order, ","), "tried " .. table.concat(tried, ","))
        assert(run.step.entry.stop.script == order[1], "the next pass starts with " .. run.step.entry.stop.script)
    end,
    breaks = {
        { file = PLAY, old = 'run.spot = { x = r.x, y = r.y, z = r.z }\n    run.phase, run.settled = "settle", SETTLE\n    return true', new = 'run.phase, run.settled = "settle", SETTLE\n    return true' },
        { file = PLAY, old = "stop.script = stop.killPlan[1]", new = "" },
    },
}

H.property {
    name = "an attack starts within reach of its target and facing it, behind it when its front is armoured",
    world = "probe",
    gen = function(r) return { script = r:pick { "flame", "killFlameBack" }, x = r:float(-900, 900), y = r:float(200, 900), yaw = r:float(-180, 180), facing = r:float(-180, 180) } end,
    check = function(w, c)
        local play = player(w)
        local pawn, target, pc = actor("Spyro", c.x, c.y), actor("BP_CES1_Gnorc_C"), controller()
        pawn.yaw, target.yaw = c.yaw, c.facing
        local run = runOf({ script = c.script }, { target = target, phase = "approach", approachFor = 0, approachStalled = 0 })
        for _ = 1, 600 do -- he is never able to walk, so he has to be put there
            if run.phase ~= "approach" then break end
            play.approach(run, pawn, pc, {}, row(pawn, 1 / 30))
        end
        local dx, dy = pawn.x - target.x, pawn.y - target.y
        assert(run.phase == "settle" and math.sqrt(dx * dx + dy * dy) <= 140, "out of reach")
        H.near((pawn.yaw - math.deg(math.atan(-dy, -dx)) + 180) % 360 - 180, 0, 12, "degrees off the target")
        if c.script == "killFlameBack" then
            local forward = target:GetActorForwardVector()
            assert(forward.X * dx + forward.Y * dy < 0, "flames its armour")
        end
    end,
    breaks = {
        { file = PLAY, old = 'local behind = entry.stop.script == "killFlameBack"', new = "local behind = false" },
        { file = PLAY, old = "if distance <= want and facing <= APPROACH_FACING and grounded and level then", new = "if distance <= 400 then" },
    },
}

H.property {
    name = "watching a target for a hit costs one walk of the object array per stop",
    world = "probe", cases = 1,
    check = function(w)
        local play, pawn, target = player(w), actor("Spyro", -100), actor("BP_CES1_Gnorc_C")
        local run = runOf({ script = "flame" }, { target = target, approached = true, settled = 1 })
        play.settle(run, row(pawn, 1 / 30), pawn, controller(), {})
        playOut(w, play, run, pawn, function() return 0 end)
        assert(w.scans <= 1, w.scans .. " walks")
    end,
    breaks = { { file = PLAY, old = "healthOf(run.hitSet)\n    if health", new = "healthOf(healthSetOf(run.target))\n    if health" } },
}

H.property {
    name = "the stops of a level or game given up on are retired in one frame, and the cap is set once per level and pass",
    world = "probe",
    gen = function(r)
        local steps = {}
        for level = 1, 3 do
            for cap = 1, 2 do
                for _ = 1, r:int(1, 30) do steps[#steps + 1] = { level = "LS" .. level .. "01", cap = cap * 30 } end
            end
        end
        return { steps = steps, game = r:bool(), lost = r:int(1, 3) }
    end,
    check = function(w, c)
        tour(w)
        local steps, starts, caps, changes = {}, 0, 0, 0
        for i, s in ipairs(c.steps) do
            steps[i] = { cap = s.cap, entry = { id = i, stop = { level = s.level, script = "walk", note = "n" } } }
            local was = c.steps[i - 1]
            if not was or was.cap ~= s.cap or was.level ~= s.level then changes = changes + 1 end
        end
        w.stubs["tools.worldtour.plan"] = { stops = function() return steps end, use = function() end, savedIndex = function() return 1 end,
            caps = function() return { 30, 60 } end, build = function() return steps end, saveProgress = function() end, forgetProgress = function() w.done = true end }
        w.stubs["tools.worldtour.play"], w.stubs["tools.worldtour.review"] = {}, {}
        w.stubs["tools.worldtour.samples"] = { CSV = "csv" }
        w.stubs["tools.worldtour.arrive"] = { start = function(run)
            starts = starts + 1
            run.phase = "next"
            if run.step.entry.stop.level == "LS" .. c.lost .. "01" then
                if c.game then run.skipGame = c.lost else run.skipLevel = run.step.entry.stop.level end
            end
        end }
        local worldtour = w.require("tools.worldtour.worldtour")
        worldtour.toggle()
        local expected, lost = 0, false
        for _, s in ipairs(c.steps) do
            local here = s.level == "LS" .. c.lost .. "01"
            if not (here and lost) then expected = expected + 1 end
            lost = lost or here
        end
        for _ = 1, expected + 1 do worldtour.update(actor("Spyro"), controller(), {}, { dt = 1 / 320 }, function() caps = caps + 1 end) end
        assert(w.done, "still retiring stops a frame at a time")
        assert(starts == expected, starts .. " stops started, not " .. expected)
        assert(caps <= changes, caps .. " cap changes for " .. changes .. " levels and passes")
    end,
    breaks = {
        { file = TOUR, old = "while run.step and givenUp(run.step) do", new = "if run.step and givenUp(run.step) then" },
        { file = TOUR, old = "if not was or was.cap ~= now.cap or was.entry.stop.level ~= now.entry.stop.level then", new = "if true then" },
    },
}
