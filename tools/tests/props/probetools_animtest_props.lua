-- tools/animtest.lua: a whole "here" run against a modelled character, read back from its CSV.
local H = require("harness")
local M = require("probetools_model")
local E = require("engine_model")
local ANIM = "probe:tools/animtest.lua"
local HOME = 1000
local AI_SPEED = 80

-- montages[name] = { length, loop = bool, cut = seconds or nil, speed = root motion units/s, rootFrom = seconds, still = always read at 0 }.
-- Returns the CSV's rows by montage name.
local function run(w, montages, fps)
    M.files(w)
    local pos, playing, time, seen = HOME, nil, 0, {}
    local pawn = E.object({ K2_GetActorLocation = function() return E.vec(0, 0, 0) end, K2_GetActorRotation = function() return { Yaw = 0 } end }, "Spyro_C")
    local function ticker(on)
        local t = E.object { on = on }
        function t:SetComponentTickEnabled(v) self.on = v end
        t.SetActorTickEnabled = t.SetComponentTickEnabled
        return t
    end
    local actor = E.object({ FalconEnemy = ticker(true), Controller = ticker(true), tick = true }, "BP_CES1015_Ram_C")
    actor.CharacterMovement = E.object { Velocity = E.vec(), StopMovementImmediately = function() end }
    function actor:SetActorTickEnabled(v) self.tick = v end
    function actor:K2_GetActorLocation() return E.vec(pos, 0, 0) end
    function actor:K2_GetActorRotation() return { Yaw = 0 } end
    function actor:K2_TeleportTo(to) pos = to.X end
    function actor:K2_SetActorLocation(to, _, hit)
        assert(next(hit) == nil, "the sweep's out-param was not emptied")
        hit.PhysMaterial, pos = {}, to.X
    end
    w.env.FindAllOf = function() return { actor } end
    w.stubs["lib.invuln"], w.stubs["tools.freetest"], w.stubs["tools.testroom"] = M.any(), M.any(), M.any()
    w.stubs["lib.levels"] = { current = function() return "LS102" end }
    w.stubs["tools.quicksave"] = M.any()
    local list = {}
    for name, m in pairs(montages) do
        list[#list + 1] = { montage = name, name = name, path = "/CES1015/" .. name, length = m.length, rateScale = 1, blendOut = 0 }
    end
    w.stubs["lib.anim"] = M.any {
        montagesFor = function(a) return a == actor and list or {} end,
        belongsTo = function() return true end,
        instance = function() return {} end,
        play = function(_, name)
            assert(pos == HOME, name .. " started " .. pos - HOME .. " units off")
            playing, time = name, 0
            return true
        end,
        stop = function() playing = nil end,
        state = function()
            local m = playing and montages[playing]
            if not m or (m.cut and time > m.cut) or (not m.loop and time >= m.length) then return { playing = false, position = 0, enemyState = "x" } end
            return { playing = true, montage = playing, position = m.still and 0 or m.loop and time % m.length or time, enemyState = "x",
                rootMotion = m.speed ~= nil and time >= (m.rootFrom or 0) }
        end,
    }
    local tool = w.require("tools.animtest")
    w.files["D:\\animtest.txt"] = "here nosamples caps=" .. fps
    local dt, finished = 1 / fps, false
    for _ = 1, 60 * fps do
        w.clock = w.clock + dt
        if playing then
            local m = montages[playing]
            local before = time
            time = time + dt
            if m.speed and time >= (m.rootFrom or 0) and before < m.length then pos = pos + m.speed * (math.min(time, m.length) - math.max(before, m.rootFrom or 0)) end
            for _, t in ipairs { actor.FalconEnemy, actor.Controller } do seen.ai = seen.ai or t.on end
            if not (m.speed and time >= (m.rootFrom or 0)) then pos = pos + AI_SPEED * dt end
            tool.onNewFx { GetOuter = function() return actor end }
            tool.onNewFx { GetOuter = function() return pawn end }
        end
        tool.update(pawn, nil, { dt = dt }, function() end)
        for _, line in ipairs(w.logs) do
            assert(not line:find("error", 1, true), line)
            finished = finished or line:find("animtest: done", 1, true) ~= nil
        end
        if finished then break end
    end
    assert(finished, "the run never ended")
    assert(not seen.ai, "the AI went on ticking under a montage")
    assert(actor.FalconEnemy.on and actor.Controller.on and actor.tick, "the AI was left off")
    local rows = {}
    for _, row in ipairs(M.csv((M.file(w, "animtest_s.csv")))) do rows[row.montage] = row end
    return rows
end

H.property {
    name = "a montage's result says how it ended: played, cut short, looped, or a loop too short to time",
    world = "probe", cases = 30,
    gen = function(r) return { fps = r:pick { 30, 60, 320 }, length = r:float(0.8, 2), cut = r:float(0.1, 0.5) } end,
    check = function(w, c)
        local rows = run(w, { whole = { length = c.length }, cut = { length = c.length, cut = c.cut }, loop = { length = c.length, loop = true },
            blink = { length = 1 / c.fps, loop = true, still = true } }, c.fps)
        local want = { whole = "played", cut = "cut short", loop = "looped", blink = "sub-frame loop" }
        for name, result in pairs(want) do assert(rows[name].result == result, name .. ": " .. rows[name].result) end
        H.near(tonumber(rows.loop.duration), c.length, 1.5 / c.fps, "one pass of the loop")
    end,
    breaks = {
        { file = ANIM, old = '(job.length > 0 and m.maxPos < reached) and "cut short" or "played"', new = '"played"' },
        { file = ANIM, old = "elseif wrapped then", new = "elseif false then" },
        { file = ANIM, old = 'subFrame and "sub-frame loop" or "stuck"', new = '"stuck"' },
    },
}

H.property {
    name = "a montage's displacement is its root motion's alone, from the first frame of it, at every framerate",
    world = "probe", cases = 30,
    gen = function(r) return { fps = r:pick { 30, 60, 320 }, length = r:float(0.5, 1.5), from = r:pick { 0, 0.2 }, speed = r:float(100, 500) } end,
    check = function(w, c)
        local rows = run(w, { lunge = { length = c.length, speed = c.speed, rootFrom = c.from }, squawk = { length = c.length } }, c.fps)
        H.near(tonumber(rows.squawk.moveDist), 0, 0.01, "a montage without root motion")
        H.near(tonumber(rows.lunge.moveDist), c.speed * (c.length - c.from), 0.02 * c.speed * c.length + AI_SPEED / c.fps + 0.1, "root motion")
        assert(tonumber(rows.squawk.drift) > 0, "the AI's pull is not reported")
        assert(tonumber(rows.squawk.fx) * 2 == tonumber(rows.squawk.fxWorld), "effects of others counted as its own")
    end,
    breaks = {
        { file = ANIM, old = "if rootMotion then m.rootSeen = true end", new = "m.rootSeen = true" },
        { file = ANIM, old = "if m.rootSeen then\n", new = "if rootMotion and m.rootFrames > 1 then\n" },
        { file = ANIM, old = "pcall(function() job.actor:K2_TeleportTo(job.home, job.facing) end)", new = "" },
        { file = ANIM, old = "util.clearHit(HIT)", new = "HIT" },
        { file = ANIM, old = "if watching and madeFor(object, watching) then fxOwned", new = "if watching then fxOwned" },
        { file = ANIM, old = "pcall(function() actor.FalconEnemy:SetComponentTickEnabled(false) end)", new = "" },
        { file = ANIM, old = "if controller:IsValid() then controller:SetActorTickEnabled(false) end", new = "" },
    },
}
