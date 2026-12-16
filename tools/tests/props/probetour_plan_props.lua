-- tools/worldtour/plan.lua, kill.lua, samples.lua, scripts.lua: docs/probe.md "World tour", docs/defeat-matrix.md "Kill runs"
local H = require("harness")
local M = require("engine_model")
local PLAN, KILL = "probe:tools/worldtour/plan.lua", "probe:tools/worldtour/kill.lua"
local LEVELS = { "LS101", "LS104", "LS201", "LS203", "LS305" }
local NOTES = { "BP_CES1001_Gnorc_C", "BP_CNS1002_Hunter_C", "BP_CFS1003_Sheep_C", "BP_Sheila_C", "BP_GoatSheep_C", "BP_Bentley_C" }
local LEADS = 4

local function tour(w, route, weakness)
    w.stubs["lib.log"] = function() end
    w.stubs["tools.worldtour.weakness"] = weakness
    w.stubs["lib.paths"] = { modDir = "mod", stamp = "stamp" }
    w.stubs["tools.routes"] = { load = function() end, all = function() return route end }
    w.files = {}
    w.env.io = { open = function(path, mode)
        if mode == "r" and not w.files[path] then return nil end
        if mode == "w" then w.files[path] = "" end
        return {
            read = function() return w.files[path]:match("[^\n]*") end,
            write = function(_, text) w.files[path] = (w.files[path] or "") .. text end,
            seek = function() return #(w.files[path] or "") end,
            close = function() end,
        }
    end }
    return w.require("tools.worldtour.plan")
end

local function randomRoute(r)
    local route = {}
    for i = 1, r:int(5, 60) do
        route[i] = { level = r:pick(LEVELS), script = r:pick { "walk", "flame", "charge", "enterPlay" }, note = r:pick(NOTES),
            x = r:int(0, 2) * 1000, y = 0 }
    end
    return route
end

local function has(list, v)
    for _, item in ipairs(list) do if item == v then return true end end
    return false
end

H.property {
    name = "a run covers every level and script on its lists and no others",
    world = "probe",
    gen = function(r) return { route = randomRoute(r), level = { r:pick(LEVELS), r:pick(LEVELS) }, script = { "flame", r:pick { "walk", "charge" } } } end,
    check = function(w, c)
        local stops = tour(w, c.route).stops { level = table.concat(c.level, ","), script = table.concat(c.script, ",") }
        local got = {}
        for _, e in ipairs(stops) do got[e.id] = true end
        for id, s in ipairs(c.route) do
            if s.note:find("CES") and s.script ~= "walk" then
                assert((got[id] or false) == (has(c.level, s.level) and has(c.script, s.script)), "stop " .. id)
            end
        end
    end,
    breaks = {
        { file = PLAN, old = 'for name in tostring(text):gmatch("[^,%s]+") do set[name:upper()] = true end', new = "set[tostring(text):upper()] = true" },
        { file = PLAN, old = 'for name in tostring(text):gmatch("[^,]+") do set[(name:gsub("%s", ""))] = true end', new = "set[text] = true" },
    },
}

H.property {
    name = "each level plays every pass before the next level, its lead stops first, and passes at one cap stay apart",
    world = "probe",
    gen = function(r) return { route = randomRoute(r), caps = r:pick { { 30 }, { 30, 320 }, { 30, 30, 60, 160 } } } end,
    check = function(w, c)
        local plan = tour(w, c.route)
        local stops = plan.stops {}
        local steps = plan.build(stops, c.caps)
        local levelPass, finished, count = nil, {}, 0
        local seen = {}
        for _, s in ipairs(steps) do
            local key = s.entry.stop.level .. "/" .. s.pass
            if key ~= levelPass then
                assert(not finished[key], key .. " is played in two pieces")
                local level = levelPass and levelPass:match("^%w+")
                if level and level ~= s.entry.stop.level then
                    assert(finished[level .. "/" .. #c.caps] or levelPass == level .. "/" .. #c.caps, level .. " left before its last pass")
                end
                levelPass, finished[key], count = key, true, 0
            end
            count = count + 1
            assert((s.measure == true) == (count <= LEADS), "lead stops are not at the head of " .. key)
            assert(s.cap == c.caps[s.pass], "pass " .. s.pass .. " has another pass's cap")
            local id = key .. "/" .. s.entry.id .. "/" .. tostring(s.measure) .. "/" .. s.entry.stop.script
            assert(not seen[id], id .. " is planned twice")
            seen[id] = true
        end
    end,
    breaks = {
        { file = PLAN, old = "while last < #stops and stops[last + 1].stop.level == level do", new = "while last < #stops do" },
        { file = PLAN, old = "steps[#steps + 1] = { entry = stops[i], cap = cap, pass = pass }", new = "steps[#steps + 1] = { entry = stops[i], cap = cap, pass = cap }" },
    },
}

H.property {
    name = "no fodder, no walk into a character that is also talked to, minigame characters are talked to, the route is untouched",
    world = "probe",
    gen = function(r) return { route = randomRoute(r) } end,
    check = function(w, c)
        local before, talked = {}, {}
        for i, s in ipairs(c.route) do
            before[i] = s.script
            if s.script == "enterPlay" then talked[s.level .. s.note] = true end
        end
        for _, e in ipairs(tour(w, c.route).stops {}) do
            local s = e.stop
            assert(not s.note:find("CFS") and not s.note:find("GoatSheep"), "fodder stop")
            if s.script == "walk" then
                assert(not talked[s.level .. s.note], "walks into " .. s.note .. " twice")
                assert(not s.note:find("Sheila") and not s.note:find("Bentley"), "only walks at " .. s.note)
            end
        end
        for i, s in ipairs(c.route) do assert(s.script == before[i], "route stop " .. i .. " was rewritten") end
    end,
    breaks = {
        { file = PLAN, old = "and not duplicateWalk", new = "" },
        { file = PLAN, old = 'if script == "walk" and subworldEntry(stop.note) then script = "enterPlay" end', new = "" },
        { file = PLAN, old = "if wanted and fodder(stop.note) then", new = "if false then" },
        { file = PLAN, old = "local copy = {}\n                    for key, value", new = "local copy = stop\n                    for key, value" },
    },
}

H.property {
    name = "a review judges each spot once, by its walk-in",
    world = "probe",
    gen = function(r) return { route = randomRoute(r) } end,
    check = function(w, c)
        local seen = {}
        local walkIn = {}
        local plan = tour(w, c.route)
        local function key(s) return table.concat({ s.level, s.x, s.y, s.note }, "/") end
        for _, e in ipairs(plan.stops {}) do
            if e.stop.script == "walk" or e.stop.script == "enterPlay" then walkIn[key(e.stop)] = true end
        end
        for _, e in ipairs(plan.stops { review = true }) do
            local k = key(e.stop)
            assert(not seen[k], k .. " is judged twice")
            seen[k] = true
            assert(not walkIn[k] or e.stop.script == "walk" or e.stop.script == "enterPlay", k .. " is judged by its " .. e.stop.script)
        end
    end,
    breaks = {
        { file = PLAN, old = "if options.review and not options.all then", new = "if false then" },
        { file = PLAN, old = "elseif (rank[s.script] or 9) < (rank[have.stop.script] or 9) then", new = "elseif false then" },
    },
}

H.property {
    name = "the parts of a run are its stops, each once and in order",
    world = "probe",
    gen = function(r) return { route = randomRoute(r), n = r:int(2, 7), kill = r:bool() } end,
    check = function(w, c)
        local plan = tour(w, c.route)
        local whole, at = plan.stops { kill = c.kill, nohunt = true }, 0
        for k = 1, c.n do
            for _, e in ipairs(plan.stops { kill = c.kill, nohunt = true, part = k .. "/" .. c.n }) do
                at = at + 1
                assert(whole[at] and whole[at].id == e.id, "part " .. k .. " has stop " .. e.id .. " out of place")
            end
        end
        assert(at == #whole, #whole - at .. " stops are in no part")
    end,
    breaks = {
        { file = PLAN, old = "local first, last = math.floor((k - 1) * total / n) + 1, math.floor(k * total / n)", new = "local first, last = (k - 1) * (total // n) + 1, k * (total // n)" },
    },
}

H.property {
    name = "saved progress is only resumed by a run with the same caps, levels, scripts and review",
    world = "probe",
    gen = function(r)
        local function options() return { caps = r:pick { "30", "30,60" }, level = r:pick { "LS101", "LS102" }, script = r:pick { "walk", "flame" }, review = r:bool() or nil } end
        local saved = options()
        return { saved = saved, now = r:bool() and saved or options(), index = r:int(1, 900) }
    end,
    check = function(w, c)
        local plan = tour(w, {})
        plan.use(c.saved)
        plan.saveProgress(c.index)
        plan.use(c.now)
        local same = true
        for _, k in ipairs { "caps", "level", "script", "review" } do same = same and c.saved[k] == c.now[k] end
        assert(plan.savedIndex() == (same and c.index or 0), "resumed at " .. plan.savedIndex())
    end,
    breaks = { { file = PLAN, old = "if saved ~= want then", new = "if false then" } },
}

H.property {
    name = "an enemy variant is attacked the way any variant of its number can be, and fleeing thieves are left to hand takes",
    world = "probe",
    gen = function(r)
        local methods = {}
        for i = 1, r:int(1, 6) do methods[i] = r:pick { "none", "headbash", "powerup", "flame" } end
        return { methods = methods, game = r:int(1, 3) }
    end,
    check = function(w, c)
        local weakness, flamed = {}, false
        for i, m in ipairs(c.methods) do
            weakness["BP_CES2007_V" .. i .. "_C"] = m
            flamed = flamed or m == "flame"
        end
        tour(w, {}, weakness)
        local kill = w.require("tools.worldtour.kill")
        if flamed then assert(kill.method("CES2007_Level_C") == "flame", "a variant that can be flamed is not") end
        local thief = kill.plan(kill.method("BP_CES" .. c.game .. "009_BlueThief_C"))
        assert((thief == nil) == (c.game ~= 2), "thief of Spyro " .. c.game)
    end,
    breaks = {
        { file = KILL, old = 'if n and (not byNumber[n] or byNumber[n] == "none" or kill.MANUAL[byNumber[n]]) then', new = "if n then" },
        { file = KILL, old = 'if tostring(class):match("CES[13]%d+_%a*Thief") then return "chase" end', new = "" },
    },
}

H.property {
    name = "the hunt adds one stop, at the nearest living one, per class the pass has not tried, in every pass",
    world = "probe",
    gen = function(r)
        local actors = {}
        for i = 1, r:int(3, 14) do actors[i] = { class = "BP_CES300" .. r:int(1, 5) .. "_E_C", x = r:int(300, 9000), dead = r:bool(0.3) } end
        return { actors = actors, tried = "BP_CES300" .. r:int(1, 5) .. "_E_C" }
    end,
    check = function(w, c)
        tour(w, {}, {})
        local kill = w.require("tools.worldtour.kill")
        local function actor(class, x, dead)
            local a = M.object({ K2_GetActorLocation = function() return M.vec(x) end }, class)
            a.FalconEnemy = { BP_GetCurrentStateName = function() return { ToString = function() return dead and "Death" or "Idle" end } end }
            return a
        end
        local all, want = {}, {}
        for _, a in ipairs(c.actors) do
            all[#all + 1] = actor(a.class, a.x, a.dead)
            if not a.dead and a.class ~= c.tried then want[a.class] = math.min(want[a.class] or math.huge, a.x) end
        end
        local pawn = actor("Spyro", 0)
        w.env.FindAllOf = function() return all end
        local steps = {}
        for pass = 1, 2 do
            steps[#steps + 1] = { pass = pass, cap = 30, entry = { stop = { level = "LS301", note = c.tried } } }
            steps[#steps + 1] = { pass = pass, cap = 30, entry = { stop = kill.marker("LS301") } }
        end
        local run = { plan = steps }
        local levels = { current = function() return "LS301", M.vec() end }
        local drive = { spotBeside = function(_, target) return { x = target:K2_GetActorLocation().X, y = 0, z = 0 } end }
        for pass = 1, 2 do
            for i, s in ipairs(steps) do if s.pass == pass and s.entry.stop.hunt then run.index, run.step = i, s end end
            kill.expand(run, pawn, levels, drive)
            local got = {}
            for _, s in ipairs(steps) do
                if s.pass == pass and s.entry.stop.hunted then got[s.entry.stop.note] = s.entry.stop.x end
            end
            for class, x in pairs(want) do assert(got[class] == x, class .. " in pass " .. pass .. ": " .. tostring(got[class]) .. ", nearest " .. x) end
            for class in pairs(got) do assert(want[class], class .. " was tried already or is dead") end
        end
    end,
    breaks = {
        { file = KILL, old = "and s.pass == step.pass and not s.entry.stop.hunted then", new = "then" },
        { file = KILL, old = "if not (okState and kill.isDeath(state)) then", new = "if true then" },
        { file = KILL, old = "if not nearest[class] or d < nearest[class].d then", new = "if true then" },
    },
}

H.property {
    name = "sample rows have the same time slots at every framerate, each taken within a frame of its slot",
    world = "probe",
    gen = function(r) return { fps = r:int(20, 500) } end,
    check = function(w, c)
        tour(w, {})
        w.stubs["lib.anim"] = { state = function() return {} end }
        local samples = w.require("tools.worldtour.samples")
        local run = { elapsed = 0, nextSample = 0, samples = 0, x0 = 0, y0 = 0, z0 = 0,
            step = { cap = c.fps, pass = 1, entry = { id = 1, stop = { level = "LS101", script = "walk", note = "n" } } } }
        local row = { x = 0, y = 0, z = 0, yaw = 0, mode = 1, camYaw = 0, camPitch = 0, camDist = 0, camHeight = 0 }
        while run.elapsed < 3.05 do
            samples.due(run, nil, row)
            run.elapsed = run.elapsed + 1 / c.fps
        end
        local slot = 0
        for t, actual in w.files[samples.CSV]:gmatch("walk,n,([%d.]+),([%d.]+)") do
            H.near(tonumber(t), slot * 0.1, 0.002, "slot " .. slot)
            assert(actual - t >= -0.002 and actual - t <= 1 / c.fps + 0.002, "taken at " .. actual .. " for " .. t)
            slot = slot + 1
        end
        assert(slot == 31, slot .. " rows")
    end,
    breaks = { { file = "probe:tools/worldtour/samples.lua", old = "run.nextSample = run.nextSample + SAMPLE", new = "run.nextSample = run.elapsed + SAMPLE" } },
}

H.property {
    name = "every script that presses something starts and ends standing still",
    world = "probe",
    check = function(w)
        for name, phases in pairs(w.require("tools.worldtour.scripts").list) do
            for _, phase in ipairs { phases[1], phases[#phases] } do
                assert(not (phase.axes or phase.hold or phase.tap), name .. " starts or ends on an input")
            end
        end
    end,
    breaks = { { file = "probe:tools/worldtour/scripts.lua", old = 'walk = { STILL, { dur = 3.0, axes = { leftY = 1 } }, STILL }', new = 'walk = { { dur = 3.0, axes = { leftY = 1 } } }' } },
}
