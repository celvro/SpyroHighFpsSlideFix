-- Drives the probe's lib/dialogue.lua against fake text boxes: open() skips closed, hidden and template
-- boxes; advance() presses Enter at most every PRESS_EVERY s, logs each box once when it opens and when it
-- closes, and once, after STUCK_PRESSES presses, says why a box is not closing -- whose reply it hands to
-- (the "callback actor") and whether that speaker is still alive. A box whose speaker a travel streamed out
-- never closes (LS227's speech left drawn in LS229, 2026-12-14, docs/restart-loop.md).
--
--   lua tools\tests\dialogue_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

local logLines, presses = {}, 0
package.preload["lib.log"] = function()
    return function(fmt, ...) logLines[#logLines + 1] = string.format(fmt, ...) end
end
package.preload["lib.realkeys"] = function()
    return { ENTER = 13, start = function() return true end, ready = function() return true end,
             tap = function() presses = presses + 1 return true end }
end

local now = 1000
os.time = function() return now end

local function fname(s) return { ToString = function() return s end } end
local function actor(name, alive)
    return { IsValid = function() return alive end, GetFullName = function() return name end }
end
local nextAddress = 0x100
local function box(t)
    nextAddress = nextAddress + 0x10
    local b = { closed = t.closed or false, ["returned reply"] = t.replied or false,
                ["callback actor"] = t.speaker, dialogText = { ToString = function() return t.text or "Hello" end } }
    local address, name, visible = nextAddress, t.name or "UI_Dialogue_C_0", t.visible ~= false
    function b:IsValid() return true end
    function b:GetFName() return fname(name) end
    function b:IsVisible() return visible end
    function b:GetAddress() return address end
    return b
end

local boxes = {}
FindAllOf = function(class) return class == "UI_Dialogue_C" and boxes or {} end

local dialogue = require("lib.dialogue")

local failures = 0
local function check(cond, what)
    if cond then print("ok   " .. what) else failures = failures + 1 print("FAIL " .. what) end
end
local function count(pattern)
    local n = 0
    for _, l in ipairs(logLines) do if l:find(pattern) then n = n + 1 end end
    return n
end
-- One advance per second of game time, like settle's SKIP_EVERY.
local function run(seconds)
    for _ = 1, seconds do dialogue.advance() now = now + 1 end
end

-- open(): only a drawn, open, real box.
boxes = { box({ name = "Default__UI_Dialogue_C" }), box({ closed = true }), box({ visible = false }) }
check(dialogue.open() == nil, "open() skips the template, a closed box and a hidden one")
local live = box({ speaker = actor("Spyro_IGC_Dialogue_C /LS213/x", true), text = "Welcome   to\nZephyr" })
boxes[#boxes + 1] = live
check(dialogue.open() == live, "open() finds the drawn box")

-- describe(): the speaker, the reply and the text, whitespace folded.
check(dialogue.describe(live) == 'speaker Spyro_IGC_Dialogue_C /LS213/x, reply returned false, text "Welcome to Zephyr"',
    "describe() names a live speaker: " .. dialogue.describe(live))
local orphan = box({ speaker = actor("gone", false), replied = true, text = "Spyro, we want to help you fight Ripto!" })
check(dialogue.describe(orphan):find("^speaker gone, reply returned true"), "describe() says a speaker is gone")
check(dialogue.describe(box({})):find("^speaker gone"), "describe() with no speaker at all")

-- advance(): presses every 2 s, the "still up" line once, at the 4th press.
boxes = { orphan }
run(20)
check(presses == 10, "Enter every PRESS_EVERY (2 s) s: " .. presses .. " presses in 20 s")
check(count("text box open; pressing Enter") == 1, "the box is logged once when it opens")
check(count("still up after 4 presses: speaker gone, reply returned true") == 1,
    "a box still up after 4 presses is logged once, with its speaker gone")
boxes = {}
run(1)
check(count("text box closed after 10 press%(es%)") == 1, "the box is logged when it goes")

-- up(): the question list first (it takes the key), else the text box.
local questions = {}
FindAllOf = function(class)
    if class == "UI_DialogueQuestions_C" then return questions end
    return class == "UI_Dialogue_C" and boxes or {}
end
local q = box({ name = "UI_DialogueQuestions_C_0" })
q["question shown"] = true
questions, boxes = { q }, { live }
local up, kind = dialogue.up()
check(up == q and kind == "question", "up() prefers the question list")
q["returned reply"] = true
up, kind = dialogue.up()
check(up == live and kind == "text box", "up() falls back to the text box once the question is answered")
boxes, questions = {}, {}
check(dialogue.up() == nil, "up() is nil with nothing up")

-- speakerGone(): only a box whose speaker can be read and is not alive.
check(dialogue.speakerGone(live) == false, "speakerGone() false for a live speaker")
check(dialogue.speakerGone(orphan) == true, "speakerGone() true for a dead speaker")
check(dialogue.speakerGone(box({})) == true, "speakerGone() true for no speaker at all")
local unreadable = box({})
setmetatable(unreadable, { __index = function(_, k) if k == "callback actor" then error("no such property") end end })
unreadable["callback actor"] = nil
check(dialogue.speakerGone(unreadable) == false, "speakerGone() false when the speaker can't be read")

-- advance(every): a faster pace for the travel's close (every 1 s).
logLines, presses = {}, 0
boxes = { box({ speaker = actor("x", true) }) }
run(10)
local slow = presses
presses = 0
boxes = { box({ speaker = actor("y", true) }) }
for _ = 1, 10 do dialogue.advance(1) now = now + 1 end
check(slow == 5 and presses == 10, string.format("advance() every 2 s by default (%d in 10 s), every 1 s when asked (%d)", slow, presses))
local stuckAt = nil
for _, l in ipairs(logLines) do
    if l:find('still up after %d+ presses: speaker y') then stuckAt = l:match("after (%d+) presses") end
end
check(stuckAt == "8", "at 1 s a box is called stuck after 8 presses, not 4 (LS227's speech closes on its 4th): "
    .. tostring(stuckAt))
boxes = {}
run(1)

-- A box that closes before the 4th press says nothing about being stuck.
logLines = {}
boxes = { live }
run(4)
boxes = {}
run(1)
check(count("still up") == 0 and count("closed after 2 press") == 1, "a box that closes in time is not called stuck")

print(failures == 0 and "all passed" or (failures .. " failure(s)"))
os.exit(failures == 0 and 0 or 1)
