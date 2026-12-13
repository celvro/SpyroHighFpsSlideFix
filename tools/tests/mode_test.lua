-- The probe's run modes (lib/mode.lua) and the cut-down row the "replay" mode samples (lib/row.lua
-- buildLite): a bad config.MODE falls back to full, mode.set refuses unknown names, and buildLite fills
-- every row field tools/replay.lua, tools/quicksave.lua and cmd's `state` read, with the charge tag
-- following ROW_CHARGE_TAG as row.build does.
--
--   lua tools\tests\mode_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

local failures = 0
local function check(cond, what)
    if not cond then
        failures = failures + 1
        print("FAIL " .. what)
    end
end

local config = { MODE = "bogus", ROW_CHARGE_TAG = true }
package.preload["config"] = function() return config end
local logged = {}
package.preload["lib.log"] = function()
    return function(fmt, ...) logged[#logged + 1] = string.format(fmt, ...) end
end
package.preload["lib.mouse"] = function() return { raw = 0 } end

-- ---------------------------------------------------------------- lib/mode.lua

local mode = require("lib.mode")
check(mode.get() == "full", "a bad config.MODE runs full")
check(#logged == 1 and logged[1]:find("bogus"), "a bad config.MODE is logged")
check(mode.full(), "mode.full() at start")
local ok, why = mode.set("lite")
check(not ok and why and mode.get() == "full", "mode.set refuses an unknown name and keeps the mode")
check(mode.set("replay") and mode.get() == "replay" and not mode.full(), "mode.set replay")
check(mode.set("off") and mode.get() == "off", "mode.set off")
check(mode.set("full") and mode.full(), "mode.set full")

-- ---------------------------------------------------------------- row.buildLite

local function valid(t) t.IsValid = function() return true end return t end
local cam = valid({
    GetCameraRotation = function() return { Pitch = -10, Yaw = 45, Roll = 0 } end,
})
local pc = { PlayerCameraManager = cam }
local charging = true
local pawn = {
    K2_GetActorLocation = function() return { X = 1, Y = 2, Z = 3 } end,
    K2_GetActorRotation = function() return { Pitch = 0, Yaw = 90, Roll = 0 } end,
    IsPlayingRootMotion = function() return false end,
    bPressedJump = true,
    IGetIsCharging = function(_, out) out.IsCharging = charging end,
}
local cmc = {
    Velocity = { X = 3, Y = 4, Z = -5 }, MovementMode = 1, CustomMovementMode = 0, MaxWalkSpeed = 300,
}
local statics = { GetWorldDeltaSeconds = function() return 1 / 320 end }

local row = require("lib.row")
local r = row.buildLite(pc, pawn, cmc, statics, 12.5)
-- Every field the replay-mode callers read (grep r.<field> in tools/replay.lua, tools/quicksave.lua and
-- lib/cmd.lua's state).
local NEED = { "time", "dt", "x", "y", "z", "yaw", "vx", "vy", "vz", "speed", "mode", "customMode",
               "charging", "pressedJump", "camYaw", "camPitch", "rootMotion" }
for _, field in ipairs(NEED) do
    check(r[field] ~= nil, "buildLite fills " .. field)
end
check(r.speed == 5, "buildLite speed is the horizontal speed")
check(r.camYaw == 45 and r.camPitch == -10, "buildLite reads the camera rotation")
check(r.charging == true, "buildLite takes charging from the tag")
config.ROW_CHARGE_TAG = false
charging = false
cmc.MaxWalkSpeed = 458.5
r = row.buildLite(pc, pawn, cmc, statics, 12.6)
check(r.charging == true, "buildLite falls back to MaxWalkSpeed without the tag")
cam.IsValid = function() return false end
r = row.buildLite(pc, pawn, cmc, statics, 12.7)
check(r.camYaw ~= r.camYaw, "buildLite leaves camYaw NaN with no camera manager")

if failures > 0 then
    print(string.format("%d failure(s)", failures))
    os.exit(1)
end
print("mode_test: all passed")
