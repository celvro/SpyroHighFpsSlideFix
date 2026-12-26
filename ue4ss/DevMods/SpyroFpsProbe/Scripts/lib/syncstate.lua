-- A level's state as one file, and what differs between two of them: docs/findings/mirror-sync.md.
-- No engine calls here: tools/sync.lua reads the game into this shape and applies it.

-- Columns of each line, tab-separated (the "O", "A" and "K" lines are lib/levelstate.lua's):
--   sync     <version>
--   level    <LS###>
--   clock    <seconds since 1970> <the same with a fraction, syncstate.utc>
--   spyro    <key> <number>                    x y z relative to the level's origin
--   item     <EInventoryType> <count>          a number the game state holds
--   levelitem <EInventoryType> <count>         collected in this level, counted from its save records
--   spirit   <count>                           Spyro 2's spirit particles
--   char     <name> <class> <placed> <dead> <x> <y> <z> <yaw> <vx> <vy> <vz> <mode> <state>
--   chest    <sublevel/name> <class> <state>
--   loot     <sublevel/name> <class>           a placed gem that is still there
--   spawned  <class> <name> <x> <y> <z>        loot lying around that the level did not place
local syncstate = {}

syncstate.VERSION = 1

-- How far two games may be apart and still count as the same.
syncstate.TOLERANCE = { position = 5, yaw = 2, velocity = 30, character = 60, camera = 5 }

local SPYRO_KEYS = { "x", "y", "z", "pitch", "yaw", "roll", "vx", "vy", "vz", "mode", "custom", "ctrlPitch", "ctrlYaw",
                     "camYaw", "health", "healthMax", "jumping", "swimming", "skating" }
local CHAR_NUMBERS = { "x", "y", "z", "yaw", "vx", "vy", "vz", "mode" }
local LISTED = 6 -- names given per category

-- A sublevel's settings object: nobody sees it, and its place depends on where the level was loaded.
function syncstate.dropUnseen(found)
    for id, e in pairs(found) do
        if e.class == "FalconWorldSettings" then found[id] = nil end
    end
end

function syncstate.new(level)
    return { level = level, spyro = {}, items = {}, levelItems = {}, chars = {}, chests = {}, loot = {}, spawned = {},
             actors = {}, sublevels = {} }
end

-- Seconds since 1970 with a fraction, the same in every game: os.clock() plus its offset from os.time().
-- The first call waits for os.time() to tick, under a second (tools/padtake.lua's trace column utc does the same).
local utcOffset
function syncstate.utc()
    if not utcOffset then
        local was = os.time()
        for _ = 1, 1e8 do
            local now = os.time()
            if now ~= was then utcOffset = now - os.clock() break end
        end
        utcOffset = utcOffset or os.time() - os.clock()
    end
    return utcOffset + os.clock()
end

local function text(v) return (tostring(v):gsub("[\t\r\n]", " ")) end
local function number(v)
    if math.type(v) == "integer" then return tostring(v) end
    return string.format("%.3f", v)
end
local function sortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return tostring(a) < tostring(b)
    end)
    return keys
end
syncstate.sortedKeys = sortedKeys

-- writeLevel(file) adds the level file's lines (levelstate.write); nil for a state without them.
function syncstate.write(file, st, writeLevel)
    file:write("sync\t", syncstate.VERSION, "\n")
    file:write("level\t", text(st.level), "\n")
    file:write(string.format("clock\t%d\t%.3f\n", st.clock or 0, st.gameClock or 0))
    for _, key in ipairs(SPYRO_KEYS) do
        if st.spyro[key] ~= nil then file:write("spyro\t", key, "\t", number(st.spyro[key]), "\n") end
    end
    for _, id in ipairs(sortedKeys(st.items)) do file:write(string.format("item\t%d\t%d\n", id, st.items[id])) end
    for _, id in ipairs(sortedKeys(st.levelItems)) do file:write(string.format("levelitem\t%d\t%d\n", id, st.levelItems[id])) end
    if st.spirit then file:write(string.format("spirit\t%d\n", st.spirit)) end
    for _, name in ipairs(sortedKeys(st.chars)) do
        local c = st.chars[name]
        local fields = { "char", text(name), text(c.class), c.placed and "1" or "0", c.dead and "1" or "0" }
        for _, key in ipairs(CHAR_NUMBERS) do fields[#fields + 1] = number(c[key] or 0) end
        fields[#fields + 1] = text(c.state or "")
        file:write(table.concat(fields, "\t"), "\n")
    end
    for _, id in ipairs(sortedKeys(st.chests)) do
        file:write("chest\t", text(id), "\t", text(st.chests[id].class), "\t", text(st.chests[id].state or ""), "\n")
    end
    for _, id in ipairs(sortedKeys(st.loot)) do file:write("loot\t", text(id), "\t", text(st.loot[id]), "\n") end
    for _, s in ipairs(st.spawned) do
        file:write(string.format("spawned\t%s\t%s\t%.3f\t%.3f\t%.3f\n", text(s.class), text(s.name), s.x, s.y, s.z))
    end
    if writeLevel then writeLevel(file) end
end

local function split(line)
    local fields = {}
    for field in (line .. "\t"):gmatch("([^\t]*)\t") do fields[#fields + 1] = field end
    return fields
end

-- levelLine(line) takes the lines that are not this module's (levelstate.reader's feed). Returns the state, or nil and why.
function syncstate.read(lines, levelLine)
    local st = syncstate.new(nil)
    local version = nil
    for line in lines do
        line = line:gsub("\r$", "")
        local f = split(line)
        local kind = f[1]
        if kind == "sync" then version = tonumber(f[2])
        elseif kind == "level" then st.level = f[2]
        elseif kind == "clock" then st.clock, st.gameClock = tonumber(f[2]), tonumber(f[3])
        elseif kind == "spyro" then st.spyro[f[2]] = tonumber(f[3])
        elseif kind == "item" then st.items[tonumber(f[2])] = tonumber(f[3])
        elseif kind == "levelitem" then st.levelItems[tonumber(f[2])] = tonumber(f[3])
        elseif kind == "spirit" then st.spirit = tonumber(f[2])
        elseif kind == "char" then
            local c = { class = f[3], placed = f[4] == "1", dead = f[5] == "1", state = f[14] or "" }
            for i, key in ipairs(CHAR_NUMBERS) do c[key] = tonumber(f[5 + i]) or 0 end
            st.chars[f[2]] = c
        elseif kind == "chest" then st.chests[f[2]] = { class = f[3], state = f[4] or "" }
        elseif kind == "loot" then st.loot[f[2]] = f[3]
        elseif kind == "spawned" then
            st.spawned[#st.spawned + 1] = { class = f[2], name = f[3], x = tonumber(f[4]), y = tonumber(f[5]), z = tonumber(f[6]) }
        elseif levelLine then levelLine(line) end
    end
    if version ~= syncstate.VERSION then return nil, "not a sync state file of version " .. syncstate.VERSION end
    if not st.level then return nil, "the file names no level" end
    return st
end

-- Where the Spyro of a note `age` seconds old is by now: the source moves on between its notes.
function syncstate.ahead(spyro, age)
    if not spyro.x or age <= 0 then return spyro end
    local out = {}
    for key, value in pairs(spyro) do out[key] = value end
    age = math.min(age, syncstate.AHEAD)
    for axis, speed in pairs({ x = "vx", y = "vy", z = "vz" }) do out[axis] = spyro[axis] + (spyro[speed] or 0) * age end
    return out
end
syncstate.AHEAD = 0.2 -- seconds; further on he has turned

-- ---------------------------------------------------------------- comparing

local function angle(a, b) return math.abs((a - b + 180) % 360 - 180) end
local function dist(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end

-- A chest is broken or whole: the name of a whole one's state differs by class, and a fresh one has none yet.
syncstate.CHEST_DEATH = "State_Death"
syncstate.CHEST_OPEN = "open" -- broken, with gems of it still lying there: not a state of the game's
function syncstate.chestBroken(state) return state == syncstate.CHEST_DEATH or state == syncstate.CHEST_OPEN end
-- Not the level's state: a Blueprint's copy of the frame time, and the billboards that turn to the camera.
local NOT_STATE = { ["v:DeltaTime"] = true, ["v:DeltaSeconds"] = true, ["v:Delta Seconds"] = true,
                    ["cr:Prompt"] = true, ["cr:Icon"] = true }

-- A timeline that plays in both games the same way moves on while an import runs, and what it moves with it.
local function movesOn(want, now)
    local running, any = {}, false
    for key, text in pairs(want) do
        local how = key:sub(1, 2) == "t:" and text:match("^%S+ (1 .*)$")
        if how and now[key] and now[key]:match("^%S+ (.*)$") == how then running[key:sub(3)], any = true, true end
    end
    return function(key)
        local kind = key:sub(1, 3)
        if kind == "cl:" or kind == "cr:" then return any end
        if kind:sub(1, 2) == "t:" then return running[key:sub(3)] == true end
        for name in pairs(running) do if key:sub(1, #name + 3) == "v:" .. name .. "_" then return true end end
        return false
    end
end

local function category(name)
    return { name = name, total = 0, differing = 0, notes = {} }
end
local function note(c, fmt, ...)
    c.differing = c.differing + 1
    if #c.notes < LISTED then c.notes[#c.notes + 1] = string.format(fmt, ...) end
end

-- Names only one side has: fn(name, "source"|"target").
local function onlyOne(a, b, fn)
    for _, name in ipairs(sortedKeys(a)) do if b[name] == nil then fn(name, "source") end end
    for _, name in ipairs(sortedKeys(b)) do if a[name] == nil then fn(name, "target") end end
end

-- The living characters the level placed: a spawned one has another name in each game.
local function alive(chars)
    local out = {}
    for name, c in pairs(chars) do if c.placed and not c.dead then out[name] = c end end
    return out
end

-- A challenge's own enemy (Sunny Villa's lizards): spawned, but in both games in the same order and so under the same name.
local function spawnedEnemy(c) return not c.placed and (c.state or ""):find("^FalconEnemyState") ~= nil end
syncstate.spawnedEnemy = spawnedEnemy

-- What the source has and only a reload of the sublevels could bring back here. A collected gem stays collected, a dead
-- enemy's body is nobody's loss, and a broken chest is replaced without a reload once its gems are gone.
function syncstate.missing(source, target)
    local gone = {}
    for name, c in pairs(source.chars) do
        local here = target.chars[name]
        if c.placed and not c.dead and (not here or here.dead) then gone[#gone + 1] = name end
    end
    for name, e in pairs(source.actors) do
        -- Without values: a character, a chest or a gem.
        if e.keys and next(e.keys) and not target.actors[name] then gone[#gone + 1] = name end
    end
    for id, chest in pairs(target.chests) do
        local there = source.chests[id]
        if there and chest.state == syncstate.CHEST_OPEN and not syncstate.chestBroken(there.state) then gone[#gone + 1] = id end
    end
    table.sort(gone)
    return gone
end

-- What a reload would end for good here, or nil: a challenge's enemies and quest are not started again by one.
function syncstate.challenge(source, target)
    if source.spyro.skating == 1 or target.spyro.skating == 1 then return "skateboarding" end
    local shared = 0
    for name, c in pairs(source.chars) do
        local here = target.chars[name]
        if here and here.class == c.class and spawnedEnemy(c) then shared = shared + 1 end
    end
    return shared > 0 and shared .. " spawned enemies" or nil
end

-- The flight levels and speedways, all flown (as in tools/Get-Coverage.ps1).
local RACES = {}
for id in ("LS105 LS111 LS117 LS123 LS129 LS209 LS220 LS221 LS228 LS307 LS316 LS325 LS334"):gmatch("%S+") do RACES[id] = true end
local FLYING = 5

-- Why a race can't be synced, or nil. One that ended has taken the controls: put back in the air, Spyro would hang there.
function syncstate.raceOver(source, target)
    if not RACES[source.level] or (source.spyro.mode == FLYING) == (target.spyro.mode == FLYING) then return nil end
    return "only one of the games is still in the race: start it again in both"
end

-- Which of `gone` is worth a reload. tried: the names a reload was already run for; one that came back is taken off.
function syncstate.worthReload(gone, tried)
    local still, fresh = {}, {}
    for _, name in ipairs(gone) do
        still[name] = true
        if not tried[name] then fresh[#fresh + 1] = name end
    end
    for name in pairs(tried) do if not still[name] then tried[name] = nil end end
    return fresh
end

-- Where the living placed characters of both are, and in which state. By itself too: they walk on while an import waits.
function syncstate.compareCharacters(sourceChars, targetChars)
    local c = category("characters")
    local la, lb = alive(sourceChars), alive(targetChars)
    for _, name in ipairs(sortedKeys(la)) do
        local other = lb[name]
        if other then
            c.total = c.total + 1
            local gap = dist(la[name], other)
            local want, now = la[name].state or "", other.state or ""
            if gap > syncstate.TOLERANCE.character then note(c, "%s %.0f units apart", name, gap)
            -- No state: not an enemy, or one between two states.
            elseif want ~= "" and now ~= "" and want ~= now then note(c, "%s in %s against %s", name, now, want)
            end
        end
    end
    return c
end

-- What the target has otherwise than the source: a list of { name, total, differing, notes }, in a fixed order.
-- changed(wantKeys, nowKeys) gives the differing keys of one level actor (levelstate.changed).
function syncstate.compare(source, target, changed)
    local tol = syncstate.TOLERANCE
    local out = {}
    local function add(c) out[#out + 1] = c return c end

    local c = add(category("spyro"))
    local a, b = source.spyro, target.spyro
    c.total = 8
    if a.x and b.x then
        local gap = dist(a, b)
        if gap > tol.position then note(c, "position %.1f units apart", gap) end
        if angle(a.yaw or 0, b.yaw or 0) > tol.yaw then note(c, "facing %.1f against %.1f", b.yaw or 0, a.yaw or 0) end
        local dv = math.sqrt(((a.vx or 0) - (b.vx or 0)) ^ 2 + ((a.vy or 0) - (b.vy or 0)) ^ 2 + ((a.vz or 0) - (b.vz or 0)) ^ 2)
        if dv > tol.velocity then note(c, "velocity %.0f units/s apart", dv) end
        if a.mode ~= b.mode or (a.custom or 0) ~= (b.custom or 0) then
            note(c, "movement mode %s/%s against %s/%s", tostring(b.mode), tostring(b.custom), tostring(a.mode), tostring(a.custom))
        end
        for _, ability in ipairs({ "jumping", "swimming", "skating" }) do
            if a[ability] and b[ability] and a[ability] ~= b[ability] then
                note(c, "%s only in the %s", ability, b[ability] == 1 and "target" or "source")
            end
        end
        if a.health and b.health and math.abs(a.health - b.health) > 0.5 then note(c, "health %g against %g", b.health, a.health) end
        if a.camYaw and b.camYaw and angle(a.camYaw, b.camYaw) > tol.camera then
            note(c, "camera yaw %.1f against %.1f", b.camYaw, a.camYaw)
        end
    else
        note(c, "no Spyro in %s", a.x and "the target" or "the source")
    end

    c = add(category("counters"))
    for _, list in ipairs({ { "item", source.items, target.items }, { "collected item", source.levelItems, target.levelItems } }) do
        for _, id in ipairs(sortedKeys(list[2])) do
            c.total = c.total + 1
            if list[3][id] ~= list[2][id] then note(c, "%s %d: %s against %d", list[1], id, tostring(list[3][id]), list[2][id]) end
        end
    end

    c = add(category("spirit"))
    if source.spirit or target.spirit then
        c.total = 1
        if source.spirit ~= target.spirit then note(c, "%s against %s", tostring(target.spirit), tostring(source.spirit)) end
    end

    c = add(category("gems"))
    for _ in pairs(source.loot) do c.total = c.total + 1 end
    onlyOne(source.loot, target.loot, function(name, side) note(c, "%s only in the %s", name, side) end)

    c = add(category("chests"))
    for _, id in ipairs(sortedKeys(source.chests)) do
        c.total = c.total + 1
        local other = target.chests[id]
        if not other then note(c, "%s only in the source", id)
        elseif syncstate.chestBroken(other.state) ~= syncstate.chestBroken(source.chests[id].state) then
            note(c, "%s %s against %s", id, other.state == "" and "no state" or other.state, source.chests[id].state)
        end
    end

    c = add(category("enemies")) -- who is alive
    local la, lb = alive(source.chars), alive(target.chars)
    for _, ch in pairs(source.chars) do if ch.placed then c.total = c.total + 1 end end
    onlyOne(la, lb, function(name, side) note(c, "%s alive only in the %s", name, side) end)

    c = add(category("challenge")) -- the enemies it spawned
    for _, name in ipairs(sortedKeys(source.chars)) do
        local there, now = source.chars[name], target.chars[name]
        if spawnedEnemy(there) then
            c.total = c.total + 1
            if there.dead then
                if now and not now.dead then note(c, "%s alive only in the target", name) end
            elseif not now or now.dead then note(c, "%s alive only in the source", name) end
        end
    end

    add(syncstate.compareCharacters(source.chars, target.chars))

    c = add(category("spawned loot"))
    local counts = {}
    for _, s in ipairs(source.spawned) do counts[s.class] = (counts[s.class] or 0) + 1 c.total = c.total + 1 end
    for _, s in ipairs(target.spawned) do counts[s.class] = (counts[s.class] or 0) - 1 end
    for _, class in ipairs(sortedKeys(counts)) do
        if counts[class] ~= 0 then note(c, "%s: %+d in the source", class, counts[class]) end
    end

    c = add(category("level actors")) -- doors, platforms, triggers, timelines: levelstate's values
    for _, name in ipairs(sortedKeys(source.actors)) do
        local want, now = source.actors[name], target.actors[name]
        if want.keys and next(want.keys) then
            c.total = c.total + 1
            if not now then note(c, "%s only in the source", name)
            elseif now.keys then
                local keys, moving = {}, movesOn(want.keys, now.keys)
                for _, key in ipairs(changed(want.keys, now.keys)) do
                    if not NOT_STATE[key] and not moving(key) then keys[#keys + 1] = key end
                end
                if #keys > 0 then
                    note(c, "%s: %s%s", name, table.concat(keys, " ", 1, math.min(#keys, 4)), #keys > 4 and " ..." or "")
                end
            end
        end
    end
    for _, name in ipairs(sortedKeys(target.actors)) do
        local e = target.actors[name]
        -- A sublevel the source has nothing of was not loaded there.
        if e.keys and not source.actors[name] and source.sublevels[name:match("^[^/]*")] then
            note(c, "%s only in the target", name)
        end
    end
    return out
end

-- "spyro ok, gems 3 of 310 (a only in the source, ...), ..." and the number of categories that differ.
function syncstate.summary(categories)
    local parts, bad = {}, 0
    for _, c in ipairs(categories) do
        if c.differing == 0 then
            parts[#parts + 1] = string.format("%s ok (%d)", c.name, c.total)
        else
            bad = bad + 1
            parts[#parts + 1] = string.format("%s %d of %d differ (%s%s)", c.name, c.differing, c.total,
                table.concat(c.notes, "; "), c.differing > #c.notes and "; ..." or "")
        end
    end
    return table.concat(parts, " | "), bad
end

return syncstate
