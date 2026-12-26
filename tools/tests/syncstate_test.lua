-- The probe's lib/syncstate.lua (mirror play's state file): what is written is read back, and each category of
-- difference between two games is found and named.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path
local syncstate = require("lib.syncstate")

local failures = 0
local function check(ok, what)
    if not ok then
        failures = failures + 1
        print("FAIL: " .. what)
    end
end

-- A file in memory.
local function buffer()
    local parts = {}
    return { write = function(_, ...) for _, v in ipairs({ ... }) do parts[#parts + 1] = tostring(v) end end,
             lines = function() return table.concat(parts):gmatch("([^\n]*)\n") end }
end

local function game()
    local st = syncstate.new("LS102")
    st.clock, st.gameClock = 1766600000, 12.5
    st.spyro = { x = 100, y = -200, z = 50.25, pitch = 0, yaw = 90, roll = 0, vx = 300, vy = 0, vz = -10, mode = 1, custom = 0, jumping = 0, swimming = 0, skating = 0,
                 ctrlPitch = -10, ctrlYaw = 95, camYaw = 95, health = 3, healthMax = 3 }
    st.items = { [19] = 3, [20] = 4, [37] = 0 }
    st.levelItems = { [1] = 250, [16] = 2, [29] = 0 }
    st.spirit = 4
    st.chars = {
        Gnorc_1 = { class = "BP_Gnorc_C", placed = true, dead = false, x = 10, y = 20, z = 30, yaw = 45, vx = 1, vy = 2, vz = 0,
                    mode = 1, state = "State_Idle" },
        Gnorc_2 = { class = "BP_Gnorc_C", placed = true, dead = true, x = 0, y = 0, z = 0, yaw = 0, vx = 0, vy = 0, vz = 0,
                    mode = 0, state = "State_Death" },
        Lizard_C_0 = { class = "Lizard_C", placed = false, dead = false, x = 5, y = 5, z = 0, yaw = 0, vx = 0, vy = 0, vz = 0,
                       mode = 1, state = "FalconEnemyState_Idle" },
        Lizard_C_1 = { class = "Lizard_C", placed = false, dead = true, x = 9, y = 5, z = 0, yaw = 0, vx = 0, vy = 0, vz = 0,
                       mode = 1, state = "FalconEnemyState_Death" },
    }
    st.chests = { ["LS102_design/Chest_1"] = { class = "BP_Chest_C", state = "State_Idle" } }
    st.loot = { ["LS102_loot/Gem_1"] = "BP_Loot_Red_C", ["LS102_loot/Gem_2"] = "BP_Loot_Green_C" }
    st.spawned = { { class = "BP_Loot_Red_C", name = "BP_Loot_Red_C_3", x = 1, y = 2, z = 3 } }
    st.actors = {
        ["LS102_design/Door_1"] = { class = "BP_Door_C", keys = { ["v:Open"] = "b 0", ["t:Timeline"] = "0.0000 0 0 1" } },
        ["LS102_loot/Gem_1"] = { class = "BP_Loot_Red_C" },
    }
    st.sublevels = { LS102_design = true, LS102_loot = true }
    return st
end

-- The level lines stand in for lib/levelstate.lua's: "A" starts an actor, "K" is a value of it.
local function writeLevel(st)
    return function(file)
        for name, e in pairs(st.actors) do
            file:write("A\t", name, "\t", e.class, "\n")
            for key, value in pairs(e.keys or {}) do file:write("K\t", key, "\t", value, "\n") end
        end
    end
end
local function readBack(st)
    local file = buffer()
    syncstate.write(file, st, writeLevel(st))
    local actors, sublevels, keys = {}, {}, nil
    local back, why = syncstate.read(file.lines(), function(line)
        local kind, a, b = line:match("^(%u)\t([^\t]*)\t(.*)$")
        if kind == "A" then
            keys = nil
            actors[a] = { class = b }
            sublevels[a:match("^[^/]*")] = true
            keys = actors[a]
        elseif kind == "K" then
            keys.keys = keys.keys or {}
            keys.keys[a] = b
        end
    end)
    if back then back.actors, back.sublevels = actors, sublevels end
    return back, why
end
local function changed(want, now)
    local keys = {}
    for key, value in pairs(want) do if now[key] ~= value then keys[#keys + 1] = key end end
    table.sort(keys)
    return keys
end
local function byName(categories)
    local out = {}
    for _, c in ipairs(categories) do out[c.name] = c end
    return out
end

-- 1. What is written is read back: a game compared with its own file differs in nothing.
local a = game()
local back, why = readBack(a)
check(back ~= nil, "the file reads back: " .. tostring(why))
if back then
    local text, bad = syncstate.summary(syncstate.compare(back, a, changed))
    check(bad == 0, "a game differs from its own file: " .. text)
    check(back.level == "LS102" and back.clock == 1766600000, "level and clock read back")
    check(back.spyro.z == 50.25 and back.spyro.mode == 1, "Spyro's numbers read back")
    check(back.chars.Gnorc_2.dead and not back.chars.Gnorc_1.dead and back.chars.Gnorc_1.state == "State_Idle", "characters read back")
    check(back.items[19] == 3 and back.items[37] == 0 and back.levelItems[1] == 250 and back.levelItems[29] == 0 and back.spirit == 4,
        "counters read back, a zero too")
    check(#back.spawned == 1 and back.spawned[1].class == "BP_Loot_Red_C", "spawned loot reads back")
end

-- 2. A file of another version, or of nothing, is refused.
local other = buffer()
other:write("sync\t99\nlevel\tLS102\n")
check(syncstate.read(other.lines()) == nil, "a file of another version is refused")
check(syncstate.read(buffer().lines()) == nil, "an empty file is refused")

-- 3. Each category is found on its own, and only it.
local cases = {
    { "spyro", function(b) b.spyro.x = b.spyro.x + 50 end },
    { "spyro", function(b) b.spyro.mode = 3 end },
    { "spyro", function(b) b.spyro.yaw = -170 end },
    { "spyro", function(b) b.spyro.health = 1 end },
    { "spyro", function(b) b.spyro.jumping = 1 end },
    { "spyro", function(b) b.spyro.swimming = 1 end },
    { "spyro", function(b) b.spyro.skating = 1 end },
    { "counters", function(b) b.items[19] = 2 end },
    { "challenge", function(b) b.chars.Lizard_C_0.dead = true end },
    { "challenge", function(b) b.chars.Lizard_C_0 = nil end },
    { "challenge", function(b) b.chars.Lizard_C_1.dead = false end },
    { "counters", function(b) b.levelItems[1] = 249 end },
    { "spirit", function(b) b.spirit = 0 end },
    { "gems", function(b) b.loot["LS102_loot/Gem_2"] = nil end },
    { "gems", function(b) b.loot["LS102_loot/Gem_9"] = "BP_Loot_Red_C" end },
    { "chests", function(b) b.chests["LS102_design/Chest_1"].state = "State_Death" end },
    { "enemies", function(b) b.chars.Gnorc_1.dead = true end },
    { "enemies", function(b) b.chars.Gnorc_2.dead = false end },
    { "characters", function(b) b.chars.Gnorc_1.x = 500 end },
    { "characters", function(b) b.chars.Gnorc_1.state = "State_Attack" end },
    { "spawned loot", function(b) b.spawned = {} end },
    { "level actors", function(b) b.actors["LS102_design/Door_1"].keys["v:Open"] = "b 1" end },
    { "level actors", function(b) b.actors["LS102_design/Door_1"] = nil end },
    { "level actors", function(b) b.actors["LS102_design/Extra"] = { class = "BP_Door_C", keys = { ["v:Open"] = "b 0" } } end },
}
for i, case in ipairs(cases) do
    local b = game()
    case[2](b)
    local found = byName(syncstate.compare(a, b, changed))
    for name, c in pairs(found) do
        local want = name == case[1]
        check((c.differing > 0) == want, string.format("case %d (%s): %s %s", i, case[1], name,
            want and "should differ" or "should not: " .. table.concat(c.notes, "; ")))
    end
end

local found = { settings = { class = "FalconWorldSettings" }, door = { class = "BP_Door_C" } }
syncstate.dropUnseen(found)
check(not found.settings and found.door, "a sublevel's settings are no level state")

-- 4. Within the tolerances two games are the same; a yaw across +-180 is a small turn.
local b = game()
b.spyro.x, b.spyro.yaw, b.spyro.vx = b.spyro.x + 3, 91, 310
b.chars.Gnorc_1.x = b.chars.Gnorc_1.x + 40
local _, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "small gaps are within the tolerances")
local c, d = game(), game()
c.spyro.yaw, d.spyro.yaw = 179.5, -179.5
_, bad = syncstate.summary(syncstate.compare(c, d, changed))
check(bad == 0, "179.5 and -179.5 degrees are one degree apart")

-- A flight race that ended in one game only is not synced; one both are in, and a flight elsewhere, are.
c, d = game(), game()
c.level, d.level, c.spyro.mode, d.spyro.mode = "LS325", "LS325", 5, 3
check(syncstate.raceOver(c, d) and syncstate.raceOver(d, c), "a race only one game is still in is refused")
d.spyro.mode = 5
check(not syncstate.raceOver(c, d), "a race both games are in is synced")
c.level, d.level, d.spyro.mode = "LS315", "LS315", 3
check(not syncstate.raceOver(c, d), "flying in an ordinary level is synced")

-- 5. An actor of a sublevel the source had not loaded is not the target's extra.
b = game()
b.actors["LS102_cinematics/Camera_1"] = { class = "BP_Cam_C", keys = { ["v:On"] = "b 1" } }
_, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "a sublevel only the target has loaded is left alone")

-- 6. The summary names what differs.
b = game()
b.loot["LS102_loot/Gem_2"] = nil
local text
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 1 and text:find("gems 1 of 2 differ (LS102_loot/Gem_2 only in the source)", 1, true) ~= nil, "the summary names the gem: " .. text)

-- 7. A character the game spawned has another name in each game: it is nobody's missing enemy.
b = game()
b.chars.SaveFairy_C_0 = { class = "SaveFairy_C", placed = false, dead = false, x = 0, y = 0, z = 0, yaw = 0, vx = 0, vy = 0, vz = 0,
                          mode = 1, state = "" }
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "a spawned character counts as a difference: " .. text)

-- 8. A fresh chest has no state yet and a whole one's is named by its class: only broken against whole differs.
b = game()
b.chests["LS102_design/Chest_1"].state = ""
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "a whole chest without a state counts as a difference: " .. text)
b.chests["LS102_design/Chest_1"].state = "open"
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 1 and text:find("chests 1 of 1", 1, true) ~= nil, "a broken chest against a whole one is found: " .. text)

-- 9. A Blueprint's copy of the frame time differs with the framerate, not with the level.
b = game()
a.actors["LS102_design/Door_1"].keys["v:DeltaSeconds"] = "f 0.0333"
b.actors["LS102_design/Door_1"].keys["v:DeltaSeconds"] = "f 0.0031"
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "a frame time counts as a difference: " .. text)
a.actors["LS102_design/Door_1"].keys["cr:Prompt"] = "r 0 10 0"
b.actors["LS102_design/Door_1"].keys["cr:Prompt"] = "r 0 80 0"
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "a billboard turned to the camera counts as a difference: " .. text)

-- 9b. A cage that swings in both games is elsewhere in its swing; one that swings in only one of them differs.
local function cage(st, timeline, pivot, open)
    st.actors["LS102_design/Door_1"].keys = { ["t:Swing"] = timeline, ["cr:Pivot"] = pivot, ["v:Swing_Angle_1"] = "n " .. pivot:sub(1, 1),
                                              ["v:Open"] = "b " .. open, ["t:Fast"] = "0.0000 0 0 1" }
end
a, b = game(), game()
cage(a, "1.9511 1 0 1", "2.0 0.0 0.0", 0)
cage(b, "0.6200 1 0 1", "7.0 0.0 0.0", 0)
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "a swinging cage counts as a difference: " .. text)
cage(b, "0.6200 1 0 1", "7.0 0.0 0.0", 1)
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 1 and text:find("Door_1: v:Open)", 1, true) ~= nil, "a swinging cage that is open in one game is not found: " .. text)
cage(b, "0.6200 0 0 1", "7.0 0.0 0.0", 0)
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 1, "a cage that swings in one game only is not found: " .. text)
a = game()

-- 10. The shared clock is the wall clock with a fraction.
local now = syncstate.utc()
check(math.abs(now - os.time()) < 1.5 and syncstate.utc() >= now, "utc is not the wall clock: " .. now .. " against " .. os.time())

-- 11. A character between two states has none to read: only two named states can differ.
a, b = game(), game()
local someone
for name, c in pairs(a.chars) do if c.placed and not c.dead then someone = name break end end
a.chars[someone].state, b.chars[someone].state = "", "FalconEnemyState_Idle"
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 0, "a state that could not be read counts as a difference: " .. text)
a.chars[someone].state = "FalconEnemyState_Attack"
text, bad = syncstate.summary(syncstate.compare(a, b, changed))
check(bad == 1 and text:find("characters 1 of", 1, true) ~= nil, "two different states are not found: " .. text)

if failures > 0 then
    print(failures .. " failure(s)")
    os.exit(1)
end
print("syncstate: all checks passed")
