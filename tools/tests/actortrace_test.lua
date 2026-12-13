-- lib/actortrace.lua's sample(): rows keep their format, a character standing still reuses its row
-- (no location or rotation read) until IDLE_REFRESH (1/30 s) of take time has passed, and anything that
-- changes (velocity, movement mode) is read and written at once.
--
--   lua tools\tests\actortrace_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path
package.preload["lib.log"] = function() return function() end end
local actortrace = require("lib.actortrace")

local failures = 0
local function check(cond, what)
    if not cond then failures = failures + 1; print("FAIL " .. what) end
end

local function valid(t) t.IsValid = function() return true end return t end
local reads = 0
local loc = { X = 110, Y = 220, Z = 30 }
local root = valid(setmetatable({}, { __index = function(_, k)
    if k == "RelativeLocation" then reads = reads + 1 return loc end
    if k == "RelativeRotation" then return { Pitch = 0, Yaw = 45, Roll = 0 } end
end }))
local cmc = valid({ Velocity = { X = 0, Y = 0, Z = 0 }, MovementMode = 1 })
local out = {}
local file = { write = function(_, ...) for _, s in ipairs({ ... }) do out[#out + 1] = s end end }
local st = { file = file, list = { { actor = valid({}), cmc = cmc, root = root, name = "Tub" } },
             ox = 100, oy = 200, gone = 0 }

local function sampleAt(t)
    out = {}
    actortrace.sample(st, t)
    return table.concat(out)
end

check(sampleAt(0) == "0.00000,Tub,10.00,20.00,30.00,0.0,0.0,0.0,1,45.00\n", "first row in the old format")
check(reads == 1, "first row reads the location")
loc = { X = 111, Y = 220, Z = 30 } -- moved without a velocity (a moving base)
check(sampleAt(0.01) == "0.01000,Tub,10.00,20.00,30.00,0.0,0.0,0.0,1,45.00\n", "standing: the cached row, new time")
check(reads == 1, "standing: no location read")
check(sampleAt(0.04):find("Tub,11.00,", 1, true) ~= nil, "refreshed after 1/30 s")
check(reads == 2, "the refresh reads the location")
cmc.Velocity = { X = 5, Y = 0, Z = 0 }
check(sampleAt(0.041) == "0.04100,Tub,11.00,20.00,30.00,5.0,0.0,0.0,1,45.00\n", "moving: read at once")
cmc.Velocity = { X = 0, Y = 0, Z = 0 }
sampleAt(0.042)
cmc.MovementMode = 3
check(sampleAt(0.043):find(",3,45.00", 1, true) ~= nil, "a new movement mode is read at once")
check(reads == 5, "every changed frame reads the location")
st.list[1].actor.IsValid = function() return false end
check(sampleAt(0.05) == "" and st.gone == 1, "a freed character is dropped")

if failures > 0 then print(failures .. " failure(s)") os.exit(1) end
print("actortrace_test: all passed")
