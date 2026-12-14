-- The world tour's kill mode (tools/worldtour/kill.lua and plan.lua's killStops) against a stubbed route:
-- one stop per enemy class and level, the flame stop preferred, the method from the weakness table (and by
-- CxS number for a class it does not list), hand-take methods left out and written down, bosses and NPCs
-- never picked, the death-state rule, and the generated weakness.lua itself.
--
--   lua tools\tests\killplan_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

local failures = 0
local function check(cond, what)
    if cond then print("ok   " .. what) else print("FAIL " .. what); failures = failures + 1 end
end

-- The real table first, before it is stubbed.
local okReal, real = pcall(require, "tools.worldtour.weakness")
check(okReal and type(real) == "table", "weakness.lua loads")
local count, methods = 0, {}
for _, m in pairs(okReal and real or {}) do count = count + 1; methods[m] = true end
check(count > 300, "weakness.lua lists the enemy classes (" .. count .. ")")
check(methods.flame and methods.charge and methods.powerup, "weakness.lua has flame, charge and powerup classes")
check(real and real["BP_CES1015_Ram_C"] == "flame", "the Stone Hill ram is flamed")
package.loaded["tools.worldtour.weakness"] = nil

local tmp = os.getenv("TEMP") .. "\\killplantest"
os.execute('mkdir "' .. tmp .. '" 2>nul')
os.execute('del /q "' .. tmp .. '\\*" 2>nul')
local logged = {}
package.preload["lib.log"] = function()
    return function(fmt, ...) logged[#logged + 1] = string.format(fmt, ...) end
end
package.preload["lib.paths"] = function() return { modDir = tmp } end
package.preload["tools.worldtour.weakness"] = function()
    return {
        BP_CES1_Armour_C = "flameBack",
        BP_CES2_Metal_C = "charge",
        BP_CES3_Soft_C = "flame",
        BP_CES4_Super_C = "powerup",
        BP_CES5_Bash_C = "headbash",
        BP_CES6_Variant_C = "flame",
        BP_CFS7_Fodder_C = "flame",
    }
end
local route = {}
local function stop(level, script, note) route[#route + 1] = { level = level, script = script, note = note, x = 0, y = 0, z = 0 } end
stop("LS101", "charge", "BP_CES3_Soft_C")
stop("LS101", "flame", "BP_CES3_Soft_C")      -- the flame stop replaces the charge one
stop("LS101", "flame", "BP_CES3_Soft_C")      -- a second of the same class: not picked
stop("LS101", "flame", "BP_CES1_Armour_C")
stop("LS101", "charge", "BP_CES2_Metal_C")
stop("LS101", "flame", "BP_CES4_Super_C")     -- hand take
stop("LS101", "charge", "BP_CES4_Super_C")    -- hand take, noted once
stop("LS101", "walk", "BP_CES2_Metal_C")      -- not an attack stop
stop("LS101", "flame", "BP_CBS1_Boss_C")      -- a boss
stop("LS101", "flame", "BP_CNS1_Npc_C")       -- an NPC
stop("LS101", "flame", "CES6_Variant_Level_C") -- a level's own Blueprint: by its number
stop("LS101", "flame", "BP_CES9_Unknown_C")   -- nothing known: flame, then charge
stop("LS102", "flame", "BP_CES3_Soft_C")      -- the same class in another level
stop("LS102", "flame", "BP_CFS7_Fodder_C")    -- fodder is fought in kill mode
stop("LS102", "flame", "BP_CES5_Bash_C")
package.preload["tools.routes"] = function()
    return { load = function() end, all = function() return route end }
end
package.preload["tools.worldtour.scripts"] = function()
    return { exists = function() return true end, approach = function() return 140 end }
end

local kill = require("tools.worldtour.kill")
local plan = require("tools.worldtour.plan")

check(kill.isDeath("Death") and kill.isDeath("LaunchToDeath") and kill.isDeath("Death_Fire"), "death states")
check(not kill.isDeath("Deathless") and not kill.isDeath("Explode") and not kill.isDeath("Idle"), "not death states")
check(kill.method("BP_CES2_Metal_C") == "charge", "method by class")
check(kill.method("CES6_Variant_Level_C") == "flame", "method by CxS number")
check(kill.method("BP_CES9_Unknown_C") == "none", "unknown class is none")

local picked = plan.stops({ kill = true, nohunt = true })
local got = {}
for _, e in ipairs(picked) do got[#got + 1] = e.stop.level .. " " .. e.stop.note .. " " .. e.stop.script .. " " .. e.id end
local text = table.concat(got, "\n")
check(#picked == 7, "seven kill stops (got " .. #picked .. ":\n" .. text .. ")")
check(text:find("LS101 BP_CES3_Soft_C killFlame 2", 1, true), "flame stop preferred over charge, first of its class")
check(text:find("LS101 BP_CES1_Armour_C killFlameBack", 1, true), "front armour is flamed from behind")
check(text:find("LS101 BP_CES2_Metal_C killCharge", 1, true), "metal is charged")
check(text:find("LS101 CES6_Variant_Level_C killFlame", 1, true), "level variant by number")
check(text:find("LS101 BP_CES9_Unknown_C killFlame", 1, true), "unknown starts with a flame")
check(text:find("LS102 BP_CES3_Soft_C killFlame", 1, true), "same class in another level")
check(text:find("LS102 BP_CFS7_Fodder_C killFlame", 1, true), "fodder picked")
check(not text:find("Boss") and not text:find("Npc") and not text:find("Super") and not text:find("Bash"), "no boss, NPC or hand-take class")
for _, e in ipairs(picked) do
    if e.stop.note == "BP_CES9_Unknown_C" then
        check(e.stop.killPlan[2] == "killCharge", "unknown falls back to a charge")
    end
end
check(route[2].script == "flame", "the route itself is left alone")

local file = io.open(tmp .. "\\autotest_killskip.txt", "r")
local skipText = file and file:read("a") or ""
if file then file:close() end
local _, superCount = skipText:gsub("BP_CES4_Super_C", "")
check(superCount == 1 and skipText:find("powerup", 1, true), "power-up class noted once for a hand take")
check(skipText:find("LS102 BP_CES5_Bash_C headbash", 1, true), "headbash class noted")

local level = plan.stops({ kill = true, level = "LS102", nohunt = true })
check(#level == 2, "level= filter (got " .. #level .. ")")
local hunted = plan.stops({ kill = true, level = "LS102,LS105" })
local order = {}
for _, e in ipairs(hunted) do order[#order + 1] = e.stop.level .. (e.stop.hunt and " hunt" or " " .. e.stop.note) end
check(table.concat(order, ",") == "LS102 BP_CES3_Soft_C,LS102 BP_CFS7_Fodder_C,LS102 hunt,LS105 hunt",
    "a hunt marker closes each level, also one with no route stop (" .. table.concat(order, ",") .. ")")
local half = plan.stops({ kill = true, part = "1/2", nohunt = true })
check(#half == 3, "part=1/2 (got " .. #half .. ")")
local steps = plan.build(picked, { 30 }, true)
check(#steps == 7 and steps[1].cap == 30 and not steps[1].measure, "no lead stops in kill mode")

if failures > 0 then print(failures .. " failure(s)"); os.exit(1) end
print("all passed")
