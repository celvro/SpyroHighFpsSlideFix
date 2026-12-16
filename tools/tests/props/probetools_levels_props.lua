-- The probe's level tools: quicksave, scan, debugunlock, spawntest and origin under tools/.
local H = require("harness")
local M = require("probetools_model")
local E = require("engine_model")
local QUICKSAVE, SCAN, UNLOCK = "probe:tools/quicksave.lua", "probe:tools/scan.lua", "probe:tools/debugunlock.lua"
local SPAWN, ORIGIN = "probe:tools/spawntest.lua", "probe:tools/origin.lua"

-- ---------------------------------------------------------------- quicksave

local function traveller(w)
    M.files(w)
    local p = { level = "LS201", origin = { X = 300000, Y = 0 }, state = 3, spaces = {}, enters = 0, hasPawn = true }
    local pawn, pc, cmc = E.object { pos = { X = 301000, Y = 500, Z = 50 } }, E.object {}, E.object {}
    function pawn:K2_GetActorRotation() return { Pitch = 0, Yaw = 10, Roll = 0 } end
    function pawn:K2_TeleportTo(at) self.pos = at return true end
    pawn.FollowCamera = { ResetBehind = function() end }
    function pc:GetControlRotation() return { Pitch = 0, Yaw = 10 } end
    function pc:SetControlRotation() end
    local gamestate = { BP_LoadIntoLevel = function(_, row) p.loaded = row end }
    w.stubs.UEHelpers = { GetGameplayStatics = function() return { GetGameState = function() return gamestate end } end }
    w.env.StaticFindObject = function() return M.any(E.object {}) end
    w.env.FName = function(name) return name end
    w.stubs["lib.dialogue"] = { up = function() if p.box then return p.box, "conversation" end end, describe = function() return "x" end,
        speakerGone = function(box) return box == "orphan" end, advance = function(every) if every then p.enters = p.enters + 1 end end }
    w.stubs["lib.dump"] = {}
    w.stubs["lib.frontend"] = { open = function() return false end }
    w.stubs["lib.gamestate"] = { CUTSCENE = 5, current = function() return p.state end }
    w.stubs["lib.levels"] = { current = function() return p.level, p.origin end }
    w.stubs["lib.realkeys"] = { SPACE = 32, start = function() end, ready = function() return true end,
        tap = function() p.spaces[#p.spaces + 1] = { state = p.state, pawn = p.hasPawn } end }
    p.quicksave, p.pawn = w.require("tools.quicksave"), pawn
    function p.frame(dt, moving, mode)
        w.clock = w.clock + dt
        pc.Pawn = p.hasPawn and pawn or nil
        p.quicksave.updateTravelIntro(pc)
        if p.hasPawn then
            p.quicksave.update(pawn, pc, cmc, { dt = dt, mode = mode or 1, x = pawn.pos.X, y = pawn.pos.Y, z = pawn.pos.Z,
                vx = moving and 100 or 0, vy = 0, vz = 0 })
        end
    end
    return p
end

H.property {
    name = "a saved spot is the same place in the level wherever the level streams in",
    world = "probe",
    gen = function(r) return { x = r:int(-5, 5) * 300000 + r:float(0, 100), y = r:int(-5, 5) * 300000 } end,
    check = function(w, c)
        local p = traveller(w)
        p.quicksave.request("save")
        p.frame(0.1)
        p.origin = { X = c.x, Y = c.y }
        p.quicksave.load()
        p.quicksave.request("load")
        p.frame(0.1)
        H.near(p.pawn.pos.X - c.x, 1000, 0.1, "X in the level")
        H.near(p.pawn.pos.Y - c.y, 500, 0.1, "Y in the level")
    end,
    breaks = { { file = QUICKSAVE, old = "spot.x - spot.originX + origin.X", new = "spot.x" } },
}

H.property {
    name = "a travel presses Space through cutscenes and loads, never with Spyro in play",
    world = "probe", cases = 60,
    gen = function(r) return { state = r:pick { 3, 5 }, pawn = r:bool() } end,
    check = function(w, c)
        local p = traveller(w)
        assert(p.quicksave.travel(p.pawn, "LS202"), "no travel")
        p.state, p.hasPawn = c.state, c.pawn
        for _ = 1, 100 do p.frame(0.1, true) end
        local skips = c.state == 5 or not c.pawn
        assert((#p.spaces >= 5) == skips and (#p.spaces == 0) == not skips, #p.spaces .. " presses")
    end,
    breaks = {
        { file = QUICKSAVE, old = "(hasPawn and not cutscene)", new = "hasPawn" },
        { file = QUICKSAVE, old = "(hasPawn and not cutscene)", new = "false" },
    },
}

H.property {
    name = "a travel ends soon after Spyro stands in the level, walking or held motionless, and not while he falls",
    world = "probe", cases = 40,
    gen = function(r) return { mode = r:pick { 1, 5 }, fall = r:float(2, 20) } end,
    check = function(w, c)
        local p = traveller(w)
        p.quicksave.travel(p.pawn, "LS202")
        p.level = "LS202"
        for _ = 1, c.fall * 10 do p.frame(0.1, true, 3) end
        assert(p.quicksave.travelling(), "arrived while falling")
        for _ = 1, 120 do p.frame(0.1, false, c.mode) end
        assert(not p.quicksave.travelling(), "still travelling 12 s after he came to rest")
    end,
    breaks = {
        { file = QUICKSAVE, old = "if s.settled < RELOAD_SETTLE and s.inLevel < IN_LEVEL_FALLBACK then return end", new = "if s.settled < RELOAD_SETTLE then return end" },
        { file = QUICKSAVE, old = "s.inLevel = still and (s.inLevel or 0) + r.dt or 0", new = "s.inLevel = (s.inLevel or 0) + r.dt" },
    },
}

H.property {
    name = "a conversation is finished before the level loads, unless its speaker is gone or it will not close",
    world = "probe", cases = 60,
    gen = function(r) return { lines = r:int(1, 4), gap = r:float(0.1, 0.7), kind = r:pick { "normal", "normal", "orphan", "stuck" } } end,
    check = function(w, c)
        local p = traveller(w)
        p.box = c.kind == "orphan" and "orphan" or "box"
        p.quicksave.travel(p.pawn, "LS202")
        if c.kind == "orphan" then assert(p.loaded == "LS202", "waited for a box nobody can close") return end
        for _ = 1, c.kind == "stuck" and 0 or c.lines do
            for _ = 1, 10 do
                p.frame(0.1)
                assert(not p.loaded, "loaded under an open conversation")
            end
            p.box = nil
            p.frame(c.gap)
            assert(not p.loaded, "loaded between two lines")
            p.box = "box"
        end
        if c.kind ~= "stuck" then p.box = nil end
        for _ = 1, 130 do p.frame(0.1) end
        assert(p.loaded == "LS202" and p.enters > 0 and #p.spaces == 0, "never loaded, or not by Enter")
    end,
    breaks = {
        { file = QUICKSAVE, old = "if box and not dialogue.speakerGone(box) then", new = "if false then" },
        { file = QUICKSAVE, old = "if now - s.clearSince < TRAVEL_CLOSE_QUIET then return end", new = "" },
        { file = QUICKSAVE, old = "if now - s.closing < TRAVEL_CLOSE_FOR and not", new = "if not" },
    },
}

-- ---------------------------------------------------------------- scan

H.property {
    name = "a scanned stop stands on the character's own ground, clear of it, and is written once",
    world = "probe", cases = 60,
    gen = function(r) return { edge = r:pick { 50, 150, 250, 350, 1000 }, below = r:float(250, 900), half = r:float(40, 120), player = r:float(40, 70) } end,
    check = function(w, c)
        M.files(w)
        local stops = {}
        w.stubs["tools.routes"] = { all = function() return stops end, add = function(s) stops[#stops + 1] = s return true end }
        w.stubs["lib.levels"] = { current = function() return "LS104", { X = 0, Y = 0 } end }
        w.stubs["lib.ground"] = { zAt = function(_, x, _, z, up, down)
            local floor = x <= c.edge and 0 or -c.below
            if floor <= z + up and floor >= z - down then return floor end
        end }
        local function character(class, half)
            local a = E.object({ CapsuleComponent = { GetScaledCapsuleHalfHeight = function() return half end } }, class)
            function a:K2_GetActorLocation() return { X = 0, Y = 0, Z = half } end
            function a:K2_GetActorRotation() return { Yaw = 0 } end
            function a:GetActorForwardVector() return { X = 1, Y = 0, Z = 0 } end
            return a
        end
        local pawn = character("BP_CPS1999_C", c.player)
        w.env.FindAllOf = function() return { pawn, character("BP_CES1015_Ram_C", c.half), character("BP_CES1015_Ram_C", c.half) } end
        local scan = w.require("tools.scan")
        scan.recordNow(pawn, nil)
        scan.recordNow(pawn, nil)
        assert(#stops == 3, #stops .. " stops")
        H.near(stops[1].z - c.player, 5, 0.01, "height of his feet over the floor")
        assert(stops[1].x >= 110, "inside the character")
    end,
    breaks = {
        { file = SCAN, old = "local DOWN = 130", new = "local DOWN = 1000" },
        { file = SCAN, old = "local stand = halfHeight + CLEARANCE", new = "local stand = CLEARANCE" },
        { file = SCAN, old = "z = loc.Z - actorHalfHeight + stand", new = "z = loc.Z + CLEARANCE" },
        { file = SCAN, old = 'if not seen[script .. " " .. class] then', new = "if true then" },
    },
}

-- ---------------------------------------------------------------- debugunlock

H.property {
    name = "unlocks are granted once per game and pawn, and Sparx's gem sphere never grows from them",
    world = "probe", cases = 60,
    gen = function(r) return { range = r:bool(), owned = r:bool(), steps = r:int(3, 12), seed = r:int(1, 1e6) } end,
    check = function(w, c)
        M.files(w)
        w.stubs.config = { DEBUG_UNLOCKS = { guidebook = true, moves = true, sparxRange = c.range } }
        local r, game, updates = H.rng(c.seed), 2, 0
        local saves = { [0] = {}, {}, { [45] = c.owned and 1 or nil } }
        local pawn = E.object {}
        local sphere = E.object { radius = c.owned and 150 or 100 }
        function sphere:SetSphereRadius(radius) self.radius = radius end
        pawn.SparxLootRadius = sphere
        local gs = E.object {}
        gs["get player inventory item count"] = function(_, item, _, out) out["item count"] = saves[game][item] or 0 end
        gs["set player inventory item count"] = function(_, item, count)
            saves[game][item], updates = count, updates + 1
            if (saves[game][45] or 0) > 0 then sphere.radius = sphere.radius * 1.5 end
        end
        w.stubs.UEHelpers = { GetGameplayStatics = function() return { GetGameState = function() return gs end } end }
        local statics = E.object {}
        function statics:GetActiveGameIndex() return game end
        function statics:SetGlobalFloatData() end
        w.env.StaticFindObject = function() return statics end
        local unlock = w.require("tools.debugunlock")
        for _ = 1, c.steps do
            w.clock = w.clock + 2
            unlock.update(pawn)
            assert(#w.logs == 0 or not w.logs[#w.logs]:find("failed"), w.logs[#w.logs])
            local wanted = ({ [0] = {}, { 30, 31, 32 }, { 46, 47, 48 } })[game]
            for _, item in ipairs(wanted) do assert((saves[game][item] or 0) == 1, "item " .. item .. " missing in game " .. game) end
            local before = updates
            unlock.apply(pawn)
            assert(updates == before, "granted again what he owns")
            if not c.range and game == 2 then assert(sphere.radius == 100, "gem sphere " .. sphere.radius) end
            game = r:int(0, 2)
        end
    end,
    breaks = {
        { file = UNLOCK, old = "elseif itemCount(gs, entry.item) < 1 then", new = "else" },
        { file = UNLOCK, old = '"%d:%x", statics():GetActiveGameIndex(pawn), pawn:GetAddress()', new = '"%x", pawn:GetAddress()' },
        { file = UNLOCK, old = "sphere:SetSphereRadius(SPARX_LOOT_RADIUS, true)", new = "" },
    },
}

-- ---------------------------------------------------------------- spawntest

local TYPES = { "Ram", "Cowlek", "Bull", "Chick" }

-- Runs the spawn test to its end. Returns the types it spawned and what the progress file said as each one was.
local function spawnRun(w)
    local spawned, alive, marks = {}, 0, {}
    local list = {}
    for i, name in ipairs(TYPES) do list[i] = { class = "BP_" .. name .. "_C", path = name, group = "Enemy", accel = 1, moves = "x" } end
    w.stubs["tools.spawnlist"], w.stubs["tools.spawnidle"] = list, {}
    w.stubs["lib.invuln"], w.stubs["trackers.stalls"] = M.any(), M.any()
    w.env.StaticFindObject = function(path) return E.object { path = path } end
    local function pawnLike(class)
        local a = M.any(E.object({ CapsuleComponent = { GetScaledCapsuleHalfHeight = function() return 50 end } }, class))
        function a:K2_GetActorLocation() return { X = 0, Y = 0, Z = 0 } end
        a.Controller = M.any(E.object {})
        a.CharacterMovement = M.any(E.object { Velocity = E.vec(5), RequestedVelocity = E.vec(), Acceleration = E.vec(1), MovementMode = 1 })
        a.FalconEnemy = M.any(E.object { BP_GetCurrentStateName = function() return { ToString = function() return "Seek" end } end })
        a.Mesh = M.any(E.object {})
        return a
    end
    w.stubs.UEHelpers = { GetGameplayStatics = function()
        return { FinishSpawningActor = function() end, BeginDeferredActorSpawnFromClass = function(_, _, class)
            local a = pawnLike(class.path)
            spawned[#spawned + 1], alive = class.path, alive + 1
            marks[class.path] = w.files["D:\\spawntest_progress.txt"]
            function a:K2_DestroyActor()
                assert(spawned[#spawned] == TYPES[#TYPES], "destroyed with types still to load")
                alive = alive - 1
            end
            return a
        end }
    end }
    local test, pawn, pc = w.require("tools.spawntest"), pawnLike("Spyro"), M.any(E.object {})
    function pc:GetControlRotation() return { Pitch = 0, Yaw = 0 } end
    test.toggle()
    for _ = 1, 400 do
        w.clock = w.clock + 0.1
        test.update(pawn, pc, function() end, 1 / 320)
    end
    assert(alive == 0, alive .. " characters left behind")
    return spawned, marks
end

H.property {
    name = "a finished type lives until the last one is loaded",
    world = "probe",
    check = function(w)
        M.files(w)
        assert(#spawnRun(w) == #TYPES, "not every type was spawned")
    end,
    breaks = { { file = SPAWN, old = "            freeze(run.cur)\n", new = "            destroy(run.cur)\n" } },
}

H.property {
    name = "after a crash the next run goes on past the type that was out",
    world = "probe",
    gen = function(r) return { crash = r:int(1, #TYPES - 1) } end,
    check = function(w, c)
        M.files(w)
        local _, marks = spawnRun(w)
        local again = H.world("probe")
        M.files(again)
        again.files["D:\\spawntest_progress.txt"] = marks[TYPES[c.crash]]
        assert(spawnRun(again)[1] == TYPES[c.crash + 1], "did not go on with the next type")
    end,
    breaks = { { file = SPAWN, old = "writeProgress(run.index, true)", new = "writeProgress(run.index, false)" } },
}

-- ---------------------------------------------------------------- origin

H.property {
    name = "no level streams into a rebased world, and the world is rebased again once streaming is quiet",
    world = "probe", cases = 40,
    gen = function(r) return { seed = r:int(1, 1e6) } end,
    check = function(w, c)
        M.files(w)
        local r, at, asked, commands = H.rng(c.seed), { X = 0, Y = 0, Z = 0 }, nil, {}
        w.stubs.UEHelpers = { GetGameplayStatics = function() return { SetWorldOriginLocation = function(_, _, to) asked = to end } end }
        w.stubs["lib.cmd"] = { register = function(name, run) commands[name] = run end }
        w.stubs["lib.input"] = {}
        w.stubs["lib.levels"] = { worldOrigin = function() return at end,
            current = function() return "LS204", { X = 600000 - at.X, Y = 300000 - at.Y } end }
        local levels, rebased = {}, 0
        for i = 1, 4 do
            local sl = E.object { on = false, wait = 0, bShouldBeVisible = false, bShouldBeLoaded = false }
            function sl:IsLevelVisible() return self.on end
            function sl:IsLevelLoaded() return i > 2 or self.on end
            levels[i] = sl
        end
        local world = E.object { StreamingLevels = { ForEach = function(_, each)
            for i, sl in ipairs(levels) do each(i, { get = function() return sl end }) end
        end } }
        local pc = E.object { GetWorld = function() return world end }
        local origin = w.require("tools.origin")
        commands.originfollow({}, { "on" })
        for frame = 1, 600 do
            w.clock = w.clock + 1 / 30
            if asked then at, asked = { X = asked.X, Y = asked.Y, Z = asked.Z }, nil end
            for _, sl in ipairs(levels) do
                if sl.on ~= sl.bShouldBeVisible then
                    sl.wait = sl.wait - 1
                    if sl.wait <= 0 then
                        sl.on = sl.bShouldBeVisible
                        assert(not sl.on or at.X == 0, "streamed in with the origin at " .. at.X)
                    end
                elseif r:bool(0.005) then
                    sl.bShouldBeVisible = not sl.on
                    sl.bShouldBeLoaded, sl.wait = sl.bShouldBeVisible, r:int(2, 10)
                end
            end
            origin.update(pc, E.object {})
            if at.X == 600000 and at.Y == 300000 then rebased = rebased + 1 end
        end
        assert(rebased > 60, "rebased for only " .. rebased .. " frames")
    end,
    breaks = {
        { file = ORIGIN, old = "            request(pc, 0, 0, 0)\n", new = "" },
        { file = ORIGIN, old = "if wantVisible ~= visible then pending = true return end", new = "" },
    },
}
