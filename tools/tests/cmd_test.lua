-- Drives the probe's command channel (lib/cmd.lua) against stubbed modules: cmd.txt parsing (ids, a
-- BOM, comments, several lines), unknown verbs, `key` pressing recorded key binds, commands that wait
-- for Spyro (and give up), the started -> done commands (travel, replay, replay-record), trigger files
-- written without a BOM, and eval.
--
--   lua tools\tests\cmd_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

local tmp = os.getenv("TEMP") .. "\\cmdtest"
os.execute('mkdir "' .. tmp .. '" 2>nul')
os.execute('del /q "' .. tmp .. '\\*" 2>nul')

local now = 0
os.clock = function() return now end

local world = {
    pawn = true, level = "LS102", travelling = false, travelTo = nil,
    replayRunning = false, recording = false, saved = nil, playRequests = {},
}

-- ---------------------------------------------------------------- stubs

local function valid(t) t.IsValid = function() return true end return t end
local cmcStub = valid({ Velocity = nil })
local pawnStub = valid({ CharacterMovement = cmcStub, Name = "spyro" })
pawnStub.K2_GetActorRotation = function() return { Pitch = 0, Yaw = 90, Roll = 0 } end
pawnStub.K2_TeleportTo = function(_, loc, rot) world.teleported = { loc = loc, rot = rot } return true end
local pcStub = valid({})
setmetatable(pcStub, { __index = function(_, k)
    if k == "Pawn" then return world.pawn and pawnStub or { IsValid = function() return false end } end
end })

package.preload["UEHelpers"] = function()
    return { GetPlayerController = function() return pcStub end }
end
package.preload["lib.log"] = function()
    return function(fmt, ...) if os.getenv("CMDTEST_VERBOSE") then print("[log] " .. string.format(fmt, ...)) end end
end
package.preload["lib.paths"] = function() return { modDir = tmp, stamp = "test" } end
package.preload["lib.levels"] = function()
    return { current = function() return world.level, { X = 1000, Y = 2000 } end, pending = function() return 0 end }
end
-- settle's view of the game: the game state (nil = unreadable), igc's cinematic, a text box; and the keys
-- it pressed.
local scene = { state = 3, cinematic = false, box = false, orphan = false, spaces = 0, enters = 0 }
package.preload["lib.gamestate"] = function()
    return { IN_PLAY = 3, CUTSCENE = 5, current = function() return scene.state end }
end
package.preload["lib.igc"] = function() return { active = function() return scene.cinematic end } end
package.preload["lib.dialogue"] = function()
    return { open = function() return scene.box end, advance = function() scene.enters = scene.enters + 1 end,
             speakerGone = function() return scene.orphan end,
             describe = function() return 'speaker gone, reply returned true, text "Spyro, we want"' end }
end
package.preload["lib.realkeys"] = function()
    return { SPACE = 32, start = function() end, ready = function() return true end,
             tap = function() scene.spaces = scene.spaces + 1 end }
end
package.preload["lib.resume"] = function() return { busy = function() return false end } end
package.preload["tools.quicksave"] = function()
    return {
        travel = function(_, level) world.travelling, world.travelTo = true, level return true end,
        travelling = function() return world.travelling end,
        request = function(kind) world.quicksave = kind end,
        reloadLevel = function(_, onDone) world.reloadDone = onDone return true end,
    }
end
package.preload["lib.gameswap"] = function()
    return { running = function() return false end, begin = function(g) world.swap = g end,
             finished = function() local r = world.swapResult world.swapResult = nil return r end }
end
local finishListeners = {}
local playListeners = {}
package.preload["tools.replay"] = function()
    return {
        running = function() return world.replayRunning end,
        recording = function() return world.recording end,
        lastSaved = function() return world.saved end,
        takes = function() return { { id = "LS102_b" }, { id = "LS102_a" } } end,
        requestPlay = function(id) world.playRequests[#world.playRequests + 1] = id or "newest" end,
        requestReset = function() world.resetRequested = true end,
        requestReplay = function() world.endPressed = true end,
        requestRecord = function() world.recordToggled = true end,
        onFinish = function(fn) finishListeners[#finishListeners + 1] = fn end,
        onPlay = function(fn) playListeners[#playListeners + 1] = fn end,
    }
end
local function finishReplay(summary)
    for _, fn in ipairs(finishListeners) do fn(summary) end
end
local function playReplay(info)
    for _, fn in ipairs(playListeners) do fn(info) end
end

Key = { F5 = 116, END = 35, O = 79 }
ModifierKey = { CONTROL = 162 }
local realBinds = {}
RegisterKeyBind = function(key, a, b) realBinds[#realBinds + 1] = key end

local cmd = require("lib.cmd")
local state = require("lib.state")
state.fpsCap = 30
local capsSet = {}
-- Like main.lua's: state.fpsCap changes only once the queued game-thread call runs (next frames()).
local queuedCap = nil
local function setFpsCap(cap) capsSet[#capsSet + 1] = cap queuedCap = cap end

-- Bound after cmd loads, the way main.lua does it.
local pressed = {}
RegisterKeyBind(Key.F5, function() pressed[#pressed + 1] = "F5" end)
RegisterKeyBind(Key.END, function() pressed[#pressed + 1] = "END" end)
RegisterKeyBind(Key.O, { ModifierKey.CONTROL }, function() pressed[#pressed + 1] = "CTRL+O" end)

-- ---------------------------------------------------------------- helpers

local failures = 0
local function check(cond, what)
    if cond then print("ok   " .. what) else failures = failures + 1 print("FAIL " .. what) end
end

local function write(text)
    local f = assert(io.open(tmp .. "\\cmd.txt", "wb"))
    f:write(text)
    f:close()
end

local function frames(n, dt)
    for _ = 1, n or 10 do
        now = now + (dt or 0.1)
        if queuedCap then state.fpsCap, queuedCap = queuedCap, nil end
        cmd.update(setFpsCap)
    end
end

local function results()
    local list = {}
    local f = io.open(tmp .. "\\cmd_result.txt", "r")
    if not f then return list end
    for line in f:lines() do
        local id, status, text = line:match("^([^\t]*)\t([^\t]*)\t(.*)$")
        list[#list + 1] = { id = id, status = status, text = text }
    end
    f:close()
    return list
end

local function resultsFor(id)
    local list = {}
    for _, r in ipairs(results()) do if r.id == id then list[#list + 1] = r end end
    return list
end

local function last(id)
    local list = resultsFor(id)
    return list[#list] or {}
end

local function exists(path)
    local f = io.open(path, "r")
    if f then f:close() return true end
    return false
end

-- ---------------------------------------------------------------- cases

-- Parsing: a BOM on the first line, an id, a comment, a blank line, an id-less line.
write("\239\187\191@a1 ping\n# a comment\n\n   cap 144  \n")
frames(9)
check(#results() == 0, "cmd.txt is not read before POLL_FRAMES frames")
frames(1)
check(not exists(tmp .. "\\cmd.txt") and not exists(tmp .. "\\cmd.taken"), "cmd.txt is taken and the taken copy removed")
check(last("a1").status == "ok" and last("a1").text:match("^pong"), "ping through a BOM answers ok")
check(last("n1").status == "ok" and capsSet[#capsSet] == 144, "an id-less line gets n1 and cap sets 144")
check(#results() == 2, "the comment and the blank line make no result")

write("@u1 frobnicate\n@c1 cap\n")
frames(10)
check(last("u1").status == "error" and last("u1").text:match("unknown command"), "an unknown verb is an error")
check(last("c1").status == "error", "cap without a number is an error")

-- Keys recorded on the way through RegisterKeyBind; the real one still ran.
check(#realBinds == 3, "the real RegisterKeyBind still runs for each bind")
write("@k1 key f5 End\n@k2 key ctrl+o\n@k3 key Q\n@k4 keys\n")
frames(10)
check(last("k1").status == "ok" and pressed[1] == "F5" and pressed[2] == "END", "key F5 End calls both binds in order")
check(last("k2").status == "ok" and pressed[3] == "CTRL+O", "a modifier bind is pressed as CTRL+O")
check(last("k3").status == "error", "a key the probe does not bind is an error")
check(last("k4").text:match("F5") and last("k4").text:match("CONTROL%+O"), "keys lists the binds")

-- A pawn command waits for Spyro, runs when he is back, and gives up after PAWN_WAIT.
world.pawn = false
write("@s1 state\n")
frames(10)
check(#resultsFor("s1") == 0, "state waits while there is no Spyro")
world.pawn = true
frames(1)
check(last("s1").status == "ok" and last("s1").text:match("level=LS102"), "state runs once Spyro is back")
world.pawn = false
write("@s2 teleport 1 2 3\n")
frames(10)
now = now + 121
frames(1)
check(last("s2").status == "error" and last("s2").text:match("no Spyro"), "a pawn command gives up after PAWN_WAIT")
world.pawn = true

write("@t1 teleport 10 20 30 yaw=45 rel\n")
frames(10)
check(last("t1").status == "ok" and world.teleported.loc.X == 1010 and world.teleported.loc.Y == 2020
      and world.teleported.rot.Yaw == 45, "teleport rel adds the level origin and takes yaw=")

-- travel: started, then done when the travel ends in the right level.
write("@v1 travel ls104\n@v2 travel LS201\n")
frames(10)
check(resultsFor("v1")[1].status == "started" and world.travelTo == "LS104", "travel starts the travel")
check(last("v2").status == "error" and last("v2").text:match("swap 2"), "travel to another game says to swap first")
frames(3)
check(#resultsFor("v1") == 1, "travel stays started while travelling")
world.travelling, world.level = false, "LS104"
frames(1)
check(last("v1").status == "done", "travel is done once Spyro is in the level")
world.level = "LS102"

-- replay: started, then done with the finish summary; a run that never starts is an error.
write("@r1 replay take=LS102_a cap=320\n")
frames(10)
check(world.playRequests[1] == "LS102_a" and capsSet[#capsSet] == 320, "replay asks for the take and sets the cap")
check(state.fpsCap == 320, "replay cap= is in state.fpsCap at once, before the queued console command runs")
world.replayRunning = true
frames(20)
check(last("r1").status == "started", "replay stays started while running")
world.replayRunning = false
finishReplay({ id = "LS102_a", cap = 320, reason = "completed", elapsed = 12.5, length = 12, path = "x.csv" })
frames(1)
check(last("r1").status == "done" and last("r1").text:match("trace=x.csv"), "replay is done with the trace path")

write("@r2 replay\n")
frames(10)
check(world.playRequests[2] == "newest", "replay without a take asks for the newest")
frames(60)
check(last("r2").status == "error" and last("r2").text:match("did not start"), "a replay that never starts is an error")

write("@r3 replay take=LS102_zzz\n")
frames(10)
finishReplay({ id = "LS102_zzz", reason = "unknown take", failed = true })
frames(1)
check(last("r3").status == "error" and last("r3").text:match("unknown take"), "an unknown take is an error")

-- replay record=1: the start (replay time 0) and the end go to record_marks.txt; without it nothing does.
local function readMarks()
    local mf = io.open(tmp .. "\\record_marks.txt", "r")
    if not mf then return {} end
    local lines = {}
    for line in mf:lines() do lines[#lines + 1] = line end
    mf:close()
    return lines
end
os.remove(tmp .. "\\record_marks.txt")
write("@m1 replay take=LS102_a cap=320 record=1\n")
frames(10)
world.replayRunning = true
frames(2)
check(#readMarks() == 0, "record=1 marks nothing before the take starts playing")
playReplay({ id = "LS102_a", cap = 320, path = "x.csv" })
local marks = readMarks()
check(#marks == 1 and marks[1] == "start\ttake=LS102_a\tcap=320\ttrace=x.csv", "record=1 marks the start: " .. tostring(marks[1]))
world.replayRunning = false
finishReplay({ id = "LS102_a", cap = 320, reason = "completed", elapsed = 2.5, frames = 800, length = 2, path = "x.csv" })
frames(1)
marks = readMarks()
check(#marks == 2 and marks[2] == "end\ttake=LS102_a\tcap=320\treason=completed\telapsed=2.5000\tframes=800",
    "record=1 marks the end: " .. tostring(marks[2]))
check(last("m1").status == "done" and last("m1").text:match("fps=320%.0"), "the done line gives the run's real fps")
os.remove(tmp .. "\\record_marks.txt")
write("@m2 replay take=LS102_a cap=30\n")
frames(10)
playReplay({ id = "LS102_a", cap = 30, path = "y.csv" })
finishReplay({ id = "LS102_a", cap = 30, reason = "completed", elapsed = 2.5, frames = 75, length = 2, path = "y.csv" })
frames(1)
check(#readMarks() == 0, "a replay without record=1 marks nothing")

-- replay-record stop answers with the saved take.
world.recording = true
write("@w1 replay-record stop\n")
frames(10)
check(world.recordToggled and last("w1").status == "started", "replay-record stop presses Home")
world.recording, world.saved = false, { id = "LS102_c", frames = 300, seconds = 10 }
frames(1)
check(last("w1").status == "done" and last("w1").text:match("take=LS102_c"), "replay-record stop is done with the take id")

-- trigger writes the tool's own file without a BOM.
write("@g1 trigger scansweep game=2 restart\n@g2 trigger evil\n")
frames(10)
local f = io.open(tmp .. "\\scansweep.txt", "rb")
local text = f and f:read("a")
if f then f:close() end
check(last("g1").status == "ok" and text == "game=2 restart", "trigger writes scansweep.txt with its options and no BOM")
check(last("g2").status == "error", "trigger refuses a tool it does not know")

-- eval
write("@e1 eval 1 + 2, pawn.Name\n@e2 eval state.fpsCap = 99\n@e3 eval (\n")
frames(10)
check(last("e1").status == "ok" and last("e1").text == "3, spyro", "eval returns its values")
check(last("e2").status == "ok" and state.fpsCap == 99, "eval runs a statement")
check(last("e3").status == "error", "a syntax error is an error")

-- settle and cutscenes (2026-12-13): Space is Jump, so it is pressed only while the game state says cutscene
-- (5), or on igc's word when the state can't be read; igc alone in state 3 is waited on, without a press, and
-- then ignored after IGC_TRUST (20 s).
local function settleCase(id, setup, seconds, cleared)
    scene.state, scene.cinematic, scene.box, scene.orphan, scene.spaces, scene.enters = 3, false, false, false, 0, 0
    setup()
    write("@" .. id .. " settle quiet=1\n")
    frames(10)
    frames(math.floor(seconds * 10))
    local during = { spaces = scene.spaces, enters = scene.enters, status = last(id).status }
    if cleared then cleared() end
    frames(30)
    return during, last(id)
end
local d, r = settleCase("q1", function() scene.state = 5 end, 4, function() scene.state = 3 end)
check(d.status == "started" and d.spaces >= 3, "settle presses Space while the game state is 5, Spyro loaded (intro movie): " .. d.spaces)
check(r.status == "done", "settle is done once the state is back to 3")
d, r = settleCase("q2", function() scene.cinematic = true end, 10)
check(d.status == "started" and d.spaces == 0, "igc alone in state 3: settle waits and presses no Space: " .. d.spaces)
frames(150)
check(last("q2").status == "done" and scene.spaces == 0, "igc alone in state 3 is ignored after IGC_TRUST, still no Space")
d, r = settleCase("q3", function() scene.state, scene.cinematic = nil, true end, 3, function() scene.cinematic = false end)
check(d.spaces >= 2 and r.status == "done", "with no readable state, igc's cinematic gets Space as before: " .. d.spaces)
d, r = settleCase("q4", function() scene.box = true end, 3, function() scene.box = false end)
check(d.enters >= 2 and d.spaces == 0 and r.status == "done", "a text box gets Enter, never Space")
d, r = settleCase("q5", function() end, 0)
check(r.status == "done" and scene.spaces == 0 and scene.enters == 0, "a quiet level settles with no key pressed")
-- A text box whose speaker is gone (a travel left it up, 2026-12-14) never closes: an error at once, no press.
d = settleCase("q6", function() scene.box, scene.orphan = true, true end, 0)
check(d.status == "error" and d.enters == 0 and d.spaces == 0
    and last("q6").text:match("^text box in LS102 will never close, its speaker is gone: speaker gone"),
    "a box whose speaker is gone fails settle at once, without a press: " .. tostring(last("q6").text))

-- help lists every verb
write("@h1 help\n")
frames(10)
check(last("h1").text:match("replay%-record") and last("h1").text:match("eval"), "help lists the verbs")

os.execute('rmdir /s /q "' .. tmp .. '" 2>nul')
print(failures == 0 and "all passed" or (failures .. " failure(s)"))
os.exit(failures == 0 and 0 or 1)
