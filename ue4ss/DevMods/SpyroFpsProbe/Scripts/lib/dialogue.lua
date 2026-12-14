-- Pressing Continue on an NPC's text box, the way a player does, so a conversation plays out exactly as
-- it would by hand: the text finishes, the next line comes up, a question takes the answer the game
-- puts the focus on, and whatever the conversation starts (a minigame, a flight) starts by itself.
--
-- The press is a real key: Enter, posted to the game window by the key helper (lib/realkeys.lua,
-- KeyPipe.ps1 in this mod's folder). Enter is UI_Confirm and nothing else
-- (DefaultInput.ini); Space is UI_Confirm too but also Jump, so a Space landing just after a box closed
-- would make Spyro jump. The key goes through Slate to whichever widget has the focus, exactly like a
-- keyboard: the text box (UI_Dialogue_C) and the answer list (UI_DialogueQuestions_C) both take
-- UI_Confirm in their own key handlers, and the game focuses a question's default answer when it pops
-- ("Stay here" on a balloonist, rather than being flown to another level in the middle of a stop).
--
-- Nothing on the widgets is called from Lua. Until 2026-11-18 this pressed by calling the box's
-- OnMouseButtonDownFromGameInstance (and, for a question, its "handle key down" / "return reply"). That
-- froze the game for good once the call worked (it had been failing on a missing out-param): the game
-- thread spun in engine code under UE4SS's new-object dispatch, which runs the mods' NotifyOnNewObject
-- Lua callbacks in the middle of the Lua call that made the box create something. The posted Enter
-- closed the same box and sent Sergeant Tub off his cannon (docs/probe.md).
--
-- The key needs no focus. Presses are PRESS_EVERY apart, the pace of a player reading along.
--
-- Enter only ever hands the box's reply to its speaker (the "callback actor", an IGC actor), and the
-- speaker closes the box. A box whose speaker is gone never closes: a travel (BP_LoadIntoLevel) made in
-- the middle of a conversation streams the speaker out with its level, while the box lives in the HUD,
-- which a travel inside one game keeps, so it stays drawn in the next level until another conversation
-- replaces it (LS227's pre-fight speech in LS229, 2026-12-14, docs/restart-loop.md). So a travel presses a
-- conversation through before it loads (tools/quicksave.lua), and settle gives up at once on a box whose
-- speaker is gone (dialogue.speakerGone; lib/cmd.lua). STUCK_PRESSES presses into one box at PRESS_EVERY
-- (scaled to the pace asked for: 8 at the travel's 1 s, where LS227's speech closes on its 4th), the log
-- says what it is and whether its speaker is still there.
--
--   "dialogue" lines  each text box or question pressed through, and how many presses it took; a box
--                     still up after STUCK_PRESSES presses, with its speaker and text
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

-- The text box on screen, if there is one.
function dialogue.open()
    for _, box in ipairs(FindAllOf("UI_Dialogue_C") or {}) do
        if drawn(box) then return box end
    end
    return nil
end

-- The list of answers, if one is up and waiting to be answered.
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

-- True when the box's speaker (its "callback actor", whom Enter hands the reply to and who closes the box)
-- is no longer a live object: nothing will ever close that box. False when it can't be read.
function dialogue.speakerGone(box)
    local ok, gone = pcall(function()
        local actor = box["callback actor"]
        return not (actor and actor:IsValid())
    end)
    return ok and gone == true
end

-- What a box is, for the log: whether its speaker is still alive (and which it is), whether its reply has
-- gone out, and the start of its text. Reads properties only; the box is one FindAllOf just returned.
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

-- Presses Enter once (see the top of the file). False while the key helper is still starting.
function dialogue.press()
    if not realkeys.start() or not realkeys.ready() then return false end
    return realkeys.tap(realkeys.ENTER)
end

-- Presses Continue on whatever is up, at most every `every` seconds (default PRESS_EVERY; whole seconds,
-- os.time). Returns true while a text box or a question is on screen.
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
