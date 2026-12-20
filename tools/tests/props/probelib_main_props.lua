-- main.lua: what runs in which frame
local H = require("harness")
local P = require("probelib_model")
local MAIN = "probe:main.lua"

local REAL = { ["lib.log"] = true, ["config"] = true, ["lib.state"] = true, ["lib.mode"] = true, ["lib.profile"] = true, ["lib.util"] = true, ["lib.paths"] = true }

-- Loads main.lua with every module it uses replaced by one that counts its calls: w.calls["tools.replay.update"].
local function start(w)
    P.setup(w)
    local f = assert(io.open(H.root .. "/" .. H.roots.probe .. "main.lua", "rb"))
    local source = f:read("a")
    f:close()
    w.calls, w.running = {}, {}
    local modules = {}
    for var, module in source:gmatch('local (%w+) = [^\n]-require%("([%w%.]+)"%)') do modules[module] = var end
    for var, name in source:gmatch('local (%w+) = tracker%("(%w+)"%)') do modules["trackers." .. name] = var end
    for module, var in pairs(modules) do
        if not REAL[module] and module ~= "UEHelpers" then
            local stub = {}
            for member in source:gmatch("%f[%w]" .. var .. "%.([%a_]+)") do
                local key = module .. "." .. member
                if member == "CLASS" then stub[member] = "/Script/" .. module
                elseif member == "CLASSES" then stub[member] = {}
                else
                    stub[member] = function(...)
                        w.calls[key] = (w.calls[key] or 0) + 1
                        if member == "running" then return w.running[module] == true end
                        if w.on and w.on[key] then return w.on[key](...) end
                    end
                end
            end
            w.stubs[module] = stub
        end
    end
    w.commands = {}
    w.stubs["lib.cmd"].register = function(verb, handler) w.commands[verb] = handler end
    w.env.Key = setmetatable({}, { __index = function(_, k) return k end })
    w.env.RegisterKeyBind = function() end
    w.env.NotifyOnNewObject = function() end
    w.env.EngineTickAvailable = true
    w.env.LoopInGameThreadAfterFrames = function(_, fn) w.sample = fn end
    w.cmc = P.object(w, "CMC", { MaxSimulationTimeStep = 0.05 })
    w.pawn = P.object(w, "BP_Spyro_C", { CharacterMovement = w.cmc })
    w.pc = P.object(w, "PlayerController", { Pawn = w.pawn })
    w.gameTime = 10
    function w.statics:GetTimeSeconds() return w.gameTime end
    w.on = { ["lib.controller.get"] = function() return w.pc end }
    w.on["lib.row.build"] = function(_, _, cmc, _, time, prev)
        w.prev = prev
        return { time = time, dt = 1 / 30, mode = 1, simStep = cmc.MaxSimulationTimeStep }
    end
    w.on["lib.row.buildLite"] = function(_, _, _, _, time) return { time = time, dt = 1 / 30, lite = true } end
    w.require("main")
    function w.frame(paused)
        if not paused then w.gameTime = w.gameTime + 1 / 30 end
        w.sample()
        assert(not P.logged(w, "sample error"), P.logged(w, "sample error"))
    end
    function w.count(key) return w.calls[key] or 0 end
end

H.property {
    name = "the resume, the commands and a game swap run every frame: without a pawn, paused, or travelling",
    world = "probe",
    gen = function(r) return { pc = r:bool(), pawn = r:bool(), paused = r:bool() } end,
    check = function(w, c)
        start(w)
        w.frame()
        if not c.pawn then P.free(w.pawn) end
        if not c.pc then P.free(w.pc) end
        for _ = 1, 5 do w.frame(c.paused) end
        for _, key in ipairs({ "lib.resume.update", "lib.cmd.update", "lib.gameswap.update", "tools.padtake.tick" }) do
            assert(w.count(key) == 6, key .. " ran " .. w.count(key) .. " times in 6 frames")
        end
    end,
    breaks = { { file = MAIN, old = "resume.update() ", new = "if controller.get().Pawn:IsValid() then resume.update() end " } },
}

H.property {
    name = "an unattended run answers a prompt that pauses the world, but not the pause menu of a character switch",
    world = "probe",
    gen = function(r) return { tool = r:pick { "tools.worldtour.worldtour", "tools.scansweep", "tools.replay", "none" }, switching = r:bool(0.3) } end,
    check = function(w, c)
        start(w)
        w.running[c.tool], w.running["lib.playas"] = true, c.switching
        w.frame()
        for _ = 1, 5 do w.frame(true) end
        local answers = w.count("lib.dialogue.advance")
        assert((answers > 0) == (c.tool ~= "none" and not c.switching), answers .. " presses while paused")
        assert(w.count("lib.playas.update") == 6, "a character switch stops while paused")
    end,
    breaks = {
        { file = MAIN, old = "dialogue.advance()", new = "" },
        { file = MAIN, old = ") and not playas.running() then", new = ") then" },
        { file = MAIN, old = "playas.update(pawn, pc, cmc)", new = "if state.lastTime ~= UEHelpers.GetGameplayStatics():GetTimeSeconds(pawn) then playas.update(pawn, pc, cmc) end" },
    },
}

H.property {
    name = "a tracker that is off is never called, and replay mode runs no tracker at all",
    world = "probe",
    gen = function(r) return { mode = r:pick { "full", "replay", "off" } } end,
    check = function(w, c)
        start(w)
        local trackers = w.require("config").TRACKERS
        w.commands.mode(nil, { c.mode })
        for _ = 1, 5 do w.frame() end
        for key, n in pairs(w.calls) do
            local name = key:match("^trackers%.(%w+)%.")
            if name then assert(trackers[name] and c.mode == "full", key .. " ran " .. n .. " times in mode " .. c.mode) end
        end
        assert((w.count("tools.replay.update") > 0) == (c.mode ~= "off"), "the replay tool ran " .. w.count("tools.replay.update") .. " times")
        assert((w.count("lib.trace.writeRow") > 0) == (c.mode == "full"), "trace rows in mode " .. c.mode)
        assert(w.count("lib.cmd.update") == 5, "no way back from mode " .. c.mode)
    end,
    breaks = {
        { file = MAIN, old = [[disabled[key] = type(value) == "function" and noop or value]], new = "disabled[key] = value" },
        { file = MAIN, old = "cmd.update(setFpsCap) -- so", new = "-- so" },
    },
}

H.property {
    name = "a mode switch never hands a cut-down row to the trackers, nor freezes a running tool",
    world = "probe",
    gen = function(r) return { tool = r:pick { "tools.worldtour.worldtour", "tools.scansweep", "tools.minigame", "none" } } end,
    check = function(w, c)
        start(w)
        w.frame()
        w.running[c.tool] = true
        local status = w.commands.mode(nil, { "replay" })
        assert((status == "error") == (c.tool ~= "none"), "mode replay beside " .. c.tool .. ": " .. status)
        w.frame()
        w.commands.mode(nil, { "full" })
        w.frame()
        assert(not w.prev or not w.prev.lite, "full compares against a cut-down row")
    end,
    breaks = {
        { file = MAIN, old = "    state.prevRow = nil\n", new = "" },
        { file = MAIN, old = "(worldtour.running() or scansweep.running() or minigame.running())", new = "false" },
    },
}

H.property {
    name = "a substep shorter than a frame is put back to the engine's default",
    world = "probe",
    gen = function(r) return { step = r:pick { 0.05, 1 / 320, 1 / 60 } } end,
    check = function(w, c)
        start(w)
        w.cmc.MaxSimulationTimeStep = c.step
        w.frame()
        H.near(w.cmc.MaxSimulationTimeStep, 0.05, 1e-9, "MaxSimulationTimeStep")
    end,
    breaks = { { file = MAIN, old = "cmc.MaxSimulationTimeStep = DEFAULT_SIM_STEP", new = "" } },
}

local ACTIVITY = "probe:lib/activity.lua"
H.property {
    name = "the probe's activity check counts a moving player or a turning camera, never a player standing still",
    world = "probe",
    cases = 100,
    gen = function(r)
        local steps = {}
        for i = 1, r:int(2, 30) do
            steps[i] = { dx = r:int(0, 1) == 1 and r:int(0, 10) / 10 or r:int(3, 50), turn = r:int(0, 1) == 1 and r:int(3, 90) or 0 }
        end
        return { steps = steps }
    end,
    check = function(w, c)
        local clockNow = 1000
        w.env.os = setmetatable({ time = function() return clockNow end }, { __index = os })
        local a = w.require("lib.activity")
        a.state.last = 0
        local x, yaw, clock = 0, 0, 0
        a.observe({ x = 0, y = 0, z = 0 }, 0, clock)
        for i, s in ipairs(c.steps) do
            clock, clockNow = clock + 1, clockNow + 1
            local before = a.state.last
            -- Below the move threshold each step, but the player drifts: what counts is the distance from the last mark.
            x, yaw = x + s.dx, yaw + s.turn
            a.observe({ x = x, y = 0, z = 0 }, yaw, clock)
            local marked = a.state.last ~= before
            if s.turn >= 3 then assert(marked, "step " .. i .. ": a camera turn of " .. s.turn .. " was not counted") end
            if s.dx >= 3 then assert(marked, "step " .. i .. ": a move of " .. s.dx .. " was not counted") end
            if s.turn == 0 and s.dx == 0 then assert(not marked, "step " .. i .. ": standing still was counted") end
        end
        a.state.waitUntil = 0
        a.wait(30, "measuring")
        assert(a.line(clockNow):find(" measuring", 1, true) and a.state.waitUntil == clockNow + 30, "a wait is written with its reason")
    end,
    breaks = {
        { file = ACTIVITY, old = 'activity.busy("player moved")', new = "" },
        { file = ACTIVITY, old = "angle(yaw, s.yaw) >= TURN", new = "false" },
        { file = ACTIVITY, old = "p.x, p.y, p.z = loc.x, loc.y, loc.z", new = "" },
    },
}

H.property {
    name = "a level loading or a replay playing counts as activity, however still the player stands",
    world = "probe",
    cases = 40,
    gen = function(r) return { loading = r:int(0, 1) == 1, replaying = r:int(0, 1) == 1 } end,
    check = function(w, c)
        local clockNow = 1000
        w.env.os = setmetatable({ time = function() return clockNow end }, { __index = os })
        local a = w.require("lib.activity")
        a.state.last = 0
        a.sources(c.loading, c.replaying)
        local marked = a.state.last == clockNow
        assert(marked == (c.loading or c.replaying),
            string.format("loading %s, replaying %s: activity %s", tostring(c.loading), tostring(c.replaying), marked and "marked" or "not marked"))
    end,
    breaks = {
        { file = ACTIVITY, old = 'elseif replaying then activity.busy("a replay playing")', new = "" },
        { file = ACTIVITY, old = 'if loading then activity.busy("loading a level")', new = "if false then" },
    },
}
