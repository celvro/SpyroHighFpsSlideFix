-- lib/levels.lua, chestreset.lua, replaystate.lua, npcmoves.lua: docs/findings/replay-world-state.md
local H = require("harness")
local P = require("probelib_model")
local LEVELS, CHESTS = "probe:lib/levels.lua", "probe:lib/chestreset.lua"
local WORLD, MOVES = "probe:lib/replaystate.lua", "probe:lib/npcmoves.lua"

local function name(s) return { ToString = function() return s end } end

-- A world of streaming levels: { level, part, x, y, runtime, loaded, visible, wantLoaded, wantVisible }.
local function world(w, list)
    local array = {}
    for i, s in ipairs(list) do
        local package = string.format("/%s_Name/Maps/%s_%s", s.level, s.level, s.part)
        local sl = P.object(w, "LevelStreamingKismet", {
            PackageNameToLoad = name("None"), PackageName = name(s.runtime and "None" or package),
            LoadedLevel = P.object(w, "Level", { GetFullName = function() return "Level " .. package .. ".PersistentLevel" end }),
            LevelTransform = { Translation = { X = s.x or 0, Y = s.y or 0, Z = s.z or 0 } },
            bShouldBeLoaded = s.wantLoaded ~= false, bShouldBeVisible = s.wantVisible ~= false,
            IsLevelLoaded = function() return s.loaded ~= false end, IsLevelVisible = function() return s.visible ~= false end,
        })
        array[i] = { get = function() return sl end }
    end
    return P.object(w, "World", { StreamingLevels = { ForEach = function(_, fn) for i, e in ipairs(array) do fn(i, e) end end } })
end

H.property {
    name = "the current level is the nearest visible one, wherever the world's origin is",
    world = "probe",
    gen = function(r)
        local function place() return { x = r:int(-4, 4) * 100000, y = r:int(5, 9) * 100000 } end
        return { x = r:int(-4, 4) * 100000, y = r:int(-9, -1) * 100000, z = r:int(-4, 4) * 100000, other = place(), hidden = r:int(-9000, 9000), runtime = r:bool(),
            origin = r:bool() and { X = r:int(-900000, 900000), Y = r:int(-900000, 900000), Z = r:int(-900000, 900000) } or { X = 0, Y = 0, Z = 0 }, dx = r:int(-20000, 20000) }
    end,
    check = function(w, c)
        P.setup(w)
        local pawnX, pawnY = c.x + c.dx - c.origin.X, c.y - c.origin.Y
        local all = world(w, {
            { level = "LS215", part = "Transport", x = c.x, y = c.y, z = c.z + 300000 },
            { level = "LS209", part = "Transport", x = c.other.x, y = c.other.y },
            { level = "LS104", part = "design", x = c.x + c.dx + c.hidden, y = c.y, visible = false },
            { level = "LS213", part = "design", x = c.x, y = c.y, z = c.z, runtime = c.runtime },

        })
        function w.statics:GetWorldOriginLocation() return c.origin end
        local pawn = P.object(w, "BP_Spyro_C", { GetWorld = function() return all end,
            K2_GetActorLocation = function() return { X = pawnX, Y = pawnY, Z = c.z - c.origin.Z + 50 } end })
        local level, at = w.require("lib.levels").current(pawn)
        assert(level == "LS213", "Spyro is in " .. tostring(level))
        assert(at.X == c.x - c.origin.X and at.Y == c.y - c.origin.Y and at.Z == c.z - c.origin.Z, "the level's origin is not in world space")
    end,
    breaks = {
        { file = LEVELS, old = "if not bestDist or dist < bestDist then", new = "if not bestDist then" },
        { file = LEVELS, old = [[if tryCall("LevelStreaming:IsLevelVisible", function() return sl:IsLevelVisible() end) == false then return end]], new = "" },
        { file = LEVELS, old = "return { X = t.X - origin.X, Y = t.Y - origin.Y, Z = t.Z - origin.Z }", new = "return { X = t.X, Y = t.Y, Z = t.Z }" },
        { file = LEVELS, old = " + (loc.Z - t.Z) ^ 2", new = "" },
        { file = LEVELS, old = [[return (ok and full) and full:match("([^%s]+)%.[^%.]*$") or nil]], new = "return nil" },
    },
}

H.property {
    name = "pending counts the sublevels on their way in, not those on their way out",
    world = "probe",
    gen = function(r)
        local list = {}
        for i = 1, r:int(1, 12) do
            list[i] = { level = "LS213", part = "design", loaded = r:bool(), visible = r:bool(), wantLoaded = r:bool(), wantVisible = r:bool() }
        end
        return { list = list }
    end,
    check = function(w, c)
        P.setup(w)
        local all, expected = world(w, c.list), 0
        for _, s in ipairs(c.list) do
            if (s.wantLoaded and not s.loaded) or (s.wantVisible and not s.visible) then expected = expected + 1 end
        end
        local pending, total = w.require("lib.levels").pending(P.object(w, "BP_Spyro_C", { GetWorld = function() return all end }))
        assert(pending == expected and total == #c.list, pending .. " pending, not " .. expected)
    end,
    breaks = {
        { file = LEVELS, old = "(wantLoaded and not sl:IsLevelLoaded())", new = "(wantLoaded ~= sl:IsLevelLoaded())" },
        { file = LEVELS, old = "(wantVisible and not sl:IsLevelVisible())", new = "(wantVisible ~= sl:IsLevelVisible())" },
    },
}

local function rotate(q, v)
    local tx, ty, tz = 2 * (q.Y * v.Z - q.Z * v.Y), 2 * (q.Z * v.X - q.X * v.Z), 2 * (q.X * v.Y - q.Y * v.X)
    return { X = v.X + q.W * tx + q.Y * tz - q.Z * ty, Y = v.Y + q.W * ty + q.Z * tx - q.X * tz, Z = v.Z + q.W * tz + q.X * ty - q.Y * tx }
end

-- FRotationMatrix's X and Y axes.
local function axesOf(rot)
    local function sc(d) return math.sin(math.rad(d)), math.cos(math.rad(d)) end
    local sp, cp = sc(rot.Pitch) local sy, cy = sc(rot.Yaw) local sr, cr = sc(rot.Roll)
    return { X = cp * cy, Y = cp * sy, Z = sp }, { X = sr * sp * cy - cr * sy, Y = sr * sp * sy + cr * cy, Z = -sr * cp }
end

H.property {
    name = "every replay starts with the take's chests: whole where they stood, broken ones broken, none doubled",
    world = "probe", cases = 60,
    gen = function(r)
        local chests = {}
        for i = 1, r:int(1, 10) do
            chests[i] = { part = r:pick { "design", "Loot", "Enemy", "ART_MASTER", "Art01" }, before = r:bool(0.3), during = r:bool(0.6), x = i * 100,
                overlaps = r:bool(0.4), Pitch = r:float(-80, 80), Yaw = r:float(-180, 180), Roll = r:float(-180, 180) }
        end
        return { chests = chests }
    end,
    check = function(w, c)
        P.setup(w)
        w.actors.BP_TreasureChest_BASE_C = {}
        local reloaded = { design = true, Loot = true, Enemy = true }
        local function chest(s, path, label, broken)
            local self
            self = P.add(w, "BP_TreasureChest_BASE_C", P.object(w, "BP_TreasureChest_BASE_C", {
                spec = s, z = 0,
                FalconLevelActorStateMachine = P.object(w, "SM", { CurrentState = P.object(w, broken and "State_Death" or "State_Idle") }),
                GetFullName = function() return path end,
                K2_GetActorLocation = function() return { X = s.x, Y = 0, Z = 0 } end,
                K2_GetActorRotation = function() return { Pitch = s.Pitch, Yaw = s.Yaw, Roll = s.Roll } end,
                GetActorScale3D = function() return { X = 1, Y = 1, Z = 1 } end,
                K2_DestroyActor = function()
                    P.free(self)
                    for i, o in ipairs(w.actors.BP_TreasureChest_BASE_C) do
                        if o == self then table.remove(w.actors.BP_TreasureChest_BASE_C, i) break end
                    end
                end,
            }, label))
            return self
        end
        local placed = {}
        local function load(i, s, broken)
            placed[i] = chest(s, string.format("Chest /LS224_X/Maps/LS224_%s.LS224_%s:PersistentLevel.Vase%d", s.part, s.part, i), "Vase" .. i, broken)
        end
        function w.statics:BeginDeferredActorSpawnFromClass(_, _, t, method)
            local s = nil
            for _, o in ipairs(c.chests) do if o.x == t.Translation.X then s = o end end
            local fresh = chest(s, "Chest /Game/GlobalPersistentLevel.PersistentLevel.New", "New", false)
            if s.overlaps and method ~= 1 then fresh.z = -17.6 end
            fresh.quat = t.Rotation
            return fresh
        end
        function w.statics:FinishSpawningActor() end
        local reset = w.require("lib.chestreset")
        for i, s in ipairs(c.chests) do load(i, s, s.before) end
        reset.noteBroken("T1", "LS224")
        for _ = 1, 2 do -- two replays; a chest broken once reloads broken for good
            reset.clearSpawned()
            for i, s in ipairs(c.chests) do
                local broken = s.before or s.during
                if not placed[i]:IsValid() then load(i, s, broken)
                elseif reloaded[s.part] or broken then placed[i]:K2_DestroyActor() load(i, s, broken) end
            end
            local before, had = reset.read("T1")
            reset.respawnAndLog("LS224", before, had, w.pc)
            local seen = {}
            for _, o in ipairs(w.actors.BP_TreasureChest_BASE_C) do
                local s = o.spec
                assert(not seen[s], "two chests in one place")
                seen[s] = true
                local broken = o.FalconLevelActorStateMachine.CurrentState:GetFName():ToString() == "State_Death"
                assert(broken == (s.before or s.during and not reloaded[s.part]), "a chest is " .. (broken and "broken" or "whole"))
                assert(o.z == 0, "the spawned chest moved")
                if o.quat then
                    for k, axis in ipairs({ axesOf(s) }) do
                        local got = rotate(o.quat, k == 1 and { X = 1, Y = 0, Z = 0 } or { X = 0, Y = 1, Z = 0 })
                        for d, v in pairs(axis) do H.near(got[d], v, 1e-9, "axis " .. k .. d) end
                    end
                end
            end
            for _, s in ipairs(c.chests) do assert(seen[s], "a chest is gone") end
        end
        -- A chest a replay stood in for, broken again by the player, is broken for the next take.
        local respawned = 0
        for _, o in ipairs(w.actors.BP_TreasureChest_BASE_C) do
            if o.quat then respawned = respawned + 1 o:K2_DestroyActor() end
        end
        reset.noteBroken("T2", "LS224")
        local listed, known = 0, reset.read("T1")
        for chest in pairs((reset.read("T2"))) do if not known[chest] then listed = listed + 1 end end
        assert(listed == respawned, respawned .. " respawned chests were broken, " .. listed .. " listed")
        reset.update("LS209")
        for _, o in ipairs(w.actors.BP_TreasureChest_BASE_C) do assert(not o.quat, "a spawned chest stands in the next level") end
        P.untouched(w)
    end,
    breaks = {
        { file = CHESTS, old = "local ALWAYS_SPAWN = 1", new = "local ALWAYS_SPAWN = 2" },
        { file = CHESTS, old = "if brokenAtStart[c.name] then", new = "if false then" },
        { file = CHESTS, old = "for _, s in ipairs(spawned) do", new = "for _, s in ipairs({}) do" },
        { file = CHESTS, old = "if suffix and RELOADED[suffix:lower()] then", new = "if suffix then" },
        { file = CHESTS, old = "pcall(function() entry.actor:K2_DestroyActor() end)", new = "" },
        { file = CHESTS, old = "Z = cr * cp * sy - sr * sp * cy", new = "Z = cr * cp * sy + sr * sp * cy" },
    },
}

H.property {
    name = "a replay starts with the take's spirit particles, and only where the game has them",
    world = "probe",
    gen = function(r) return { take = r:int(0, 9), now = r:int(0, 9), writable = r:bool(), spyro2 = r:bool(0.8), old = r:bool(0.2) } end,
    check = function(w, c)
        P.setup(w)
        local count, cleared = c.spyro2 and c.take or -1, false
        local param = setmetatable({}, { __newindex = function(_, _, v) if c.writable and cleared then count = v end end })
        local gs = P.object(w, "GameState", {
            ["get player inventory item count"] = function(_, _, _, out) out["item count"] = count end,
            ["clear spirit particles"] = function() count, cleared = 0, true end,
            ["Add Spirit Particle"] = function() count = count + 1 end,
            ["checkpoint save - s2 spirit particles"] = { saveDataList = { { itemParamList = { saveParams = { param } } } } },
        })
        function w.statics:GetGameState() return gs end
        local state = w.require("lib.replaystate")
        if not c.old then state.save("T1", w.pc) end
        if c.spyro2 then count = c.now end
        local saved = state.read("T1")
        assert((saved and saved.spirit) == (c.spyro2 and not c.old and c.take or nil), "saved " .. tostring(saved and saved.spirit))
        state.applyAndLog(w.pc, saved, "before the reload")
        local expected = not c.spyro2 and -1 or c.old and c.now or c.take
        assert(count == expected, count .. " particles, not " .. expected)
    end,
    breaks = {
        { file = WORLD, old = [[if not ok or type(count) ~= "number" or count < 0 then]], new = [[if not ok or type(count) ~= "number" then]] },
        { file = WORLD, old = [[if now == n then return now, "written" end]], new = [[if true then return now, "written" end]] },
    },
}

-- Cowleks whose AI asks for a random walk; `asked` is each frame's request, used by the next frame's movement.
local function cowleks(w, n, r, stateAt)
    local list = {}
    w.actors.BP_Cowlek_C = {}
    for i = 1, n do
        local states = {}
        for _, s in ipairs({ "Wander", "Flee" }) do
            states[s] = P.object(w, "State", { State = { MovementMode = s == "Wander" and 10 or 3 } }, s .. "State")
        end
        local cmc = P.object(w, "CMC", { RequestedVelocity = { X = 0, Y = 0, Z = 0 }, bHasRequestedVelocity = false })
        local enemy = P.object(w, "FalconEnemy")
        local e = { name = "Cowlek_" .. i, cmc = cmc, velocity = { 0, 0 } }
        e.actor = P.add(w, "BP_Cowlek_C", P.object(w, "BP_Cowlek_C", { FalconEnemy = enemy, CharacterMovement = cmc }, e.name))
        local class = P.object(w, "Class", { GetSuperStruct = function() return nil end }, "BP_Cowlek_C")
        function e.actor:GetClass() return class end
        function enemy:GetOuter() return e.actor end
        P.add(w, "FalconEnemyComponent", enemy)
        function e.frame(t)
            local q = cmc.RequestedVelocity
            local size = math.sqrt(q.X ^ 2 + q.Y ^ 2)
            local speed = e.state == "Flee" and 200 or 55
            e.velocity = cmc.bHasRequestedVelocity and size > 0 and { q.X / size * speed, q.Y / size * speed } or { 0, 0 }
            e.state = stateAt(i, t)
            enemy.CurrentState = states[e.state]
            local angle = r:float(-math.pi, math.pi)
            cmc.bHasRequestedVelocity = r:bool(0.8)
            cmc.RequestedVelocity = { X = math.cos(angle) * 1650, Y = math.sin(angle) * 1650, Z = 0 }
            e.asked = { X = cmc.RequestedVelocity.X, Y = cmc.RequestedVelocity.Y, has = cmc.bHasRequestedVelocity }
        end
        list[i] = e
    end
    return list
end

H.property {
    name = "a replayed wanderer is asked for what the recording asked at that moment, and any other state is its own",
    world = "probe", cases = 40,
    gen = function(r) return { fps = P.HIGH(r), n = r:int(1, 4), seed = r:int(1, 1e6), older = r:bool(), late = r:float(0, 0.3) } end,
    check = function(w, c)
        P.setup(w)
        local r = H.rng(c.seed)
        local function stateAt(shift) return function(i, t) return math.sin((t - shift) * 5 + i) > -0.3 and "Wander" or "Flee" end end
        local moves, classes = w.require("lib.npcmoves"), { "BP_Cowlek_C" }
        local list, asked, trace = cowleks(w, c.n, r, stateAt(0)), {}, {}
        for _, e in ipairs(list) do trace[#trace + 1] = "# actor," .. e.name .. ",BP_Cowlek_C,alive" end
        local record = moves.openRecord(".\\replay_T1_npcmoves.csv", classes)
        for k = 0, 60 do
            for i, e in ipairs(list) do
                e.frame(k / 30)
                asked[i] = asked[i] or {}
                asked[i][k] = { t = k / 30, X = e.asked.X, Y = e.asked.Y, has = e.asked.has, state = e.state }
                trace[#trace + 1] = string.format("%.5f,%s,0,0,0,%.3f,%.3f,0,1,0", k / 30, e.name, e.velocity[1], e.velocity[2])
            end
            moves.sampleRecord(record, k / 30)
        end
        moves.closeRecord(record)
        if c.older then
            w.files[".\\replay_T1_npcmoves.csv"] = nil
            w.files[".\\replay_T1_ref_actors.csv"] = table.concat(trace, "\n") .. "\n"
        end
        list = cowleks(w, c.n, r, stateAt(c.late))
        local play = moves.openPlay(moves.read("T1", classes), "", classes)
        for j = 0, math.floor(1.9 * c.fps) do
            local t = j / c.fps
            for _, e in ipairs(list) do e.frame(t) end
            moves.feed(play, t, 1 / c.fps)
            for i, e in ipairs(list) do
                local k = 0
                while tonumber(string.format("%.5f", (k + 1) / 30)) <= t + 0.5 / c.fps do k = k + 1 end
                local then_ = asked[i][k]
                local q, has = e.cmc.RequestedVelocity, e.cmc.bHasRequestedVelocity
                local feeds = e.state == "Wander" and then_.state == "Wander"
                if c.older then feeds = e.state == "Wander" and not (then_.state == "Flee" and then_.has) end
                local want = feeds and then_ or e.asked
                assert(has == want.has, "asked to move: " .. tostring(has))
                if has then H.near(math.atan(q.Y, q.X), math.atan(want.Y, want.X), 1e-3, "heading") end
            end
        end
        assert(not P.logged(w, "failed"), P.logged(w, "failed"))
    end,
    breaks = {
        { file = MOVES, old = "if wander and not row.skip", new = "if not row.skip" },
        { file = MOVES, old = "(row.state == nil or row.state == name)", new = "true" },
        { file = MOVES, old = "local n = r[k + 1]", new = "local n = r[k]" },
        { file = MOVES, old = "skip = not walking and speed >= WALK_LIMIT", new = "skip = false" },
    },
}

H.property {
    name = "a fed wander request is the walk speed over this frame's time, and a walker npcwalk steers all the way keeps its own",
    world = "probe", cases = 40,
    gen = function(r) return { fps = P.HIGH(r), accel = r:pick { 100, 512, 2048, 4096 }, seed = r:int(1, 1e6) } end,
    check = function(w, c)
        P.setup(w)
        local moves, classes = w.require("lib.npcmoves"), { "BP_Cowlek_C" }
        local list = cowleks(w, 1, H.rng(c.seed), function() return "Wander" end)
        local e, rows = list[1], {}
        e.cmc.MaxAcceleration = c.accel
        for k = 0, 60 do rows[#rows + 1] = string.format("%.5f,%s,WanderState,1,1650,0,0", k / 30, e.name) end
        w.files[".\\replay_T1_npcmoves.csv"] = table.concat(rows, "\n") .. "\n"
        local play = moves.openPlay(moves.read("T1", classes), "", classes)
        local steered = c.accel / c.fps ^ 2 < 1 / 64 -- npcwalk's own test for a walker that never cruises
        for j = 0, 30 do
            e.frame(j / c.fps)
            local own = e.asked
            moves.feed(play, j / c.fps, 1 / c.fps)
            local q = e.cmc.RequestedVelocity
            if steered then assert(q.X == own.X and q.Y == own.Y, "its own request was replaced")
            else H.near(q.X, 1650 * c.fps / 30, 1650 * c.fps / 30000, "request") end
        end
        assert(not P.logged(w, "failed"), P.logged(w, "failed"))
    end,
    breaks = {
        { file = MOVES, old = "if not e.slowAccel or e.slowAccel * dt * dt >= GRID_STEP / 2 then return false end", new = "if true then return false end" },
        { file = MOVES, old = "local scale = (rowDt > 0 and dt > 0) and rowDt / dt or 1", new = "local scale = 1" },
    },
}

H.property {
    name = "a level's readable name comes from its own package, with spaces",
    world = "probe",
    check = function(w)
        w.stubs.UEHelpers = {}
        w.stubs["lib.log"] = setmetatable({}, { __call = function() end })
        local levels = w.require("lib.levels")
        for _, c in ipairs {
            { "/LS103_DarkHollow/Maps/LS103_design", "LS103", "Dark Hollow" }, { "/LS315_SgtByrdBase/Maps/LS315_art", "LS315", "Sgt Byrd Base" },
            { "/LS201_SummerForest_Home/Maps/LS201_design", "LS201", "Summer Forest Home" }, { "/LS103_DarkHollow/Maps/LS103_design", "LS104", nil },
        } do
            local got = levels.readable(c[1], c[2])
            assert(got == c[3], tostring(got))
        end
    end,
    breaks = { { file = "probe:lib/levels.lua", old = '"^/" .. level .. "_([^/]+)/"', new = '"^/%w+_([^/]+)/"' } },
}
