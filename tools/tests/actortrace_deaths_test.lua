-- Drives the probe's lib/actortrace.lua death log (docs/defeat-matrix.md) against fake characters: each
-- character asked IsDead at most DEATH_CHECKS a frame, round robin; one "# death" line the first frame a
-- character answers yes and never again; nothing asked of a character dead at the start, of one that
-- cannot die (no IsDead), or of one that was freed; the header carries "# deaths,on".
--
--   lua tools\tests\actortrace_deaths_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

package.preload["lib.log"] = function() return function() end end

local failures = 0
local function check(ok, what)
    if not ok then failures = failures + 1; print("FAIL " .. what) else print("ok   " .. what) end
end

-- Fake world -------------------------------------------------------------------------------------------
local nextAddress = 0x1000
local function obj(fields)
    nextAddress = nextAddress + 0x10
    local o = fields or {}
    o.address = nextAddress
    o.valid = true
    o.IsValid = function(self) return self.valid end
    o.GetAddress = function(self) return self.address end
    return o
end
local function fname(s) return { ToString = function() return s end } end
local deadAsked = {}  -- name -> times IsDead was asked
local function character(name, class, opts)
    opts = opts or {}
    local c = obj()
    c.name, c.dead, c.freedAsked = name, opts.dead or false, 0
    c.GetFName = function() return fname(name) end
    c.GetClass = function() return { GetFName = function() return fname(class) end } end
    c.CharacterMovement = obj({ Velocity = { X = 0, Y = 0, Z = 0 }, MovementMode = 1 })
    c.RootComponent = obj({ RelativeLocation = { X = 100, Y = 0, Z = 0 }, RelativeRotation = { Yaw = 0 } })
    if not opts.cannotDie then
        c.IsDead = function(self)
            if not self.valid then self.freedAsked = self.freedAsked + 1 end
            deadAsked[name] = (deadAsked[name] or 0) + 1
            return self.dead
        end
    end
    c.FalconEnemy = { BP_GetCurrentStateName = function() return fname(c.dead and "Death" or "Idle") end }
    return c
end

local pawn = character("Spyro", "BP_CPS1999_Playable_C", { cannotDie = true })
pawn.Mesh = { GetAnimInstance = function() return { GetCurrentActiveMontage = function()
    return obj({ GetFName = function() return fname("AM_Flame") end }) end } end }

local list = {}
for i = 1, 9 do list[i] = character(string.format("Goon%d", i), "BP_CES1009_Goon_C") end
list[10] = character("Corpse", "BP_CES1009_Goon_C", { dead = true })
list[11] = character("Fairy", "SaveFairy_C", { cannotDie = true })
list[12] = character("Freed", "BP_CES1009_Goon_C")
list[13] = pawn
FindAllOf = function() return list end

-- Capture the file ---------------------------------------------------------------------------------------
local written = {}
local realOpen = io.open
io.open = function(path, mode)
    if path == "fake_actors.csv" then
        return { write = function(_, ...) for _, s in ipairs({ ... }) do written[#written + 1] = s end end,
                 close = function() end }
    end
    return realOpen(path, mode)
end

local actortrace = require("lib.actortrace")
local st = actortrace.open("fake_actors.csv", { x = 0, y = 0 }, pawn)
for k in pairs(deadAsked) do deadAsked[k] = nil end -- open asks everyone once, for the header
local text = table.concat(written)
check(text:find("# deaths,on\n", 1, true) ~= nil, "header says the death log is on")
check(text:find("# actor,Corpse,BP_CES1009_Goon_C,dead", 1, true) ~= nil, "a character dead at the start is listed dead")

local row = { x = 0, y = 0, z = 0, dt = 1 / 320, charging = true }
local function frame(t)
    local before = {}
    for k, v in pairs(deadAsked) do before[k] = v end
    actortrace.sample(st, t, row)
    local asked = 0
    for k, v in pairs(deadAsked) do asked = asked + v - (before[k] or 0) end
    return asked
end

-- Frame 1: four asked, none dead.
check(frame(0.0) == 4, "four characters asked IsDead in a frame")
-- Goon6 dies; within the next frames the round robin reaches it.
list[6].dead = true
list[12].valid = false  -- freed: never asked again
local maxAsked = 0
for i = 1, 6 do maxAsked = math.max(maxAsked, frame(i * 0.01)) end
check(maxAsked <= 4, "never more than four a frame")
text = table.concat(written)
local deaths = {}
for line in text:gmatch("# death,([^\n]*)\n") do deaths[#deaths + 1] = line end
check(#deaths == 1, "one death line (got " .. #deaths .. ")")
if deaths[1] then
    local f = {}
    for v in (deaths[1] .. ","):gmatch("([^,]*),") do f[#f + 1] = v end
    check(f[2] == "Goon6" and f[3] == "BP_CES1009_Goon_C", "the death names the character and its class")
    check(tonumber(f[7]) and math.abs(tonumber(f[7]) - 100) < 0.01, "the distance from the player is written")
    check(f[8] == "BP_CPS1999_Playable_C" and f[9] == "true" and f[10] == "AM_Flame" and f[11] == "Death",
        "who, charging, his montage and the enemy's state are written")
    check(tonumber(f[12]) and math.abs(tonumber(f[12]) - 1 / 320) < 1e-5, "the frame's dt is written")
end
-- Goon6 stays dead: no second line, and it is no longer asked.
local askedBefore = deadAsked["Goon6"]
for i = 7, 12 do frame(i * 0.01) end
local again = 0
for _ in table.concat(written):gmatch("# death,") do again = again + 1 end
check(again == 1, "a dead character is logged once")
check(deadAsked["Goon6"] == askedBefore, "a dead character is not asked again")
check((deadAsked["Corpse"] or 0) == 0, "one dead at the start is never asked")
check(list[12].freedAsked == 0, "a freed character is never asked")
check((deadAsked["Fairy"] or 0) == 0 and (deadAsked["Spyro"] or 0) == 0, "no IsDead call on one without it, nor on the player")

actortrace.close(st)
io.open = realOpen
if failures > 0 then print(failures .. " failure(s)"); os.exit(1) end
print("all passed")
