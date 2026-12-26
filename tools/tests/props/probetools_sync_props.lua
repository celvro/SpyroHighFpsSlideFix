-- tools/sync.lua as the mirror target: docs/findings/mirror-sync.md, "A challenge under way".
local H = require("harness")
local M = require("probetools_model")
local FILE, STATE = "probe:tools/sync.lua", "probe:lib/syncstate.lua"
local DIR = "D:\\s"

local function named(name) return { IsValid = function() return true end, GetFName = function() return { ToString = function() return name end } end } end

-- A target game in LS302. game.chars: what stands there; game.actors: its level actors' names. A reload takes away
-- everything spawned and brings the placed characters back alive, except those in game.lost. game.chests: name -> chest.
local function target(w)
    M.files(w)
    local g = { chars = {}, actors = {}, chests = {}, treasure = 0, lost = {}, reloads = 0, up = 0, spyro = { x = 0, y = 0, z = 0, vx = 0, vy = 0, vz = 0, mode = 1, custom = 0, skating = 0 } }
    local address = 0
    function g.add(name, class, placed, dead)
        address = address + 1
        local c = { name = name, class = class, placed = placed, dead = dead, address = address }
        local actor = named(name)
        function actor:GetAddress() return c.address end
        function actor:GetClass() return named(class) end
        function actor:HasAnyFlags() return placed end
        function actor:IsDead() return c.dead end
        function actor:GetOuter() return actor end
        function actor:K2_GetActorLocation() return { X = 0, Y = 0, Z = g.up } end
        function actor:K2_GetActorRotation() return { Pitch = 0, Yaw = 0, Roll = 0 } end
        function actor:K2_SetActorLocationAndRotation(at) c.height = at.Z end
        function actor:K2_DestroyActor() g.chars[name] = nil end
        c.actor = actor
        c.fe = { IsValid = function() return true end, GetOuter = function() return actor end,
                 BP_ChangeState = function() c.dead = true end, BP_ChangeState_StateComponent = function() end }
        g.chars[name] = c
    end
    function g.addChest(name, broken, placed)
        local chest = named(name)
        function chest:GetClass() return named("BP_Chest_C") end
        function chest:HasAnyFlags() return placed end
        function chest:K2_GetActorLocation() return { X = 10, Y = 20, Z = 30 } end
        chest.FalconLevelActorStateMachine = named("machine")
        chest.FalconLevelActorStateMachine.CurrentState = named(broken and "State_Death" or "State_Default")
        chest.placed = placed
        g.chests[name] = chest
    end
    w.env.FName = function(name) return name end
    w.env.FindFirstOf = function() return nil end
    w.env.FindAllOf = function(class)
        local list = {}
        if class == "QuestLevelActor" and g.quest then
            local quest = named("Quest")
            function quest:IsActive() return true end
            return { quest }
        end
        if class == "BP_TreasureChest_BASE_C" then for _, chest in pairs(g.chests) do list[#list + 1] = chest end end
        for _, c in pairs(g.chars) do
            c.fe.CurrentState = named(c.dead and "FalconEnemyState_Death" or "FalconEnemyState_Idle")
            if class == "Character" then list[#list + 1] = c.actor elseif class == "FalconEnemyComponent" then list[#list + 1] = c.fe end
        end
        return list
    end
    local gs = {}
    gs["get player inventory item count"] = function(_, _, _, out) out["item count"] = g.treasure end
    w.stubs["UEHelpers"] = { GetGameplayStatics = function() return { GetGameState = function() return gs end } end }
    local commands = {}
    w.stubs["lib.cmd"] = { register = function(name, fn) commands[name] = fn end }
    w.stubs["lib.levels"] = { current = function() return "LS302", { X = 0, Y = 0, Z = g.up } end }
    w.stubs["lib.playerready"] = M.any { sublevelOf = function() return "LS302_design" end, derives = function() return false end }
    w.stubs["lib.chestreset"] = M.any {
        respawnAndLog = function(_, broken)
            for name, chest in pairs(g.chests) do
                if chest.placed and not broken[name] and chest.FalconLevelActorStateMachine.CurrentState:GetFName():ToString() == "State_Death" then
                    g.chests[name] = nil
                    g.addChest(name .. "_fresh", false, false)
                    return
                end
            end
        end,
    }
    w.stubs["lib.replaystate"] = M.any {}
    w.stubs["lib.controller"] = { get = function() return {} end }
    w.stubs["lib.skillpoints"] = { note = function() return g.point or false end, restore = function(_, had) g.point = had return had == false and "38" or nil end }
    w.stubs["lib.nudge"] = M.any { new = function() return {} end }
    w.stubs["lib.levelstate"] = {
        destroyed = function() return false end, changed = function() return {} end, restore = function() return {}, {}, {} end,
        read = function()
            local live = {}
            for name, chest in pairs(g.chests) do
                if chest.placed then live["LS302_design/" .. name] = { actor = chest, class = "BP_Chest_C", chest = true } end
            end
            return live
        end,
        write = function(file, captured) for name in pairs(captured.found) do file:write("A\t", name, "\tBP_X_C\nK\t@hidden\t0\n") end end,
        capture = function()
            local found = w.stubs["lib.levelstate"].read()
            -- g.actors[name]: the character it hangs on, or true.
            for name, on in pairs(g.actors) do
                local actor = named(name)
                function actor:GetAttachParentActor() return on ~= true and g.chars[on].actor or nil end
                found[name] = { actor = actor, class = "BP_X_C", keys = { ["@hidden"] = "0" } }
            end
            return { found = found }
        end,
        reader = function()
            local take, keys = { actors = {}, sublevels = {} }, nil
            return take, function(line)
                local kind, a, b = line:match("^(%u)\t([^\t]*)\t(.*)$")
                if kind == "A" then keys = {} take.actors[a] = { class = b, keys = keys } take.sublevels[a:match("^[^/]*")] = true
                elseif kind == "K" then keys[a] = b end
            end
        end,
    }
    local done, left
    w.stubs["lib.levelreset"] = {
        byTravel = function() return false end,
        reload = function(_, _, onDone) g.reloads, done, left = g.reloads + 1, onDone, 1 return true end,
        update = function(_, r)
            left = left - r.dt
            if left > 0 then return end
            for name, c in pairs(g.chars) do if not c.placed then g.chars[name] = nil elseif not g.lost[name] then c.dead = false end end
            done(false, nil)
        end,
    }
    w.stubs["lib.spyroplace"] = {
        read = function() local s = {} for k, v in pairs(g.spyro) do s[k] = v end return s end,
        place = function(_, _, _, s) for k, v in pairs(s) do g.spyro[k] = v end end,
    }
    local sync = w.require("tools.sync")
    local state = w.require("lib.syncstate")
    commands["mirror"](nil, { role = "target" }, { rest = "role=target dir=" .. DIR })

    -- The source's state as a file. Characters: { name, class, placed, dead }.
    function g.export(name, chars, actors, spyro, chests)
        local st = state.new("LS302")
        st.chests, st.levelItems[1] = chests or {}, 0
        for k, v in pairs(spyro or { x = 0, y = 0, z = 0, mode = 1, custom = 0, skating = 0 }) do st.spyro[k] = v end
        for _, c in ipairs(chars) do
            st.chars[c[1]] = { class = c[2], placed = c[3], dead = c[4], x = 0, y = 0, z = 0, yaw = 0, vx = 0, vy = 0, vz = 0, mode = 1,
                               state = c[4] and "FalconEnemyState_Death" or "FalconEnemyState_Idle" }
        end
        local f = w.env.io.open(DIR .. "\\" .. name, "w")
        state.write(f, st, function(file)
            for _, a in ipairs(actors or {}) do
                file:write("A\t", a[1], "\tBP_X_C\n")
                if a[2] then file:write("K\t@hidden\t0\n") end
            end
        end)
        f:close()
        w.files[DIR .. "\\sync_request.txt"] = DIR .. "\\" .. name .. "\n"
    end
    -- Where the source's Spyro is now.
    function g.note(spyro)
        local st = state.new("LS302")
        for k, v in pairs(spyro) do st.spyro[k] = v end
        st.gameClock = state.utc()
        local f = w.env.io.open(DIR .. "\\sync_spyro.txt", "w")
        state.write(f, st) f:close()
    end
    local pawn = { GetAddress = function() return 0 end }
    g.commands, g.pawn = commands, pawn
    function g.run(seconds, each)
        for _ = 1, seconds * 100 do
            w.clock = w.clock + 0.01
            if each then each() end
            sync.update(pawn, {}, {}, { dt = 0.01 })
        end
    end
    function g.events(kind)
        local n, last = 0, nil
        for line in (w.files[DIR .. "\\sync_events.txt"] or ""):gmatch("[^\n]+") do
            if line:find("\t" .. kind .. "\t", 1, true) then n, last = n + 1, line end
        end
        return n, last
    end
    return g
end

local LIZARD = "BP_CES3355_ScarletLizard_Free_C"

H.property {
    name = "a sync in a level with a running quest reloads nothing, and a skill point it sets off is taken back",
    world = "probe", cases = 10,
    gen = function(r) return { quest = r:bool(), had = r:bool(), presses = r:int(1, 3) } end,
    check = function(w, c)
        local g = target(w)
        g.quest, g.point = c.quest, c.had
        g.add("Ram", "BP_Ram_C", true, true)
        for i = 1, c.presses do
            g.export("a" .. i .. ".txt", { { "Ram", "BP_Ram_C", true, false } })
            g.run(0.15, function() if g.events("import-start") > 0 then g.point = true end end)
        end
        g.run(6)
        assert(g.reloads == (c.quest and 0 or 1), g.reloads .. " reloads")
        assert(g.point == c.had, "the skill point is " .. tostring(g.point))
    end,
    breaks = { { file = "probe:tools/sync.lua", old = [=[or questsRun() and "its quests would start over"]=], new = "" },
        { file = "probe:tools/sync.lua", old = [=[if status ~= "replaced" then restorePoints(j) end]=], new = "" },
        { file = "probe:tools/sync.lua", old = "j.points = old.points", new = "j.points = nil" } },
}

H.property {
    name = "a sync puts characters at the source's height in the level, wherever each game loaded it",
    world = "probe", cases = 5,
    gen = function(r) return { up = r:pick { -300000, 300000, 100000 } } end,
    check = function(w, c)
        local g = target(w)
        g.up = c.up
        g.add("Frog", "BP_Frog_C", true, false)
        g.export("a.txt", { { "Frog", "BP_Frog_C", true, false } })
        g.run(3)
        assert(g.chars.Frog.height == c.up, "put at " .. tostring(g.chars.Frog.height))
        local _, done = g.events("import-done")
        assert(done and not done:find("characters %d+ of"), done)
    end,
    breaks = { { file = "probe:tools/sync.lua", old = "Z = want.z + origin.z", new = "Z = want.z" },
        { file = "probe:tools/sync.lua", old = "z = o.Z } or nil", new = "z = 0 } or nil" } },
}

H.property {
    name = "a sync in a challenge reloads nothing: its enemies stay, the ones caught in the source are caught here too",
    world = "probe", cases = 20,
    gen = function(r) return { lizards = r:int(2, 15), caught = r:int(1, 15), rhynocs = r:int(1, 13), deadHere = r:bool() } end,
    check = function(w, c)
        local g = target(w)
        local chars, actors = {}, {}
        for i = 1, c.lizards do
            g.add("Lizard_" .. i, LIZARD, false, false)
            chars[i] = { "Lizard_" .. i, LIZARD, false, i <= c.caught }
        end
        g.add("Frog", "BP_Frog_C", true, c.deadHere)
        chars[#chars + 1] = { "Frog", "BP_Frog_C", true, false }
        -- Gems the target has collected: names without values in the file.
        for i = 1, c.rhynocs do actors[i] = { "LS302_design/Gem_" .. i, false } end
        g.export("a.txt", chars, actors)
        g.run(3)
        assert(g.reloads == 0, "reloaded")
        assert(g.events("import-done") == 1, "not done")
        for i = 1, c.lizards do
            local lizard = g.chars["Lizard_" .. i]
            assert(lizard, "lizard " .. i .. " is gone")
            assert(lizard.dead == (i <= c.caught), "lizard " .. i .. " is not as in the source")
        end
    end,
    breaks = {
        { file = STATE, old = [[return shared > 0 and shared .. " spawned enemies" or nil]], new = "return nil" },
        { file = FILE, old = "want.class == c.class and syncstate.spawnedEnemy(want)", new = "false" },
    },
}

H.property {
    name = "collected gems and dead enemies' bodies are no reason to reload",
    world = "probe", cases = 10,
    gen = function(r) return { gems = r:int(1, 6), bodies = r:int(1, 13) } end,
    check = function(w, c)
        local g = target(w)
        local chars, actors = {}, {}
        for i = 1, c.bodies do
            chars[i] = { "Rhynoc_" .. i, "BP_Rhynoc_C", true, true }
            actors[#actors + 1] = { "LS302_design/Rhynoc_" .. i, false }
        end
        for i = 1, c.gems do actors[#actors + 1] = { "LS302_design/Gem_" .. i, false } end
        g.export("a.txt", chars, actors)
        g.run(3)
        assert(g.reloads == 0, "reloaded")
        assert(g.events("import-done") == 1, "not done")
    end,
    breaks = { { file = STATE, old = "if e.keys and next(e.keys) and not target.actors[name]", new = "if e.keys and not target.actors[name]" } },
}

H.property {
    name = "what a reload did not bring back sets off no second one, what it did bring back does when it is gone again",
    world = "probe", cases = 10,
    gen = function(r) return { more = r:int(1, 4) } end,
    check = function(w, c)
        local g = target(w)
        g.add("Ram", "BP_Ram_C", true, true)
        g.lost.Ram = true
        g.add("Sheep", "BP_Sheep_C", true, true)
        local chars = { { "Ram", "BP_Ram_C", true, false }, { "Sheep", "BP_Sheep_C", true, false } }
        for i = 1, 1 + c.more do g.export(i .. ".txt", chars) g.run(4) end
        assert(g.events("import-done") == 1 + c.more, "imports done: " .. g.events("import-done"))
        assert(g.reloads == 1, g.reloads .. " reloads")
        g.chars.Sheep.dead = true
        g.export("again.txt", chars) g.run(4)
        assert(g.reloads == 2, "the sheep that died again was not brought back")
    end,
    breaks = {
        { file = FILE, old = "for _, name in ipairs(gone) do tried[name] = true end", new = "" },
        { file = STATE, old = "if not still[name] then tried[name] = nil end", new = "" },
    },
}

H.property {
    name = "presses during an import end in one import, the newest, under one reload",
    world = "probe", cases = 20,
    gen = function(r) return { presses = r:int(1, 6), every = r:float(0.02, 0.15), reload = r:bool() } end,
    check = function(w, c)
        local g = target(w)
        g.add("Ram", "BP_Ram_C", true, c.reload)
        local chars = { { "Ram", "BP_Ram_C", true, false } }
        for i = 0, c.presses do
            g.export(i .. ".txt", chars, nil, { x = 1000 * i, y = 0, z = 0, mode = 1, custom = 0, skating = 0 })
            g.run(c.every)
        end
        g.run(4)
        local n, last = g.events("import-done")
        assert(n == 1, n .. " imports ran to their end")
        assert(last:find("\t" .. c.presses .. ".txt\t", 1, true), "ended with " .. last)
        assert(g.spyro.x == 1000 * c.presses, "Spyro at " .. g.spyro.x)
        assert(g.reloads == (c.reload and 1 or 0), g.reloads .. " reloads")
        assert(not g.chars.Ram.dead, "the reload under way was dropped")
    end,
    breaks = {
        { file = FILE, old = [[mirror.role == "target" and os.clock()]], new = [[mirror.role == "target" and not job and os.clock()]] },
        { file = FILE, old = [[if old.phase == "reload" then]], new = "if false then" },
    },
}

H.property {
    name = "an import leaves Spyro where the source's is at its end, not where he was at the press or the last note",
    world = "probe", cases = 20,
    gen = function(r) return { speed = r:float(0, 450), reload = r:bool() } end,
    check = function(w, c)
        local g = target(w)
        g.add("Ram", "BP_Ram_C", true, c.reload)
        local ran, noted = 0, -1
        local function spyro() return { x = c.speed * ran, y = 0, z = 0, vx = c.speed, vy = 0, vz = 0, mode = 6, custom = 4, skating = 1 } end
        g.export("a.txt", { { "Ram", "BP_Ram_C", true, false } }, nil, { x = 0, y = 0, z = 0, mode = 1, custom = 0, skating = 0 })
        local gap
        g.run(4, function()
            ran = ran + 0.01
            if ran - noted >= 0.1 then g.note(spyro()) noted = ran end
            if not gap and g.events("import-done") == 1 then gap = math.abs(g.spyro.x - spyro().x) + 0 end
        end)
        assert(gap, "not done")
        assert(gap <= c.speed * 0.02 + 0.1, gap .. " units behind the source")
        assert(g.spyro.custom == 4, "not skating")
    end,
    breaks = {
        { file = FILE, old = "if followSource(j, true) then j.phase", new = "if false then j.phase" },
        { file = FILE, old = "return j.noted and syncstate.ahead(j.source.spyro, utc() - j.noted) or j.source.spyro", new = "return j.source.spyro" },
    },
}

H.property {
    name = "a dead enemy's shield is left out of a state file, a living one's and any other actor are in it",
    world = "probe", cases = 5,
    gen = function(r) return { dead = r:bool() } end,
    check = function(w, c)
        local g = target(w)
        g.add("Rhynoc", "BP_Rhynoc_C", true, c.dead)
        g.actors["LS302_design/Shield"], g.actors["LS302_design/Door"] = "Rhynoc", true
        g.commands["sync-export"]({ pawn = g.pawn, pc = {}, cmc = {} }, {}, { rest = "D:\\out.txt" })
        local text = w.files["D:\\out.txt"]
        assert(text:find("LS302_design/Door", 1, true), "the door is missing")
        assert((text:find("LS302_design/Shield", 1, true) == nil) == c.dead, "shield of a rhynoc, dead: " .. tostring(c.dead))
    end,
    breaks = { { file = FILE, old = "if byDead then", new = "if false then" } },
}

H.property {
    name = "a chest broken only here is replaced without a reload, and the fresh one counts as that chest from then on",
    world = "probe", cases = 3,
    gen = function(r) return { again = r:int(1, 3) } end,
    check = function(w, c)
        local g = target(w)
        g.addChest("Basket5", true, true)
        for i = 1, c.again do
            g.export(i .. ".txt", {}, nil, nil, { ["LS302_design/Basket5"] = { class = "BP_Chest_C", state = "State_Default" } })
            g.run(3)
        end
        local n, last = g.events("import-done")
        assert(n == c.again and g.reloads == 0, n .. " done, " .. g.reloads .. " reloads")
        assert(last:find(" 0 categories differ", 1, true), last)
    end,
    breaks = { { file = FILE, old = "< 3 then standins[id] = chest end", new = "< 3 then end" } },
}

H.property {
    name = "an import in a game with more treasure than the source does not wait for gems",
    world = "probe", cases = 5,
    gen = function(r) return { more = r:int(1, 30) } end,
    check = function(w, c)
        local g = target(w)
        g.treasure = c.more
        g.add("Rhynoc", "BP_Rhynoc_C", true, false)
        g.export("a.txt", { { "Rhynoc", "BP_Rhynoc_C", true, true } })
        g.run(1.5)
        assert(g.chars.Rhynoc.dead, "not killed")
        assert(g.events("import-done") == 1, "still waiting after 1.5 s")
    end,
    breaks = { { file = FILE, old = "or 0) >= (j.source", new = "or 0) == (j.source" } },
}
