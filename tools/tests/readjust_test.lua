-- fixes/readjust.lua (the Spyro 3 quest walk retry): which path moves it takes for a readjust walk.
local root = (arg[0]:gsub("[^/\\]+$", "")) .. "../../ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/"
package.path = root .. "?.lua;" .. package.path
package.preload["config"] = function() return { FIX_READJUST_WALK = true } end
package.preload["lib.log"] = function() return function() end end

local onQuest = nil
local moves = 0
local navigation = { IsValid = function() return true end, SimpleMoveToLocation = function() moves = moves + 1 end }
StaticFindObject = function() return navigation end
RegisterCustomProperty = function() end
PropertyTypes = { FloatProperty = 1 }
NotifyOnNewObject = function(_, cb) onQuest = cb end

local fix = require("fixes.readjust")
assert(onQuest, "the fix did not watch for QuestLevelActors")

local failures = 0
local function check(ok, msg) if not ok then failures = failures + 1 print("FAIL " .. msg) end end

local nextAddress = 100
local function newQuest()
    nextAddress = nextAddress + 1
    local address = nextAddress
    local readjust = { ReadjustTargetX = 0, ReadjustTargetY = 0, ReadjustTargetZ = 0, IsValid = function() return true end }
    local q = {
        SpyroReadjust = readjust, valid = true,
        IsValid = function(self) return self.valid end,
        GetAddress = function() return address end,
        GetFName = function() return { ToString = function() return "QuestLevelActor_1" end } end,
    }
    onQuest(q)
    return q
end

local pawnAt = { X = 0, Y = 0, Z = 0 }
local request = { X = 0, Y = 0, Z = 0 }
local ctx = {
    dt = 1 / 320, pc = {},
    cmc = setmetatable({}, { __index = function(_, k) if k == "RequestedVelocity" then return request end end }),
    pawn = { K2_GetActorLocation = function() return pawnAt end },
}
local function frames(n) for _ = 1, n do fix.update(ctx) end end
-- A path move that ends `short` units from (tx, ty); returns the re-requests the fix made over the next 2 s.
local function pathMove(tx, ty, short)
    moves = 0
    request.X = 100 frames(5) request.X = 0
    pawnAt = { X = tx - short, Y = ty, Z = 0 }
    frames(640)
    return moves
end

local q = newQuest()
frames(2)
check(pathMove(0, 0, 100) == 0, "a fresh QuestLevelActor (zero target): an ordinary path move was taken for a readjust walk")

q.SpyroReadjust.ReadjustTargetX, q.SpyroReadjust.ReadjustTargetY = 5000, 200
check(pathMove(5000, 200, 100) > 0, "a readjust walk that stopped 100 units short was not re-requested")

fix.reset()
frames(2)
check(pathMove(5000, 200, 300) == 0, "after a reset, an ordinary path move near the old target was taken for a readjust walk")

fix.reset()
q.SpyroReadjust.ReadjustTargetX = 6000
check(pathMove(6000, 200, 100) > 0, "a new readjust target after a reset was not taken for a walk")

fix.reset()
q.SpyroReadjust.ReadjustTargetX = 7000
check(pathMove(7000, 200, 1681) == 0, "a talk's walk-in that ended 1681 units from the quest target was walked on")

fix.reset()
q.SpyroReadjust.ReadjustTargetX = 1000
check(pathMove(1000, 200, 100) == 0, "a path move away from the quest target was taken for the quest's walk")

q.valid = false
frames(2)
newQuest()
check(pathMove(0, 0, 100) == 0, "after a level load, an ordinary path move was taken for a readjust walk")

if failures > 0 then print(failures .. " failure(s)") os.exit(1) end
print("readjust: all passed")
