-- The mod's libraries and the fixes that patch level assets: docs/findings/frame-spikes.md, fire-dragon.md, druid-energize.md,
-- flame-breath.md
local H = require("harness")
local M = require("engine_model")
local LOOKUP, ENGINE, MAIN = "mod:lib/lookup.lua", "mod:lib/engine.lua", "mod:main.lua"

H.property {
    name = "an object that is not loaded is searched for a bounded number of times, never in frames close together",
    world = "mod", cases = 30,
    gen = function(r) return { created = r:int(0, 3), level = r:bool() } end,
    check = function(w, c)
        M.mod(w)
        local lookup, searches, frame, last = w.require("lib.lookup"), 0, 0, -1000
        w.env.StaticFindObject = function()
            assert(frame - last >= 60, "searched again after " .. frame - last .. " frames")
            searches, last = searches + 1, frame
            return nil
        end
        local state = { lookups = 1, retryIn = 0, path = "/A.A_C:F", class = "A_C" }
        lookup.watch("/Script/X", "A_C", state)
        lookup.start()
        for creation = 0, c.created do
            if creation > 0 then last = -1000 w.created["/Script/X"](M.object({}, "A_C")) w.created["/Script/X"](M.object({}, "B_C")) end
            for _ = 1, 2000 do
                frame = frame + 1
                if c.level then lookup.hookLevelFunction(state, print, "x") else lookup.registerBlueprintHook(state, "/A", print, print, "x") end
            end
        end
        H.near(searches, 1 + 10 * c.created, 0, "searches")
    end,
    breaks = {
        { file = LOOKUP, old = "    state.lookups = state.lookups - 1\n", new = "" },
        { file = LOOKUP, old = "    state.retryIn = RETRY_FRAMES\n", new = "" },
        { file = LOOKUP, old = "if ok then startLookups(names[name]) end", new = "" },
    },
}

H.property {
    name = "every fix that waits for the same Blueprint gets lookups when it loads",
    world = "mod", cases = 5,
    gen = function(r) return { states = r:int(2, 4) } end,
    check = function(w, c)
        M.mod(w)
        local lookup, states = w.require("lib.lookup"), {}
        for i = 1, c.states do
            states[i] = { lookups = 0, retryIn = 0 }
            lookup.watch("/Script/X", "A_C", states[i])
        end
        lookup.start()
        w.created["/Script/X"](M.object({}, "A_C"))
        for i, state in ipairs(states) do assert(state.lookups > 0, "fix " .. i .. " was forgotten") end
    end,
    breaks = { { file = LOOKUP, old = "    states[#states + 1] = state\n", new = "    states[1] = state\n" } },
}

H.property {
    name = "a level function is hooked once per load, and a RegisterHook that fails while loading is tried again",
    world = "mod", cases = 30,
    gen = function(r) return { loads = r:int(1, 4), failures = r:int(0, 5) } end,
    check = function(w, c)
        M.mod(w)
        local lookup, hooks, reported, failing, fn = w.require("lib.lookup"), 0, 0, 0, nil
        w.env.StaticFindObject = function() return fn end
        w.env.RegisterHook = function()
            if failing > 0 then failing = failing - 1 error("UFunction::Func 0x0") end
            hooks = hooks + 1
        end
        local target = { lookups = 1, retryIn = 0, path = "/A.A_C:F", class = "A_C" }
        lookup.watch("/Script/X", "A_C", target)
        lookup.start()
        for _ = 1, c.loads do
            fn, failing = M.object {}, c.failures
            for _ = 1, 2 do -- a second object of that name loads with it
                w.created["/Script/X"](M.object({}, "A_C"))
                for _ = 1, 1000 do
                    if lookup.hookLevelFunction(target, print, "x") == "hooked" then reported = reported + 1 end
                end
            end
        end
        H.near(hooks, 1, 0, "hooks")
        H.near(reported, c.loads, 0, "loads reported")
    end,
    breaks = {
        { file = LOOKUP, old = "    target.lookups = math.max(target.lookups, 1)\n", new = "    target.lookups = 0\n" },
        { file = LOOKUP, old = "if address == target.hooked then target.lookups = 0 return nil end", new = "" },
        { file = LOOKUP, old = "    local address = fn:GetAddress()\n", new = "    local address = 1\n" },
    },
}

-- UE4SS keeps Blueprint callbacks by path: they outlive the function object, and every RegisterHook adds one.
H.property {
    name = "a level hook runs its callback exactly once per call after every further load of its level",
    world = "mod", cases = 40,
    gen = function(r)
        return { fix = r:pick { "balloon", "barrelspin", "buzz", "dragon", "lizard", "sandblock", "sheila" }, loads = r:int(2, 5), failures = r:int(0, 3) }
    end,
    check = function(w, c)
        M.mod(w)
        local callbacks, functions, failing, loaded = {}, {}, {}, false
        w.env.StaticFindObject = function(path)
            if not loaded then return nil end
            functions[path] = functions[path] or M.object {}
            return functions[path]
        end
        w.env.RegisterHook = function(path)
            failing[path] = (failing[path] or c.failures) - 1
            if failing[path] >= 0 then error("UFunction::Func 0x0") end
            callbacks[path] = (callbacks[path] or 0) + 1
        end
        local fix = w.require("fixes." .. c.fix)
        local watched = H.upvalue(w.require("lib.lookup").watch, "watched")
        w.require("lib.lookup").start()
        for load = 1, c.loads do
            functions, failing, loaded = {}, {}, true
            for class, names in pairs(watched) do
                for name in pairs(names) do w.created[class](M.object({}, name)) end
            end
            for _ = 1, 1000 do w.frame() fix.update() end
            assert(next(functions), "never looked for its function")
            for path in pairs(functions) do H.near(callbacks[path] or 0, 1, 0, "callbacks of " .. path .. " after load " .. load) end
        end
    end,
    breaks = {
        { file = LOOKUP, old = "    if callbacks[callback] then return \"kept\" end\n", new = "" },
        { file = LOOKUP, old = "    RegisterHook(path, callback, post)\n    callbacks[callback] = true\n    registered[path] = callbacks\n",
            new = "    callbacks[callback] = true\n    registered[path] = callbacks\n    RegisterHook(path, callback, post)\n" },
        { file = "mod:fixes/balloon.lua", old = "pcall(lookup.registerOnce, ", new = "pcall(RegisterHook, " },
        { file = "mod:fixes/dragon.lua", old = "pcall(lookup.registerOnce, ", new = "pcall(RegisterHook, " },
    },
}

H.property {
    name = "the controller is searched for at most once every 30 frames, and movement follows the pawn asked about",
    world = "mod", cases = 30,
    gen = function(r) return { frames = r:int(50, 400) } end,
    check = function(w, c)
        M.mod(w)
        local searches, pc = 0, M.object {}
        pc.valid = false
        w.stubs.UEHelpers.GetPlayerController = function() searches = searches + 1 return pc end
        for _ = 1, c.frames do w.engine.getPlayerController() end
        assert(searches <= c.frames / 30 + 1, searches .. " searches")
        pc.valid = true
        for _ = 1, 40 do w.engine.getPlayerController() end
        local found = searches
        for _ = 1, 40 do assert(w.engine.getPlayerController() == pc) end
        assert(searches == found, "searched with a valid controller")
        local spyro, sheila = M.object { CharacterMovement = M.object {} }, M.object { CharacterMovement = M.object {} }
        for _, p in ipairs { spyro, sheila, spyro } do assert(w.engine.characterMovement(p) == p.CharacterMovement, "another pawn's movement") end
        spyro.CharacterMovement.valid = false
        spyro.CharacterMovement = M.object {}
        assert(w.engine.characterMovement(spyro) == spyro.CharacterMovement, "a freed movement component")
    end,
    breaks = {
        { file = ENGINE, old = "        controllerRetryIn = CONTROLLER_RETRY_FRAMES\n", new = "" },
        { file = ENGINE, old = "cachedMovementPawn == address and cachedMovement:IsValid()", new = "cachedMovement:IsValid()" },
        { file = ENGINE, old = "cachedMovementPawn == address and cachedMovement:IsValid()", new = "cachedMovementPawn == address" },
    },
}

H.property {
    name = "a reused out-param never answers with the last call's value",
    world = "mod",
    check = function(w)
        M.mod(w)
        local spyro = w.require("lib.spyro")
        assert(spyro.isCharging(M.object { IGetIsCharging = function(_, out) out.IsCharging = true end }) == true)
        assert(spyro.isCharging(M.object { IGetIsCharging = function() return false end }) == false)
        assert(not pcall(spyro.isCharging, M.object { IGetIsCharging = function() end }), "answered without an answer")
    end,
    breaks = { { file = "mod:lib/spyro.lua", old = "    out.IsCharging = nil", new = "    local _ = nil" } },
}

H.property {
    name = "a fix that errors is undone and dropped, and the others keep running",
    world = "mod", cases = 20,
    gen = function(r) return { at = r:int(1, 50) } end,
    check = function(w, c)
        local ran, undone, frame, tick = 0, 0, 0, nil
        M.mod(w)
        setmetatable(w.stubs, { __index = function(_, name)
            if name == "fixes.camera" then return { centering = { name = "c", update = print }, switch = { name = "s", update = print } } end
            if name == "fixes.walking" then
                return { name = "bad", enabled = true, update = function() frame = frame + 1 assert(frame ~= c.at) end, disable = function() undone = undone + 1 end }
            end
            if name == "fixes.jump" then return { name = "good", enabled = true, update = function() ran = ran + 1 end } end
            if name:find("^fixes%.") then return { name = name, enabled = false } end
        end })
        w.pc = M.object { Pawn = M.object { CharacterMovement = M.object { MovementMode = 1, Velocity = M.vec() } } }
        w.env.EngineTickAvailable = true
        w.env.LoopInGameThreadAfterFrames = function(_, callback) tick = callback end
        w.require("main")
        for _ = 1, 100 do tick() end
        assert(ran == 100, "the others stopped")
        assert(frame == c.at and undone == 1, "the failed fix ran on")
    end,
    breaks = {
        { file = MAIN, old = "    fix.failed = true\n", new = "" },
        { file = MAIN, old = "    if fix.disable then pcall(fix.disable, ctx, err) end\n", new = "" },
    },
}

H.property {
    name = "the druid's Energize notify fires on every frame grid before the cast starts blending out",
    world = "mod",
    gen = function(r) return { fps = r:pick { 30, 60, 120, 144, 240, r:int(31, 500) }, late = r:int(0, 2) } end,
    check = function(w, c)
        M.mod(w)
        local notify = { NotifyName = { ToString = function() return "Energize" end }, LinkValue = 0.25089103, TriggerTimeOffset = 0 }
        local loaded, looks = false, 0
        local montage = M.object { Notifies = setmetatable({}, { __index = function(_, k)
            if k == "GetArrayNum" then return function() return loaded and 1 or 0 end end
            return loaded and notify or nil
        end }) }
        w.env.StaticFindObject = function() looks = looks + 1 loaded = looks > c.late return montage end
        local fix = w.require("fixes.druid")
        for _ = 1, 600 do fix.update() end
        local fires, t = notify.LinkValue + notify.TriggerTimeOffset, 0
        repeat t = t + 1 / c.fps until t >= 0.25 - 1e-9
        assert(fires <= t, "the cast ends before the notify")
        H.near(math.ceil(fires * 30), 8, 0, "30 FPS frame it fires on")
    end,
    breaks = {
        { file = "mod:fixes/druid.lua", old = "local DRUID_FIXED_NOTIFY_TIME = 0.24986279", new = "local DRUID_FIXED_NOTIFY_TIME = 0.25089" },
        { file = "mod:fixes/druid.lua", old = "if montage.Notifies:GetArrayNum() == 0 then fix.lookups = math.max(fix.lookups, 1) return end", new = "if montage.Notifies:GetArrayNum() == 0 then return end" },
    },
}

H.property {
    name = "each fire dragon segment trails its leader as far as at 30 FPS, and is handed back after an error",
    world = "mod", cases = 20,
    gen = function(r) return { fps = r:int(60, 400), segments = r:int(2, 6) } end,
    check = function(w, c)
        M.mod(w)
        local fix, dt, speed = w.require("fixes.dragon"), 1 / c.fps, 600
        fix.update()
        local segments = {}
        local head = M.object { x = 0, Mesh = { K2_AddRelativeLocation = M.mover(function() end) } }
        for i = 1, c.segments do
            local segment = M.object { x = -100 * i, IsAlive_0 = true }
            segment.DragonSineMovement = { bAlive = true, MoveUpdate = function(self, delta, leader)
                if not self.bAlive then return end
                for _ = 1, 2 do segment.x = segment.x + (leader.x - segment.x) * 4 * delta end
            end }
            segments[i] = segment
        end
        head.BodySegments = setmetatable({ GetArrayNum = function() return c.segments end }, { __index = segments })
        for _ = 1, 4 * c.fps do
            head.x = head.x + speed * dt
            local leader = head
            for _, s in ipairs(segments) do s.DragonSineMovement:MoveUpdate(math.max(dt, 0.033), leader) leader = s end
            w.callHook(head, dt)
        end
        local keep = (1 - 4 / 30) ^ 2
        H.near(head.x - segments[c.segments].x, c.segments * speed / 30 * keep / (1 - keep), 1, "body length")
        head.Mesh = nil
        w.callHook(head, dt)
        for _, s in ipairs(segments) do assert(s.DragonSineMovement.bAlive, "a segment left frozen") end
    end,
    breaks = {
        { file = "mod:fixes/dragon.lua", old = "return (1 - math.sqrt(keep)) / DRAGON_FOLLOW_RATE", new = "return math.max(dt, DRAGON_MIN_DELTA)" },
        { file = "mod:fixes/dragon.lua", old = "        pcall(releaseDragonSegments)\n", new = "" },
        { file = "mod:fixes/dragon.lua", old = "    mesh:K2_AddRelativeLocation(LIFT_VEC, false, util.clearHit(SWEEP_HIT), false)", new = "    mesh:K2_AddRelativeLocation(LIFT_VEC, false, SWEEP_HIT, false)" },
    },
}

H.property {
    name = "muzzle flames move a 30 FPS step each frame whatever the framerate did before, and 30 FPS gets the asset's values",
    world = "mod", cases = 40,
    gen = function(r) return { rates = { r:int(60, 500), r:int(60, 500), r:int(60, 500) }, speed = r:float(-9, 9) } end,
    check = function(w, c)
        M.mod(w)
        local function array(t) t.GetArrayNum = function() return #t end return t end
        local values = array { c.speed, 2 * c.speed }
        local module = M.object({ StartVelocity = { Table = { Values = values } } }, "ParticleModuleVelocity")
        local emitter = M.object { EmitterName = { ToString = function() return "hard_flames_velocity_muzzle" end }, LODLevels = array { { Modules = array { module } } } }
        w.env.StaticFindObject = function(path) return not path:find("Rage") and M.object { Emitters = array { emitter } } or nil end
        local fix = w.require("fixes.flame")
        local function run(fps) for _ = 1, 200 do fix.update { dt = 1 / fps } end end
        for _, fps in ipairs(c.rates) do
            run(fps)
            H.near(values[2] / fps, 2 * c.speed / 30, math.abs(0.12 * 2 * c.speed / 30), "distance in a frame")
        end
        run(29.9)
        H.near(values[1], c.speed, 1e-9, "the asset's value")
    end,
    breaks = {
        { file = "mod:fixes/flame.lua", old = "entry.values[n] = original * scale", new = "entry.values[n] = entry.values[n] * scale" },
        { file = "mod:fixes/flame.lua", old = " or (want == 1 and t.scale ~= 1)", new = " and want ~= 1" },
    },
}

local SETTINGS = "mod:lib/settings.lua"
H.property {
    name = "a switch in the player's settings.txt beats config.lua's default; anything else in it changes nothing",
    world = "mod",
    cases = 200,
    gen = function(r)
        local names = { "FIX_A", "FIX_B", "FIX_C", "PROFILE", "PROFILE_INTERVAL", "FIX_MISSING" }
        local lines, want = {}, { FIX_A = true, FIX_B = true, FIX_C = false, PROFILE = false, PROFILE_INTERVAL = 10 }
        for _ = 1, r:int(0, 8) do
            local name = names[r:int(1, #names)]

            local word = ({ "on", "off", "On", "OFF", "true", "false", "maybe" })[r:int(1, 7)]
            local value = ({ on = true, off = false, ["true"] = true, ["false"] = false })[word:lower()]
            lines[#lines + 1] = string.format("%s%s = %s%s", r:int(0, 1) == 1 and "  " or "", name, word, r:int(0, 1) == 1 and "  # why" or "")
            if name:find("^FIX_[ABC]$") and value ~= nil then want[name] = value end
            if r:int(0, 3) == 0 then lines[#lines + 1] = "# " .. name .. " = off" end

        end
        return { text = table.concat(lines, "\n"), want = want }
    end,
    check = function(w, c)
        local settings = w.require("lib.settings")
        local config = { FIX_A = true, FIX_B = true, FIX_C = false, PROFILE = false, PROFILE_INTERVAL = 10 }
        settings.parse(c.text, config)
        for k, v in pairs(c.want) do assert(config[k] == v, k .. " after:\n" .. c.text) end
        assert(config.FIX_MISSING == nil, "a name config.lua lacks is not added")
    end,
    breaks = {
        { file = SETTINGS, old = "config[name] = value", new = "config[name] = config[name]" },
        { file = SETTINGS, old = 'and name:find("^FIX_")', new = "" },
        { file = SETTINGS, old = 'line:gsub("#.*", "")', new = "line" },
    },
}

H.rule {
    name = "main.lua applies settings.txt before any fix loads: fixes read their switch when they load",
    files = function(path) return path == "ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/main.lua" end,
    find = function(text, report)
        local apply = text:find('require("lib.settings").apply(config', 1, true)
        local fix = text:find('require("fixes.', 1, true)
        if not apply or (fix and fix < apply) then report(1, "settings applied after a fix loaded, or never") end
    end,
    bad = { 'local camera = require("fixes.camera")\nrequire("lib.settings").apply(config, log)', 'local camera = require("fixes.camera")' },
    good = { 'require("lib.settings").apply(config, log)\nlocal camera = require("fixes.camera")' },
}
