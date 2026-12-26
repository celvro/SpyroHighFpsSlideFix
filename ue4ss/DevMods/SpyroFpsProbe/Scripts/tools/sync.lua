-- Cross-game sync for mirror play: one game writes its level's state, another takes it over (docs/findings/mirror-sync.md).

-- Commands:
--   sync-export [<file or folder>]             writes the state file (default: sync_<stamp>.txt in the probe folder)
--   sync-diff <file>                           what this game has otherwise than the file, per category
--   sync-import [reload=auto|always|never] <file>   makes this game's level match the file
--   mirror role=source|target|off [nudge=off] [dir=<folder>]    source: L2, or Insert, exports and asks the target;
--                                              target: imports what the source asks for (sync_request.txt in the folder;
--                                              a newer request replaces the import in progress),
--                                              and between syncs stands where the source stands (lib/nudge.lua)
-- Log lines: "sync: ..." for every export, import step and difference left.
-- Each export and import adds a line to sync_events.txt beside the state file:
--   <seconds since 1970> <local time> <event> <game folder> <level> <state file> utc=<seconds> <details>
local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local paths = require("lib.paths")
local cmd = require("lib.cmd")
local levels = require("lib.levels")
local levelstate = require("lib.levelstate")
local levelreset = require("lib.levelreset")
local playerready = require("lib.playerready")
local chestreset = require("lib.chestreset")
local replaystate = require("lib.replaystate")
local spyroplace = require("lib.spyroplace")
local nudge = require("lib.nudge")
local syncstate = require("lib.syncstate")
local skillpoints = require("lib.skillpoints")
local controller = require("lib.controller")

local sync = {}

local WAS_LOADED = 0x00080000 -- RF_WasLoaded: placed in the level, not spawned
-- EInventoryType. These the game state holds as numbers, which can be set: life orbs, health, butterflies.
local PARAM_ITEMS = { 19, 20, 37 }
-- These it counts from the save records of what was collected, here in this level only: treasure, Spyro 1 eggs,
-- dragons, orbs, green orbs, talismans, Spyro 3 eggs and bonus eggs. Not the gem colours: docs/findings/mirror-sync.md.
local RECORD_ITEMS = { 1, 15, 16, 17, 23, 28, 29, 50 }
local LOOT_CLASS = "BP_Loot_BASE_C"
local CHEST_CLASS = "BP_TreasureChest_BASE_C"
local AGAIN_AFTER = 0.3       -- seconds after the first pass: the reloaded actors' own start-up has run by then
local CHECK_AFTER = 0.3       -- then before the result is read: destroyed actors are gone by then
local CHECK_AFTER_RELOAD = 1  -- reloaded prompts and icons have turned to the camera by then
local SPYRO_FRESH = 0.5
local CATCH_UP = 0.1          -- seconds he is held on the source's Spyro at the very end: a landing takes a frame
local FOLLOW_FOR = 4          -- seconds after an import in which late gems of its kills and chests are collected
local FOLLOW_EVERY = 0.25
local GEM_ITEM = 1            -- EInventoryType::EIT_Treasure
local DEATH_WAIT = 12         -- seconds a check waits for a character that was told to die
local DEATH_POLL = 0.5
local LEVEL_EVERY = 0.5       -- seconds between looks for the level while no import runs
local POLL_EVERY = 0.1        -- seconds between a target's looks for a request, and between a source's notes on Spyro
local PAD_BUTTON = "Gamepad_LeftTrigger" -- L2, the game's own camera centering
local GAME = paths.modDir:match("([^/\\]+)[/\\]Falcon[/\\]Binaries") or "game"

local job = nil      -- the import in progress
local mirror = nil   -- { role, dir, drift = nudge.new() for a target that is nudged }
local wanted = false -- the source's key or pad button was pressed
local testJob = nil  -- sync-test's
local padKey, padDown = nil, false
local exports = 0
local tried = {}     -- names a reload was run for in triedLevel and that may still be gone
local triedLevel = nil
local standins = {}  -- "sublevel/chest" -> the fresh chest an import put in place of that broken one
local lastPoll, lastTold, lastFollowed = 0, 0, 0

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end
local function nameOf(o) return o:GetFName():ToString() end
local function folderOf(path) return path:match("^(.*)[/\\][^/\\]*$") or "." end
local function fileOf(path) return path:match("([^/\\]*)$") end
-- Written whole or not at all: the other game reads it at any moment.
local function writeAtomic(path, write)
    local file = io.open(path .. ".tmp", "w")
    if not file then return false end
    write(file)
    file:close()
    os.remove(path)
    return os.rename(path .. ".tmp", path) ~= nil
end
local function requestPath(dir) return dir .. "\\sync_request.txt" end
local function spyroPath(dir) return dir .. "\\sync_spyro.txt" end

-- ---------------------------------------------------------------- events

local utc = syncstate.utc

local function event(statePath, what, level, detail)
    local now = os.time()
    local file = io.open(folderOf(statePath) .. "\\sync_events.txt", "a")
    if not file then return end
    file:write(string.format("%d\t%s\t%s\t%s\t%s\t%s\tutc=%.4f\t%s\n", now, os.date("%Y-%m-%d %H:%M:%S", now), what, GAME,
        tostring(level), fileOf(statePath), utc(),
        (tostring(detail or ""):gsub("[\t\r\n]", " "))))
    file:close()
end

-- ---------------------------------------------------------------- reading the game

-- The level Spyro is in and where it lies: every position in a state file is relative to that, which differs per load.
local function levelOrigin(pawn)
    local level, o = levels.current(pawn)
    return level, o and { x = o.X, y = o.Y, z = o.Z } or nil
end

-- The same for reads many times a second: finding the level visits every sublevel.
local soon = { address = nil, at = 0 }
local function levelOriginSoon(pawn)
    local now, address = os.clock(), pawn:GetAddress()
    if address ~= soon.address or now >= soon.at then
        soon.address, soon.at = address, now + LEVEL_EVERY
        soon.level, soon.origin = levelOrigin(pawn)
    end
    return soon.level, soon.origin
end

local function gameState(pawn) return UEHelpers.GetGameplayStatics():GetGameState(pawn) end

local function itemCount(gs, id, levelOnly)
    local out = {}
    local ok = pcall(function() gs["get player inventory item count"](gs, id, levelOnly == true, out) end)
    local n = ok and out["item count"] or nil
    return type(n) == "number" and math.floor(n + 0.5) or nil
end

-- owner address -> the name of its enemy state
local function enemyStates()
    local states = {}
    for _, fe in ipairs(FindAllOf("FalconEnemyComponent") or {}) do
        pcall(function()
            if not fe:IsValid() then return end
            local cur = fe.CurrentState
            if valid(cur) then states[fe:GetOuter():GetAddress()] = { fe = fe, name = nameOf(cur) } end
        end)
    end
    return states
end

-- Every character but the player: { actor, name, class, placed, dead, x, y, z (level-relative), yaw, vx, vy, vz, mode, state }
local function characters(pawn, origin)
    local skip = pawn:GetAddress()
    local states = enemyStates()
    local list = {}
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        pcall(function()
            if not actor:IsValid() or actor:GetAddress() == skip or levelstate.destroyed(actor) then return end
            local name = nameOf(actor)
            if name:match("^Default__") then return end
            local loc, rot = actor:K2_GetActorLocation(), actor:K2_GetActorRotation()
            local c = { actor = actor, name = name, class = nameOf(actor:GetClass()), placed = actor:HasAnyFlags(WAS_LOADED),
                        sublevel = playerready.sublevelOf(actor),
                        x = loc.X - origin.x, y = loc.Y - origin.y, z = loc.Z - origin.z, yaw = rot.Yaw, vx = 0, vy = 0, vz = 0, mode = 0 }
            local okDead, dead = pcall(function() return actor:IsDead() end)
            c.dead = okDead and dead == true
            local cmc = actor.CharacterMovement
            if valid(cmc) then
                local v = cmc.Velocity
                c.vx, c.vy, c.vz, c.mode, c.cmc = v.X, v.Y, v.Z, cmc.MovementMode, cmc
            end
            local st = states[actor:GetAddress()]
            if st then c.state, c.fe = st.name, st.fe end
            list[#list + 1] = c
        end)
    end
    return list
end

local function chestState(chest)
    local machine = chest.FalconLevelActorStateMachine
    local state = valid(machine) and machine.CurrentState or nil
    local name = valid(state) and nameOf(state) or "" -- a chest without a state yet: asking nothing its name crashes the game
    if name == syncstate.CHEST_DEATH then return name end
    local ok, open = pcall(function() return chest["broken open"] end)
    return ok and open == true and syncstate.CHEST_OPEN or name
end

-- A collected gem is not destroyed: it is parked at the world's origin without collision, also after a reload.
local function uncollected(gem)
    local ok, there = pcall(function()
        return gem.CollectionSequenceState == 0 and gem:GetActorEnableCollision() and not levelstate.destroyed(gem)
    end)
    return ok and there
end

-- The gems lying around that the level did not place (a chest's, an enemy's): fn(actor, name).
local function eachDropped(fn)
    for _, actor in ipairs(FindAllOf(LOOT_CLASS) or {}) do
        pcall(function()
            if not actor:IsValid() or actor:HasAnyFlags(WAS_LOADED) or not uncollected(actor) then return end
            local name = nameOf(actor)
            if not name:match("^Default__") then fn(actor, name) end
        end)
    end
end

-- The actor this one hangs on, and whether that is a dead character.
local function holder(actor)
    local ok, parent = pcall(function() return actor:GetAttachParentActor() end)
    if not ok or not valid(parent) then return nil, false end
    local okDead, dead = pcall(function() return parent:IsDead() end)
    return parent, okDead and dead == true
end

-- The chests spawned in place of broken ones: the level did not place them, so the walk over its actors has none.
local function eachStandin(level, fn)
    for id, chest in pairs(standins) do
        if not valid(chest) or levelstate.destroyed(chest) then standins[id] = nil
        elseif id:match("^LS%d+") == level then fn(id, chest) end
    end
end

-- The state of the level Spyro is in, with the live actors it was read from (st.found, and each of st.chars).
local function snapshot(pawn, pc, cmc)
    local level, origin = levelOrigin(pawn)
    if not (level and origin) then error("the level or its placement is unknown") end
    local st = syncstate.new(level)
    st.clock, st.gameClock = os.time(), utc()

    st.spyro = spyroplace.read(pawn, pc, cmc, origin)

    local gs = gameState(pawn)
    for _, id in ipairs(PARAM_ITEMS) do st.items[id] = itemCount(gs, id) end
    for _, id in ipairs(RECORD_ITEMS) do st.levelItems[id] = itemCount(gs, id, true) end
    st.spirit = replaystate.spirit(pawn)

    local captured = levelstate.capture(level, origin)
    if not captured then error("the level's actors could not be read") end
    syncstate.dropUnseen(captured.found) -- the exported file is written from it too
    st.captured, st.found = captured, captured.found
    for id, e in pairs(captured.found) do
        local held, byDead = nil, false
        if e.keys then held, byDead = holder(e.actor) end
        -- What hangs on another actor (an enemy's shield) is where that one is.
        if held then e.keys["@loc"], e.keys["@rot"] = nil, nil end
        st.sublevels[id:match("^[^/]*")] = true
        if byDead then
            captured.found[id] = nil -- it goes with the body, which one game keeps and the other does not
        else
            st.actors[id] = { class = e.class, keys = e.keys }
            if e.chest then
                st.chests[id] = { class = e.class, state = chestState(e.actor) }
            elseif not e.character and playerready.derives(e.actor, LOOT_CLASS) then
                if uncollected(e.actor) then st.loot[id] = e.class end
            end
        end
    end
    eachStandin(level, function(id, chest)
        if not st.chests[id] then st.chests[id] = { class = nameOf(chest:GetClass()), state = chestState(chest) } end
    end)
    for _, c in ipairs(characters(pawn, origin)) do st.chars[c.name] = c end
    eachDropped(function(actor, name)
        local at = actor:K2_GetActorLocation()
        st.spawned[#st.spawned + 1] = { class = nameOf(actor:GetClass()), name = name, x = at.X - origin.x,
                                        y = at.Y - origin.y, z = at.Z - origin.z }
    end)
    return st
end

local function readFile(path)
    local file = io.open(path, "r")
    if not file then return nil, "cannot read " .. path end
    local take, feed = levelstate.reader()
    local st, why = syncstate.read(file:lines(), feed)
    file:close()
    if not st then return nil, why end
    st.actors, st.sublevels, st.take = take.actors, take.sublevels, take
    return st
end

local function compare(source, target)
    return syncstate.compare(source, target, function(want, now) return levelstate.changed(want, now, source.take) end)
end

-- gems left, chests, broken ones, placed characters, living ones
local function counts(st)
    local loot, chests, broken, chars, alive = 0, 0, 0, 0, 0
    for _ in pairs(st.loot) do loot = loot + 1 end
    for _, c in pairs(st.chests) do chests = chests + 1 if syncstate.chestBroken(c.state) then broken = broken + 1 end end
    for _, c in pairs(st.chars) do if c.placed then chars = chars + 1 if not c.dead then alive = alive + 1 end end end
    return loot, chests, broken, chars, alive
end

-- ---------------------------------------------------------------- export

local function exportTo(pawn, pc, cmc, path)
    local started = os.clock()
    local st = snapshot(pawn, pc, cmc)
    local file = io.open(path, "w")
    if not file then error("cannot write " .. path) end
    syncstate.write(file, st, function(f) levelstate.write(f, st.captured) end)
    file:close()
    local loot, chests, _, chars, alive = counts(st)
    local text = string.format("%s: %d gem(s) left, %d chest(s), %d of %d character(s) alive, treasure %s, %.2f s", st.level, loot,
        chests, alive, chars, tostring(st.levelItems[GEM_ITEM]), os.clock() - started)
    log("sync: exported %s to %s", text, path)
    event(path, "export", st.level, text)
    return st, text
end

local function exportPath(arg)
    exports = exports + 1
    local name = string.format("sync_%s_%s_%d.txt", os.date("%Y%m%d_%H%M%S"), GAME, exports)
    if not arg or arg == "" then return paths.modDir .. "\\" .. name end
    if arg:lower():match("%.txt$") then return arg end
    return arg:gsub("[/\\]+$", "") .. "\\" .. name
end

-- ---------------------------------------------------------------- import

local function setCounters(pawn, source, notes)
    local gs = gameState(pawn)
    local set = 0
    for id, count in pairs(source.items) do
        if itemCount(gs, id) ~= count then
            pcall(function() gs["set player inventory item count"](gs, id, count, false) end)
            set = set + 1
        end
    end
    if source.spirit and replaystate.spirit(pawn) ~= source.spirit then
        pcall(replaystate.setSpirit, pawn, source.spirit)
        set = set + 1
    end
    if set > 0 then notes[#notes + 1] = set .. " counter(s) set" end
end

-- Placed characters, and a challenge's spawned enemies: any other spawned one has another name in each game.
local function setCharacters(pawn, source, origin, notes, pass, dying)
    local removed, placed, states, caught = 0, 0, 0, 0
    for _, c in ipairs(characters(pawn, origin)) do
        local want = source.chars[c.name]
        -- Missing from a file that has nothing of its sublevel: not loaded in the source, not dead there.
        if c.placed and not c.dead and (want and want.dead or not want and source.sublevels[c.sublevel]) then
            -- The game's own death, so that its record and its gem are as in the source; a character without one is removed.
            local killed = pass == 1 and c.fe ~= nil and (dying[c.name] or pcall(function() c.fe:BP_ChangeState(FName("Death")) end))
            if killed or pcall(function() c.actor:K2_DestroyActor() end) then removed = removed + 1 end
            dying[c.name] = true
        elseif want and want.dead and not c.dead and want.class == c.class and syncstate.spawnedEnemy(want) then
            -- Only by the game's own death, which the challenge counts.
            if pass == 1 and c.fe and not dying[c.name] and pcall(function() c.fe:BP_ChangeState(FName("Death")) end) then
                caught, dying[c.name] = caught + 1, true
            end
        elseif want and not want.dead and not c.dead and (c.placed or want.class == c.class) then
            pcall(function()
                local rot = c.actor:K2_GetActorRotation()
                c.actor:K2_SetActorLocationAndRotation({ X = want.x + origin.x, Y = want.y + origin.y, Z = want.z + origin.z },
                    { Pitch = rot.Pitch, Yaw = want.yaw, Roll = rot.Roll }, false, {}, true)
                if c.cmc then c.cmc.Velocity = { X = want.vx, Y = want.vy, Z = want.vz } end
                placed = placed + 1
            end)
            if c.fe and want.state ~= "" and want.state ~= c.state then
                local ok = pcall(function()
                    local comp = c.actor[want.state]
                    if not valid(comp) then error("no state") end
                    c.fe:BP_ChangeState_StateComponent(comp, true)
                end)
                if ok then states = states + 1 end
            end
        end
    end
    notes[#notes + 1] = string.format("%d character(s) killed, %d placed, %d state(s) set%s", removed, placed, states,
        caught > 0 and ", " .. caught .. " of the challenge's enemies caught" or "")
    return removed
end

-- Gems the source no longer has are collected the game's way: its counters are counted from the gems' save records.
local function collect(gem) gem["Loot - Force Loot Collect"](gem, true, 0) end
local taken = {} -- names of the dropped gems this import has collected

local function setLoot(source, live, notes)
    local placed, spawned, left = 0, 0, 0
    for id, e in pairs(live) do
        if not e.character and not e.chest and not source.loot[id] and source.sublevels[id:match("^[^/]*")]
            and valid(e.actor) and playerready.derives(e.actor, LOOT_CLASS) then
            if uncollected(e.actor) and pcall(collect, e.actor) then placed = placed + 1 end
            -- levelstate.restore removes what the file does not have: this one goes by itself, as a collected gem does.
            source.take.actors[id] = source.take.actors[id] or { class = e.class, keys = {} }
        end
    end
    local lying = {}
    for _, sp in ipairs(source.spawned) do lying[sp.name] = true end
    eachDropped(function(actor, name)
        if lying[name] then left = left + 1 return end
        if taken[name] then return end -- it stays for a second after it is collected
        taken[name] = true
        collect(actor)
        spawned = spawned + 1
    end)
    if notes then notes[#notes + 1] = string.format("%d placed and %d dropped gem(s) collected, %d left lying", placed, spawned, left) end
    return placed + spawned
end

local function setChests(pawn, source, level, live, notes)
    local brokenInSource, broken, places = {}, 0, {}
    eachStandin(level, function() end) -- forgets the ones that are gone
    for id, chest in pairs(source.chests) do
        local actor = live[id] and live[id].actor or standins[id]
        if syncstate.chestBroken(chest.state) then
            brokenInSource[id:match("([^/]*)$")] = true
            if valid(actor) and not syncstate.chestBroken(chestState(actor)) then
                if pcall(function() actor["Treasure Chest - Force Break Now"](actor, false) end) then broken = broken + 1 end
            end
        elseif live[id] and valid(actor) and chestState(actor) == syncstate.CHEST_DEATH then
            places[id] = actor:K2_GetActorLocation()
        end
    end
    -- The ones broken here and whole there come back as fresh chests.
    chestreset.respawnAndLog(level, brokenInSource, true, pawn)
    if next(places) then
        for _, chest in ipairs(FindAllOf(CHEST_CLASS) or {}) do
            pcall(function()
                if not chest:IsValid() or chest:HasAnyFlags(WAS_LOADED) or levelstate.destroyed(chest) then return end
                local at = chest:K2_GetActorLocation()
                for id, was in pairs(places) do
                    if math.abs(at.X - was.X) + math.abs(at.Y - was.Y) + math.abs(at.Z - was.Z) < 3 then standins[id] = chest end
                end
            end)
        end
    end
    if broken > 0 then notes[#notes + 1] = broken .. " chest(s) broken" end
    return broken
end

-- What the source last noted of its Spyro, if that was in this level; nil also while it is being written.
local function readNote(dir, level)
    local file = io.open(spyroPath(dir), "r")
    if not file then return end
    local st = syncstate.read(file:lines())
    file:close()
    return st and st.level == level and st.spyro.x and st or nil
end

-- In mirror play: where the source's Spyro is now, if it said so within the last half second. now: read it at once.
local function followSource(j, now)
    if not j.dir or not now and os.clock() - lastFollowed < POLL_EVERY then return end
    lastFollowed = os.clock()
    local st = readNote(j.dir, j.source.level) -- without one, the last one read stands
    if st and math.abs(utc() - (st.gameClock or 0)) < SPYRO_FRESH then
        j.source.spyro, j.noted = st.spyro, st.gameClock
        return true
    end
end

local function sourceSpyro(j) return j.noted and syncstate.ahead(j.source.spyro, utc() - j.noted) or j.source.spyro end
local function setSpyro(j, pawn, pc, cmc, dt) spyroplace.place(pawn, pc, cmc, sourceSpyro(j), j.origin, dt) end

local function apply(j, pawn, pc, cmc, pass, dt)
    local level, origin = levelOrigin(pawn)
    if level ~= j.source.level or not origin then error("Spyro is in " .. tostring(level) .. ", not " .. j.source.level) end
    j.origin = origin
    local notes = {}
    setCounters(pawn, j.source, notes)
    local opened = setCharacters(pawn, j.source, origin, notes, pass, j.dying)
    local live = levelstate.read(level, origin)
    if pass == 1 then opened = opened + setChests(pawn, j.source, level, live, notes) end
    setLoot(j.source, live, notes)
    local set, removed, failed = levelstate.restore(j.source.take, level, origin)
    notes[#notes + 1] = string.format("%d level actor(s) set, %d removed, %d value(s) not set", #set, #removed, #failed)
    j.opened = (j.opened or 0) + opened -- killed enemies and broken chests drop their gems over the next seconds
    setSpyro(j, pawn, pc, cmc, dt)
    log("sync: pass %d: %s", pass, table.concat(notes, "; "))
end

-- Signs and enemies a sync breaks, or a reload takes away, count as the player's for the level's skill point.
local function restorePoints(j)
    local ok, ids = pcall(function() return skillpoints.restore(controller.get(), j.points) end)
    if not ok then log("sync: skill points not checked: %s", tostring(ids))
    elseif ids then log("sync: skill point(s) %s earned by the sync taken back", ids) end
end

local function finish(j, status, text)
    job = nil
    j.status, j.text = status, text
    if status ~= "replaced" then restorePoints(j) end
    log("sync: import %s: %s", status, text)
    event(j.path, status == "done" and "import-done" or status == "replaced" and "import-replaced" or "import-failed",
        j.source and j.source.level, text)
end

-- Spyro 3: a reload destroys the level's quest script, and with it every NPC's talk and walk. The quest manager
-- starts one for the new quest actor when the game state goes from loading to playing, as on a level entry.
local function restartQuests()
    local manager = FindFirstOf("QuestLevelManager")
    if not valid(manager) then return end
    local ok, err = pcall(function()
        manager:OnGameStateChanged(7, 3)
        manager:OnPlayerReady()
    end)
    log("sync: quest script %s", ok and "asked to start again" or ("NOT restarted: " .. tostring(err)))
end

-- The level's quest actors with a running script, and all of them.
local function quests()
    local active, all = 0, 0
    for _, actor in ipairs(FindAllOf("QuestLevelActor") or {}) do
        pcall(function()
            if not actor:IsValid() or nameOf(actor):match("^Default__") then return end
            all = all + 1
            if actor:IsActive() then active = active + 1 end
        end)
    end
    return active, all
end

-- Only a quest's start comes back after a reload, not how far the player got in it.
local function questsRun() return quests() > 0 end
local function questText() return string.format("%d/%d", quests()) end

-- A press while an import runs: the newest file takes its place, also under a reload that is under way.
local function startImport(pawn, pc, cmc, path, reload)
    local old = job
    if old and not old.dir then return nil, "an import is running" end
    local source, why = readFile(path)
    if not source then return nil, why end
    local level = levels.current(pawn)
    if level ~= source.level then
        return nil, string.format("the file is of %s and Spyro is in %s: travel there first", source.level, tostring(level))
    end
    local here = snapshot(pawn, pc, cmc)
    local over = syncstate.raceOver(source, here)
    if over then return nil, over end
    if old then
        finish(old, "replaced", "by " .. fileOf(path))
        if old.phase == "reload" then
            -- Its callback moves `old` on: that table carries the new import from here.
            old.path, old.source, old.status, old.text, old.noted = path, source, nil, nil, nil
            event(path, "import-start", level, "reload=true, already under way")
            job = old
            return old
        end
    end
    local j = { path = path, source = source, started = os.clock(), phase = "apply", pass = 1, wait = 0, dying = old and old.dying or {} }
    if old then
        j.points = old.points
    else
        taken = {}
        pcall(function() j.points = skillpoints.note(pawn, level) end)
    end
    if triedLevel ~= level then tried, triedLevel = {}, level end
    local gone = syncstate.missing(source, here)
    local fresh = syncstate.worthReload(gone, tried)
    local keep = #fresh > 0 and (levelreset.byTravel(level) and "a boss arena" or syncstate.challenge(source, here)
        or questsRun() and "its quests would start over") or nil
    j.reloaded = reload == "always" or (reload ~= "never" and #fresh > 0 and not keep)
    local what = string.format("reload=%s gone=%d", tostring(j.reloaded), #gone)
    if #gone > #fresh then what = what .. string.format(" (%d not brought back by the last reload)", #gone - #fresh) end
    if keep and not j.reloaded then what = what .. ", not reloading: " .. keep end
    event(path, "import-start", level, what)
    log("sync: importing %s: %s%s", path, what, #gone > 0 and ": " .. table.concat(gone, ", ", 1, math.min(#gone, 8)) or "")
    if j.reloaded then
        for _, name in ipairs(gone) do tried[name] = true end
        j.phase = "reload"
        chestreset.clearSpawned()
        local ok = levelreset.reload(pawn, level, function(_, failed)
            if failed then j.failed = failed return end
            playerready.notifyAndLog(level)
            restartQuests()
            j.phase = "apply"
        end)
        if not ok then j.phase, j.reloaded = "apply", false end
    end
    job = j
    return j
end

local function toCheck(j) j.phase, j.wait = "check", j.reloaded and CHECK_AFTER_RELOAD or CHECK_AFTER end

-- A death takes its animation's time: the characters the import told to die that still stand.
local function stillDying(j, pawn)
    if not next(j.dying) then return 0 end
    local left = 0
    for _, c in ipairs(characters(pawn, j.origin)) do if j.dying[c.name] and not c.dead then left = left + 1 end end
    return left
end

local function conclude(j, pawn, pc, cmc)
    local here = snapshot(pawn, pc, cmc)
    j.source.spyro, j.noted = sourceSpyro(j), nil
    syncstate.worthReload(syncstate.missing(j.source, here), tried) -- takes off what came back
    local categories = compare(j.source, here)
    for i, c in ipairs(categories) do if c.name == "characters" then categories[i] = j.characters end end
    local text, bad = syncstate.summary(categories)
    finish(j, "done", string.format("%.1f s%s, %d categor%s differ: %s; quests %s", os.clock() - j.started,
        j.reloaded and " with a reload" or "", bad, bad == 1 and "y" or "ies", text, questText()))
end

local function updateImport(pawn, pc, cmc, r)
    local j, dt = job, r.dt or 0
    if j.failed then finish(j, "error", j.failed) return end
    if j.phase == "reload" then levelreset.update(pawn, r) return end
    if j.phase == "apply" then
        j.wait = j.wait - dt
        followSource(j)
        if j.wait > 0 then
            -- Held where the source has him while the level settles.
            pcall(setSpyro, j, pawn, pc, cmc, dt)
            return
        end
        local ok, err = pcall(apply, j, pawn, pc, cmc, j.pass, dt)
        if not ok then finish(j, "error", tostring(err)) return end
        if j.pass == 1 then j.pass, j.wait = 2, AGAIN_AFTER return end
        -- Now, not after the wait for dropped gems: the characters walk on in both games.
        local here = {}
        for _, c in ipairs(characters(pawn, j.origin)) do here[c.name] = c end
        j.characters, j.applied = syncstate.compareCharacters(j.source.chars, here), os.clock()
        if j.opened > 0 then j.phase, j.wait, j.left = "follow", FOLLOW_EVERY, FOLLOW_FOR else toCheck(j) end
        return
    end
    if j.phase == "follow" then
        -- Spyro is the player's again; only the gems that drop late are still collected.
        j.wait, j.left = j.wait - dt, j.left - dt
        if j.wait > 0 then return end
        j.wait = FOLLOW_EVERY
        j.late = (j.late or 0) + setLoot(j.source, {}, nil)
        local gs = gameState(pawn)
        -- More than the source: this game collected some that no sync takes back, and waiting changes nothing.
        if j.left <= 0 or (itemCount(gs, GEM_ITEM, true) or 0) >= (j.source.levelItems[GEM_ITEM] or 0) then
            log("sync: %d gem(s) dropped after the import collected", j.late)
            toCheck(j)
            j.free = true
        end
        return
    end
    if j.phase == "catch up" then
        j.wait = j.wait - dt
        followSource(j, true)
        setSpyro(j, pawn, pc, cmc, dt)
        if j.wait <= 0 then conclude(j, pawn, pc, cmc) end
        return
    end
    j.wait = j.wait - dt
    followSource(j)
    -- With a source that says where it is, Spyro was let go after the second pass: holding him would leave him behind.
    if not j.free and not j.noted then pcall(setSpyro, j, pawn, pc, cmc, dt) end
    if j.wait > 0 then return end
    if os.clock() - j.applied < DEATH_WAIT and stillDying(j, pawn) > 0 then
        j.free, j.wait = true, DEATH_POLL
        return
    end
    -- Both have moved on since he was let go, a skater by hundreds of units.
    if followSource(j, true) then j.phase, j.wait = "catch up", CATCH_UP return end
    conclude(j, pawn, pc, cmc)
end

-- ---------------------------------------------------------------- mirror play

-- The source goes on while the target imports and drifts from it between syncs, so it notes where Spyro is.
local function tellSpyro(pawn, pc, cmc)
    local now = os.clock()
    if now - lastTold < POLL_EVERY then return end
    lastTold = now
    local level, origin = levelOriginSoon(pawn)
    if not (level and origin) then return end
    local st = syncstate.new(level)
    st.spyro, st.gameClock = spyroplace.read(pawn, pc, cmc, origin), utc()
    writeAtomic(spyroPath(mirror.dir), function(file) syncstate.write(file, st) end)
end

local function sourcePressed(pawn, pc, cmc)
    local ok, err = pcall(function()
        local path = exportPath(mirror.dir)
        exportTo(pawn, pc, cmc, path)
        if not writeAtomic(requestPath(mirror.dir), function(file) file:write(path, "\n") end) then
            error("cannot write " .. requestPath(mirror.dir))
        end
    end)
    if not ok then log("sync: mirror export failed: %s", tostring(err)) end
end

local function targetPoll(pawn, pc, cmc)
    if job and not job.dir then return end
    local file = io.open(requestPath(mirror.dir), "r")
    if not file then return end
    local path = (file:read("l") or ""):gsub("%s+$", "") -- the newest press's: each writes over the one before
    file:close()
    os.remove(requestPath(mirror.dir))
    local j, why = startImport(pawn, pc, cmc, path, "auto")
    if j then
        j.dir = mirror.dir
    else
        log("sync: mirror import of %s not started: %s", path, tostring(why))
        event(path, "import-failed", levels.current(pawn), why)
    end
end

-- Between syncs: this Spyro stands where the source's does, once both stand.
local function settleDrift(pawn, pc, cmc, dt)
    local level, origin = levelOriginSoon(pawn)
    local st = origin and readNote(mirror.dir, level)
    if not st then return end
    local here = spyroplace.read(pawn, pc, cmc, origin)
    local what, gap, facing, camera = nudge.step(mirror.drift, st.spyro, st.gameClock, here, utc())
    if not what then return end
    event(spyroPath(mirror.dir), what, level, string.format("%.1f units, facing %.1f, camera %.1f", gap, facing, camera))
    if what ~= "nudge" then return end
    level, origin = levelOrigin(pawn)
    if origin and level == st.level then spyroplace.place(pawn, pc, cmc, st.spyro, origin, dt) end
end

local function padPressed(pc)
    padKey = padKey or { KeyName = FName(PAD_BUTTON) }
    local ok, held = pcall(pc.IsInputKeyDown, pc, padKey)
    held = ok and held == true
    local pressed = held and not padDown
    padDown = held
    return pressed
end

-- ---------------------------------------------------------------- the game test's setup (tools/tests/game/mirror_sync.ps1)

-- The level in a line.
function sync.describe(pawn, pc, cmc)
    local st = snapshot(pawn, pc, cmc)
    local loot, chests, broken, chars, alive = counts(st)
    local items = {}
    for _, id in ipairs(RECORD_ITEMS) do if (st.levelItems[id] or 0) ~= 0 then items[#items + 1] = id .. ":" .. st.levelItems[id] end end
    for _, id in ipairs(PARAM_ITEMS) do items[#items + 1] = id .. "=" .. tostring(st.items[id]) end
    return string.format("%s gems=%d chests=%d/%d broken alive=%d/%d lying=%d spirit=%s health=%s quests=%s items=%s at=%.0f,%.0f,%.0f",
        st.level, loot, broken, chests, alive, chars, #st.spawned, tostring(st.spirit), tostring(st.spyro.health), questText(),
        table.concat(items, ","), st.spyro.x, st.spyro.y, st.spyro.z)
end

-- The test's stand-in for a player: Spyro is put on gems (a real pickup), then a chest is broken and an enemy killed with
-- the calls an import uses, since no flame can be aimed from here.
local function updateTest(pawn, pc, cmc, r)
    local t = testJob
    t.wait = t.wait - (r.dt or 0)
    if t.target and valid(t.target) and uncollected(t.target) and t.wait > 0 then
        local at = t.target:K2_GetActorLocation()
        pawn:K2_SetActorLocation({ X = at.X, Y = at.Y, Z = at.Z + 20 }, false, {}, true)
        cmc.Velocity = { X = 0, Y = 0, Z = 0 }
        return
    end
    if t.wait > 0 then return end
    if t.target then
        t.done[#t.done + 1] = (valid(t.target) and uncollected(t.target) and "NOT " or "") .. "collected " .. t.targetName
        t.target, t.wait = nil, 0.5 -- its count is in by then
        return
    end
    local st = snapshot(pawn, pc, cmc)
    if t.gems > 0 then
        local names = {}
        for _, id in ipairs(syncstate.sortedKeys(st.loot)) do
            if st.found[id].actor.bHidden ~= true then names[#names + 1] = id end
        end
        local id = names[math.min(t.from, #names)]
        t.gems = t.gems - 1
        if id then t.target, t.targetName, t.wait = st.found[id].actor, id, 2.5 end
        return
    end
    if t.chest > 0 then
        local nth = t.chest
        t.chest = 0
        for _, id in ipairs(syncstate.sortedKeys(st.chests)) do
            if not syncstate.chestBroken(st.chests[id].state) then
                nth = nth - 1
                if nth <= 0 then
                    local chest = st.found[id].actor
                    local ok, err = pcall(function() chest["Treasure Chest - Force Break Now"](chest, false) end)
                    t.done[#t.done + 1] = (ok and "broke " or ("could NOT break (" .. tostring(err) .. ") ")) .. id
                    t.wait = 1.5
                    return
                end
            end
        end
        t.done[#t.done + 1] = "no whole chest"
    end
    if t.enemy > 0 then
        local nth = t.enemy
        t.enemy, t.nth = 0, nth
        for _, name in ipairs(syncstate.sortedKeys(st.chars)) do
            local c = st.chars[name]
            if c.placed and not c.dead and c.fe then
                nth = nth - 1
                if nth <= 0 then
                    local ok, err = pcall(function() c.fe:BP_ChangeState(FName("Death")) end)
                    t.done[#t.done + 1] = (ok and "killed " or ("could NOT kill (" .. tostring(err) .. ") ")) .. name
                    t.wait, t.killed, t.since = DEATH_POLL, name, os.clock()
                    return
                end
            end
        end
        t.done[#t.done + 1] = "no living enemy"
    end
    local still = t.killed and st.chars[t.killed]
    if still and not still.dead and os.clock() - t.since < DEATH_WAIT then t.wait = DEATH_POLL return end
    if t.killed and not (still and not still.dead) then
        t.done[#t.done + 1] = string.format("gone after %.1f s", os.clock() - t.since)
    end
    if still and not still.dead and not t.removing then
        -- Its class has no Death state: gone is what an import can copy.
        pcall(function() still.actor:K2_DestroyActor() end)
        t.done[#t.done + 1] = "removed it instead"
        t.removing, t.wait, t.since = true, DEATH_POLL, os.clock()
        return
    end
    t.killed, t.removing = nil, nil
    if still and not still.dead and t.nth < 3 then
        t.done[#t.done + 1] = "it is still there: the next one"
        t.enemy = t.nth + 1
        return
    end
    testJob = nil
    t.status = "done"
end

-- ---------------------------------------------------------------- every frame

function sync.request() wanted = true end

-- Every frame with Spyro in a level.
function sync.update(pawn, pc, cmc, r)
    if mirror and mirror.role == "source" then
        if padPressed(pc) then wanted = true end
        if wanted then sourcePressed(pawn, pc, cmc) end
        pcall(tellSpyro, pawn, pc, cmc)
    elseif mirror and mirror.role == "target" and os.clock() - lastPoll >= POLL_EVERY then
        lastPoll = os.clock()
        local ok, err = pcall(targetPoll, pawn, pc, cmc)
        if not ok then log("sync: mirror import not started: %s", tostring(err)) end
        if not job and mirror.drift then
            ok, err = pcall(settleDrift, pawn, pc, cmc, r.dt or 0)
            if not ok then mirror.drift = nil log("sync: nudging stopped, error: %s", tostring(err)) end
        end
    end
    wanted = false
    if job then
        local ok, err = pcall(updateImport, pawn, pc, cmc, r)
        if not ok and job then finish(job, "error", tostring(err)) end
    end
    if testJob then
        local ok, err = pcall(updateTest, pawn, pc, cmc, r)
        if not ok and testJob then testJob.status, testJob.done[#testJob.done + 1], testJob = "error", tostring(err), nil end
    end
end


-- ---------------------------------------------------------------- commands

local function trim(text) return ((text or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
-- "reload=never C:\some folder\file.txt" -> "C:\some folder\file.txt": the options are in the command's args already.
local function afterOptions(rest)
    rest = rest or ""
    while rest:match("^%s*[%a_]+=%S*") do rest = rest:gsub("^%s*[%a_]+=%S*", "", 1) end
    return trim(rest)
end


cmd.register("sync-export", function(ctx, _, c)
    if not ctx.cmc then return "error", "no Spyro" end
    local path = exportPath(trim(c.rest))
    local _, text = exportTo(ctx.pawn, ctx.pc, ctx.cmc, path)
    return "ok", "file=" .. path .. " " .. text
end, { pawn = true, help = "sync-export [<file or folder>] - write this level's state for another game (tools/sync.lua)" })

cmd.register("sync-diff", function(ctx, _, c)
    if not ctx.cmc then return "error", "no Spyro" end
    local source, why = readFile(trim(c.rest))
    if not source then return "error", why end
    local text, bad = syncstate.summary(compare(source, snapshot(ctx.pawn, ctx.pc, ctx.cmc)))
    return "ok", string.format("%d categor%s differ: %s", bad, bad == 1 and "y" or "ies", text)
end, { pawn = true, help = "sync-diff <file> - what this game's level has otherwise than a state file, per category" })

cmd.register("sync-import", function(ctx, args, c)
    if not ctx.cmc then return "error", "no Spyro" end
    local path = afterOptions(c.rest)
    local j, why = startImport(ctx.pawn, ctx.pc, ctx.cmc, path, args.reload or "auto")
    if not j then return "error", why end
    return "started", "importing " .. path, function()
        if j.status then return j.status, j.text end
    end, 120
end, { pawn = true, help = "sync-import [reload=auto|always|never] <file> - make this game's level match a state file" })

cmd.register("sync-test", function(_, args)
    local t = { gems = tonumber(args.gems) or 0, from = tonumber(args.from) or 1, chest = tonumber(args.chest) or 0,
                enemy = tonumber(args.enemy) or 0, wait = 0, done = {} }
    testJob = t
    return "started", "changing the level", function()
        if t.status then return t.status, table.concat(t.done, "; ") end
    end, 110
end, { pawn = true, help = "sync-test [gems=<n> from=<index>] [chest=<nth>] [enemy=<nth>] - collect gems, break the nth whole chest, kill the nth living enemy (the sync test's setup)" })

cmd.register("mirror", function(_, args, c)
    local role = args.role or args[1]
    local dir = (c.rest or ""):match("dir=(.-)%s*$") -- last, since a folder's name may hold spaces
    if role == "off" then
        mirror = nil
        return "ok", "mirror off"
    end
    if not role then
        return "ok", mirror and string.format("mirror role=%s dir=%s", mirror.role, mirror.dir) or "mirror off"
    end
    if role ~= "source" and role ~= "target" then return "error", "mirror role=source|target|off [dir=<folder>]" end
    dir = dir and dir ~= "" and dir:gsub("[/\\]+$", "") or paths.modDir
    local probe = io.open(dir .. "\\sync_events.txt", "a")
    if not probe then return "error", "cannot write in " .. dir end
    probe:close()
    utc() -- its one wait happens here, not at the first press
    mirror = { role = role, dir = dir, drift = role == "target" and args.nudge ~= "off" and nudge.new() or nil }
    return "ok", string.format("mirror role=%s dir=%s", role, dir)
end, { help = "mirror role=source|target|off [nudge=off] [dir=<folder>] - source: L2 or Insert syncs the target to this game; between syncs the target stands where the source stands" })

return sync
