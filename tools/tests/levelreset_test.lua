-- lib/levelreset.lua against stubbed modules. A boss arena is re-entered by travel and reported fresh
-- once settled. Any other level is reloaded by sublevels, and that reload fails when the game ended up in
-- another level. A re-entry that never settles fails after the timeout, and cancel drops the callback.
--
--   lua tools\tests\levelreset_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

local now = 0
os.clock = function() return now end

local world = { level = "LS319", travelling = false, reloadDone = nil, travelTo = nil, state = 3 }
package.preload["lib.log"] = function() return function() end end
package.preload["lib.levels"] = function()
    return { current = function() return world.level end, pending = function() return 0 end }
end
package.preload["tools.quicksave"] = function()
    return {
        reloadLevel = function(_, onDone) world.reloadDone = onDone return true end,
        travel = function(_, level) world.travelTo, world.travelling = level, true return true end,
        travelling = function() return world.travelling end,
    }
end
package.preload["lib.gameswap"] = function() return { running = function() return false end } end
package.preload["lib.resume"] = function() return { busy = function() return false end } end
package.preload["lib.igc"] = function() return { active = function() return false end } end
package.preload["lib.dialogue"] = function() return { open = function() return false end, advance = function() end } end
package.preload["lib.realkeys"] = function()
    return { SPACE = 32, start = function() end, ready = function() return true end, tap = function() end }
end
package.preload["lib.gamestate"] = function()
    return { CUTSCENE = 5, current = function() return world.state end }
end

local levelreset = require("lib.levelreset")
local failures = 0
local function check(ok, what)
    print((ok and "ok   " or "FAIL ") .. what)
    if not ok then failures = failures + 1 end
end
local pawn = {}
local function frames(n) for _ = 1, n do now = now + 0.05 levelreset.update(pawn, { mode = 1 }) end end

check(levelreset.byTravel("LS326") and levelreset.byTravel("LS106") and not levelreset.byTravel("LS319")
      and not levelreset.byTravel("LS338") and not levelreset.byTravel(nil), "boss arenas, not hubs or the throne room")

-- An ordinary level: a sublevel reload, not fresh; fails when the game left the level meanwhile.
local got = nil
check(levelreset.reload(pawn, "LS319", function(fresh, failed) got = { fresh = fresh, failed = failed } end), "LS319 reloads")
check(world.travelTo == nil and world.reloadDone ~= nil, "by sublevels, not by travel")
world.reloadDone()
check(got and got.fresh == false and got.failed == nil, "a reload that stays in the level succeeds, not fresh")
levelreset.reload(pawn, "LS319", function(fresh, failed) got = { fresh = fresh, failed = failed } end)
world.level = "LS326"
world.reloadDone()
check(got.failed and got.failed:match("left LS319 for LS326"), "a reload that ends in another level fails: " .. tostring(got.failed))

-- A boss arena: travel, then settle; fresh.
got, world.level, world.reloadDone = nil, "LS326", nil
check(levelreset.reload(pawn, "LS326", function(fresh, failed) got = { fresh = fresh, failed = failed } end), "LS326 resets")
check(world.travelTo == "LS326" and world.reloadDone == nil and levelreset.busy(), "by travel, not by sublevels")
frames(40)
check(got == nil, "not done while travelling")
world.travelling, world.state = false, 5
frames(40)
check(got == nil, "not done during the intro cutscene")
world.state = 3
frames(40)
check(got and got.fresh == true and got.failed == nil and not levelreset.busy(), "done and fresh once settled")

-- A re-entry that never settles fails after the timeout; cancel drops the callback.
got, world.state = nil, 5
levelreset.reload(pawn, "LS326", function(fresh, failed) got = { fresh = fresh, failed = failed } end)
world.travelling = false
frames(20 * 95)
check(got and got.failed and got.failed:match("not re%-entered"), "a re-entry stuck in a cutscene fails: " .. tostring(got and got.failed))
got = nil
levelreset.reload(pawn, "LS326", function() got = true end)
levelreset.cancel()
world.state = 3
frames(100)
check(got == nil and not levelreset.busy(), "cancel drops the callback")

if failures > 0 then
    print(failures .. " failure(s)")
    os.exit(1)
end
print("all passed")
