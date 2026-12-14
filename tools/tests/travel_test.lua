-- Drives tools/quicksave.lua's travel against stubbed modules: a conversation that is up when a travel
-- starts is pressed through with Enter (dialogue.advance) before the level loads, since the load streams the
-- speaker out and leaves its box drawn in the next level for good (LS227's speech in LS229, 2026-12-14,
-- docs/restart-loop.md). Checks: no box loads at once; a box that closes loads after the quiet second; a box
-- that never closes loads after 10 s; a box whose speaker is already gone loads at once; a next line that
-- comes up in the quiet second is pressed too; no Space is ever pressed while closing, whatever the game
-- state; quicksave.travelling() holds throughout.
--
--   lua tools\tests\travel_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

local clock = 0
os.clock = function() return clock end

local logLines, loads, spaces = {}, {}, 0
local scene = { state = 3, box = nil, closeAfter = nil, gone = false, presses = 0, every = {}, next = nil }

local function valid(t) t.IsValid = function() return true end return t end
local gameState = { BP_LoadIntoLevel = function(_, row) loads[#loads + 1] = { level = row, at = clock } end }
local statics = valid({ SetActiveGameIndex = function() end, SetGameIndex = function() end })
local pawn = valid({})
local pc = valid({ Pawn = pawn })

StaticFindObject = function() return statics end
LoadAsset = function() return statics end
FName = function(s) return s end

package.preload["UEHelpers"] = function()
    return { GetGameplayStatics = function() return { GetGameState = function() return gameState end } end }
end
package.preload["lib.log"] = function()
    return function(fmt, ...) logLines[#logLines + 1] = string.format(fmt, ...) end
end
package.preload["lib.dialogue"] = function()
    return {
        up = function() if scene.box then return scene.box, "text box" end return nil end,
        speakerGone = function() return scene.gone end,
        describe = function() return scene.gone and "speaker gone" or "speaker Zoe" end,
        -- Each call is one Enter here; the real pacing is lib/dialogue.lua's (tools/tests/dialogue_test.lua).
        advance = function(every)
            if not scene.box then return false end
            scene.presses = scene.presses + 1
            scene.every[#scene.every + 1] = every
            if scene.closeAfter and scene.presses >= scene.closeAfter then scene.box = nil end
            return true
        end,
    }
end
package.preload["lib.realkeys"] = function()
    return { SPACE = 32, ENTER = 13, start = function() return true end, ready = function() return true end,
             tap = function(key) if key == 32 then spaces = spaces + 1 end return true end }
end
package.preload["lib.gamestate"] = function()
    return { IN_PLAY = 3, CUTSCENE = 5, current = function() return scene.state end }
end
package.preload["lib.frontend"] = function() return { open = function() return false end } end
package.preload["lib.levels"] = function() return { current = function() return "LS227" end } end
package.preload["lib.dump"] = function() return {} end
package.preload["lib.paths"] = function() return { spots = os.getenv("TEMP") .. "\\travel_test_spots.txt" } end
package.preload["lib.util"] = function() return {} end

local quicksave = require("tools.quicksave")

local failures = 0
local function check(cond, what)
    if cond then print("ok   " .. what) else failures = failures + 1 print("FAIL " .. what) end
end
local function logged(pattern)
    for _, l in ipairs(logLines) do if l:find(pattern) then return true end end
    return false
end
-- Frames 0.1 s apart until the load starts (or `limit` s pass). Returns whether travelling() held until then.
local function frames(limit)
    local held = true
    for _ = 1, math.floor(limit * 10) do
        if #loads > 0 then break end
        clock = clock + 0.1
        quicksave.updateTravelIntro(pc)
        if #loads == 0 and not quicksave.travelling() then held = false end
    end
    return held
end
local function start(setup)
    loads, logLines, spaces = {}, {}, 0
    scene.state, scene.box, scene.closeAfter, scene.gone, scene.presses, scene.every = 3, nil, nil, false, 0, {}
    setup()
    local t0 = clock
    local ok = quicksave.travel(pawn, "LS229")
    return ok, t0
end

-- 1. Nothing up: the load starts in the call.
local ok = start(function() end)
check(ok and #loads == 1 and loads[1].level == "LS229" and scene.presses == 0, "no box: loads at once")
frames(0.1)

-- 2. Zoe's box, speaker alive, closes on the 5th press, the game state reading 5: Enter only, then the load.
local t0
ok, t0 = start(function() scene.box, scene.closeAfter, scene.state = {}, 5, 5 end)
check(ok and #loads == 0 and quicksave.travelling(), "a box with its speaker: travel started, no load yet")
local held = frames(15)
check(#loads == 1 and scene.presses == 5, "the box is pressed through (5 presses), then the level loads")
check(held, "travelling() holds while the conversation is pressed through")
check(spaces == 0, "no Space while closing, game state 5: " .. spaces)
check(scene.every[1] == 1, "presses at the travel's pace (every 1 s): " .. tostring(scene.every[1]))
check(loads[1] and loads[1].at - t0 >= 1.0, "the load waits a quiet second after the box closes")
check(logged("conversation over after") and logged("loading LS229"), "the log says the conversation is over")

-- 3. A box that never closes: loads after 10 s anyway, says so, still no Space (state 3).
ok, t0 = start(function() scene.box = {} end)
held = frames(15)
check(#loads == 1 and loads[1].at - t0 >= 10 and loads[1].at - t0 < 10.5, string.format("a box that stays: loads after 10 s (%.1f)", loads[1] and loads[1].at - t0 or -1))
check(held and spaces == 0, "travelling() held and no Space")
check(logged("still up after 10 s %(speaker Zoe%); loading LS229 anyway"), "the log says it travelled anyway")

-- 4. The speaker is already gone: no press can close it, so it loads at once and logs one line.
ok = start(function() scene.box, scene.gone = {}, true end)
check(ok and #loads == 1 and scene.presses == 0, "speaker already gone: loads at once, no press")
check(logged("speaker gone %(speaker gone%); loading LS229 anyway, it stays drawn"), "the log says it stays drawn")
frames(0.1)

-- 5. The next line comes up in the quiet second: pressed too, the load waits for it.
ok, t0 = start(function() scene.box, scene.closeAfter = {}, 2 end)
frames(0.5)
check(#loads == 0 and scene.box == nil, "first line closed, still waiting")
scene.box, scene.closeAfter, scene.presses = {}, 3, 0
frames(15)
check(#loads == 1 and scene.presses == 3, "the next line is pressed through before the load")
check(spaces == 0, "no Space in any case")

os.remove(os.getenv("TEMP") .. "\\travel_test_spots.txt")
print(failures == 0 and "all passed" or (failures .. " failure(s)"))
os.exit(failures == 0 and 0 or 1)
