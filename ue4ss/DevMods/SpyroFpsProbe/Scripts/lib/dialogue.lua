-- Presses Continue on a text box with a posted Enter (UI_Confirm only; Space is also Jump): docs/probe.md, docs/restart-loop.md.
-- Never call a widget's functions from Lua: the game thread hangs when the box creates something.
local log = require("lib.log")
local realkeys = require("lib.realkeys")

local dialogue = {}

local PRESS_EVERY = 2 -- seconds (os.time, whole seconds) between presses
local STUCK_PRESSES = 4 -- presses into one box, at PRESS_EVERY, before the log says why it may not be closing
local QUESTIONS = "UI_DialogueQuestions_C"

local lastPress = nil -- os.time() of the last press
local current = nil   -- { address, kind, presses } of the box or question being pressed through

local function drawn(box, extra)
    local ok, yes = pcall(function()
        if not box:IsValid() or box:GetFName():ToString():match("^Default__") then return false end
        if box.closed == true then return false end
        if extra and not extra(box) then return false end
        return box:IsVisible() == true
    end)
    return ok and yes
end

function dialogue.open()
    for _, box in ipairs(FindAllOf("UI_Dialogue_C") or {}) do
        if drawn(box) then return box end
    end
    return nil
end

function dialogue.question()
    for _, box in ipairs(FindAllOf(QUESTIONS) or {}) do
        if drawn(box, function(b) return b["returned reply"] ~= true and b["question shown"] == true end) then
            return box
        end
    end
    return nil
end

-- Whatever is up and takes the key: the list of answers first, else the text box. The widget and its kind
-- ("question" or "text box"), or nil.
function dialogue.up()
    local box = dialogue.question()
    if box then return box, "question" end
    box = dialogue.open()
    if box then return box, "text box" end
    return nil
end

-- True when nothing will ever close this box. False when it can't be read.
function dialogue.speakerGone(box)
    local ok, gone = pcall(function()
        local actor = box["callback actor"]
        return not (actor and actor:IsValid())
    end)
    return ok and gone == true
end

function dialogue.describe(box)
    local speaker, replied, text = "none", "?", "?"
    pcall(function()
        local actor = box["callback actor"]
        if actor and actor:IsValid() then speaker = actor:GetFullName() else speaker = "gone" end
    end)
    pcall(function() replied = tostring(box["returned reply"]) end)
    pcall(function() text = box.dialogText:ToString():gsub("%s+", " "):sub(1, 80) end)
    return string.format('speaker %s, reply returned %s, text "%s"', speaker, replied, text)
end

-- False while the key helper is still starting.
function dialogue.press()
    if not realkeys.start() or not realkeys.ready() then return false end
    return realkeys.tap(realkeys.ENTER)
end

-- Presses at most every `every` s. Returns true while a text box or a question is on screen.
function dialogue.advance(every)
    local box, kind = dialogue.up()
    if not box then
        if current then
            log("dialogue: %s closed after %d press(es)", current.kind, current.presses)
            current = nil
        end
        return false
    end
    local address = box:GetAddress()
    if not current or current.address ~= address then
        if current then log("dialogue: %s closed after %d press(es)", current.kind, current.presses) end
        current = { address = address, kind = kind, presses = 0 }
        log("dialogue: %s open; pressing Enter", kind)
    end
    local now = os.time()
    if lastPress and now - lastPress < (every or PRESS_EVERY) then return true end
    if dialogue.press() then
        lastPress = now
        current.presses = current.presses + 1
        if current.presses == math.ceil(STUCK_PRESSES * PRESS_EVERY / (every or PRESS_EVERY)) then
            log("dialogue: %s still up after %d presses: %s", current.kind, current.presses, dialogue.describe(box))
        end
    end
    return true
end

return dialogue
