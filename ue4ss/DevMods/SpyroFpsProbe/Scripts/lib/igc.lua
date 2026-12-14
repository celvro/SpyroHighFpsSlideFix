-- Knowing when an in-game cinematic is running, which is what a conversation with an NPC is, what a save
-- fairy is and what a cutscene is, and moving it along the way a player does.
--
-- Talking to an NPC plays an in-game cinematic, and while it runs the game has the camera and the input.
-- A scripted tour must not teleport out of one (it keeps hold of him wherever he lands, so the next stop
-- is lost too) and must not end on one (the game sits in a text box for as long as nobody is watching).
-- So the tour waits for it, pressing Continue on its text box (lib/dialogue.lua), or the skip button on
-- a cutscene, until it closes by itself. Nothing here ends a cinematic from outside or touches input or
-- the HUD: see igc.close.
--
-- Finding the running one: FindAllOf matches a class name exactly, and no instance is ever a plain
-- Spyro_IGC_Base_C: every one is of the level's own subclass (LS321 has BP_LS321_IGCBoxing_C), and a
-- save fairy is a Spyro_IGC_SavePoint0_C. Listing the names would only ever cover the levels already
-- looked at, so each actor's class chain is walked for Spyro_IGC_Base_C instead (and Collectable_Dragon_C,
-- Spyro 1's dragon statues). CurrentlyActiveIGC (CutsceneActive for a dragon) says whether it is running.
--
--   "igc" lines  what cinematics a level has, each skip pressed, and a cutscene being waited out
local dialogue = require("lib.dialogue")
local log = require("lib.log")

local igc = {}

-- The sweep is a walk of every actor in the level (~1400 of them), so the objects are kept rather than
-- swept for every question. But not for the whole level: a minigame streams its own sublevel in while
-- the level stays the same, and the cinematic that starts it is not in a list swept before it existed.
-- So the list goes stale after CACHE_SECONDS and is swept again -- at most once a stop, which is about
-- ten milliseconds of the eight seconds a stop takes.
--
-- **Every actor taken out of the list is checked with IsValid again before it is touched.** Keeping
-- actors for seconds means keeping them across their own destruction: a sublevel streams out (a teleport
-- to the far side of a level is enough) and the cinematics in it are freed, while this list still holds
-- Lua wrappers around the pointers. Asking a freed one anything is an access violation inside UE4SS, not
-- a Lua error, so `pcall` does not catch it and the game goes down -- which is what cost the world tour
-- every unattended run until 2026-11-04 (docs/findings, docs/probe.md "World tour"). UE4SS's `IsValid`
-- is a real liveness test (the pointer is non-null, it is in the map of objects Lua has wrapped, which
-- UE4SS's own delete listener erases from, and the object is not unreachable), and it never dereferences
-- the pointer, so it is safe to ask about a wrapper that has gone dead.
local CACHE_SECONDS = 5
local found = nil      -- { { object = actor, kind = "igc"|"dragon"|"movie" }, ... }
local foundFor = nil
local foundAt = 0
local droppedNoted = false -- the "actors were freed under the list" line, once per sweep

local quiet = false -- whether "a cutscene is running" has already been said for this level
local lastSummary = nil -- what the last sweep found, so an unchanged one is not logged again
-- The skip button (pressSkip, below).
local SKIP_KEY = "Gamepad_FaceButton_Top"
local SKIP_AGAIN = 2.0 -- seconds between presses on a cutscene that is still playing
local skipName = {}    -- class address -> the event name, or false when the class has none
local skippedAt = {}   -- actor address -> os.clock() of the last press
local skipKey = nil

-- What kind of cinematic a class is: "igc" for Spyro_IGC_Base_C and everything under it, "dragon" for a
-- Spyro 1 dragon statue (Collectable_Dragon_C, which runs its own release cutscene), false otherwise.
-- Reading a property off an actor that does not have one does NOT come back nil in this UE4SS build
-- (every actor in LS321 answered SkipCheck), so the class chain is the only honest test. Answers are
-- cached per class, not per actor: keyed on the class's address, with its name kept beside the answer and
-- compared on every hit, because a level's Blueprint classes are freed when it streams out and another
-- class can be given the same address. A cache keyed on the address alone handed such a class the old
-- answer, which is how a plain Actor (LS204's HockeySetup_Blueprint_C) came to be asked CurrentlyActiveIGC
-- and read as a cinematic that never ended (2026-12-13). igc.forget empties it.
local isBase = {}      -- class address -> { name = class name, answer = kind or false }

-- Is this wrapper still backed by a live object? Asked before every single call on an actor that was
-- found earlier, because a freed one takes the game down rather than raising a Lua error (see above).
local function alive(object)
    if not object then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    return ok and valid == true
end

local function derivesFromBase(object)
    if not alive(object) then return false end
    local class
    if not pcall(function() class = object:GetClass() end) or not alive(class) then return false end
    local key, className
    if not pcall(function() key = class:GetAddress(); className = class:GetFName():ToString() end) then return false end
    local known = isBase[key]
    if known and known.name == className then return known.answer end
    -- The class chain alone decides. (A rule that also counted any class whose own name contains "IGC",
    -- kept from before the chain walk was trusted, is gone: GetSuperStruct works in this build, and the
    -- rule took in classes such as IGC_Selector_C, which are not cinematics.)
    local answer, at = false, class
    for _ = 1, 16 do
        if not alive(at) then break end
        local name
        if not pcall(function() name = at:GetFName():ToString() end) then break end
        if name == "Collectable_Dragon_C" then answer = "dragon"; break end
        if name == "SP3_CinematicsActor" or name == "BP_SP3_CinematicActor_C" then answer = "movie"; break end
        if name == "Spyro_IGC_Base_C" then answer = "igc"; break end
        local super
        if not pcall(function() super = at:GetSuperStruct() end) then break end
        if not super or not super:IsValid() then break end
        at = super
    end
    isBase[key] = { name = className, answer = answer }
    return answer
end

-- Is this cinematic running? The kind was worked out when the actor was found (the class chain cannot
-- change under it), so the only call per frame per actor is the one property read -- and the liveness
-- check in front of it, which is what keeps that read off a freed actor.
local function isActive(entry)
    local object = entry.object
    if not alive(object) then return false end
    local kind = entry.kind
    local ok, value = pcall(function()
        if kind == "dragon" then return object.CutsceneActive end
        if kind == "movie" then return object.Started == true and object.Finished ~= true end
        return object.CurrentlyActiveIGC
    end)
    return ok and value == true
end

-- Every actor that is a Spyro_IGC_Base subclass, whatever its own class is called. Entries whose actor
-- has been freed since the sweep are dropped on the way out, so a list that went stale costs one
-- IsValid each and nothing worse.
local function instances(level)
    if found and foundFor == level and os.clock() - foundAt < CACHE_SECONDS then
        local live, dropped = {}, 0
        for _, entry in ipairs(found) do
            if alive(entry.object) then live[#live + 1] = entry else dropped = dropped + 1 end
        end
        if dropped > 0 then
            found = live
            if not droppedNoted then
                droppedNoted = true
                -- Worth a line: it is the thing that used to take the game down, and it says the level
                -- streamed something out under the tour.
                log("igc: %d cinematic(s) were freed since the sweep (dropped, not asked)", dropped)
            end
        end
        return found
    end
    local list = {}
    -- A new level: the classes behind the old answers may be gone (and their addresses reused).
    if foundFor ~= level then isBase, skipName = {}, {} end
    local ok, actors = pcall(FindAllOf, "Actor")
    if ok and actors then
        for _, actor in ipairs(actors) do
            local kind = alive(actor) and derivesFromBase(actor)
            if kind then
                list[#list + 1] = { object = actor, kind = kind }
            end
        end
        if foundFor ~= level then quiet = false end
        found, foundFor, foundAt, droppedNoted = list, level, os.clock(), false
        local kinds, order = {}, {}
        for _, entry in ipairs(list) do
            local name = "?"
            pcall(function() name = entry.object:GetClass():GetFName():ToString() end)
            if not kinds[name] then kinds[name] = 0; order[#order + 1] = name end
            kinds[name] = kinds[name] + 1
        end
        local parts = {}
        for _, name in ipairs(order) do parts[#parts + 1] = string.format("%s x%d", name, kinds[name]) end
        -- Swept again every few seconds, so only say so when what is there has changed: a minigame
        -- streaming in is worth a line, the same three actors every stop is not.
        local summary = string.format("%d cinematic(s) in %s out of %d actors: %s", #list,
            tostring(level), #actors, #parts > 0 and table.concat(parts, ", ") or "none")
        if summary ~= lastSummary then
            lastSummary = summary
            log("igc: %s", summary)
        end
    end
    return list
end

-- Whether a cinematic is running right now: a conversation holds the camera and the input, and it keeps
-- holding them through a teleport, so the next stop is lost too. Cheap after the first call in a level.
function igc.active(level)
    for _, entry in ipairs(instances(level)) do
        if isActive(entry) then return true end
    end
    return false
end

-- The level has changed (or is about to), so the actors kept above are gone.
function igc.forget()
    found, foundFor, foundAt, quiet, lastSummary, droppedNoted = nil, nil, 0, false, nil, false
    skippedAt = {}
    isBase, skipName = {}, {} -- both keyed on class addresses, which the next level's classes may reuse
end

-- The skip button. A cutscene that can be skipped binds the SkipCutscene input action (DefaultInput.ini:
-- Gamepad_FaceButton_Top, SpaceBar, LeftMouseButton) as an event on its own actor, which the engine
-- calls on the press while the cutscene has input enabled:
--
--   Spyro_IGC_Sequence (every level's sequence cutscenes): DisableInput, then FadeOutControl to its end.
--                      No check of its own that it is playing, so it is only pressed while
--                      CurrentlyActiveIGC says so.
--   Collectable_Dragon (Spyro 1's dragons): checks CutsceneActive, "Bypass Available" and DontSkipIGC
--                      itself, then stops its level sequence. Bypass only becomes available a moment in,
--                      so it is pressed again every SKIP_AGAIN seconds while it plays.
--   BP_SP3_CinematicActor (Spyro 3's movie cutscenes, native SP3_CinematicsActor): skips when Started
--                      and not Special; it is only pressed between Started and Finished, because the skip
--                      also ends its mission and must not run again after the movie is over.
--
-- The event is InpActEvt_SkipCutscene_K2Node_InputActionEvent_<n>, n differing per class, so the name
-- that works is found once per class. The transporters bind it too, to end a travel "mission"; the tour
-- never rides one, so they are not looked for.
local function pressSkip(object)
    if not alive(object) then return false end
    local address = object:GetAddress()
    if skippedAt[address] and os.clock() - skippedAt[address] < SKIP_AGAIN then return true end
    local classKey = object:GetClass():GetAddress()
    if skipName[classKey] == false then return false end
    skipKey = skipKey or { KeyName = FName(SKIP_KEY) }
    local names = skipName[classKey] and { skipName[classKey] } or {}
    if #names == 0 then
        for n = 0, 3 do names[#names + 1] = "InpActEvt_SkipCutscene_K2Node_InputActionEvent_" .. n end
    end
    for _, name in ipairs(names) do
        local ok = pcall(function() object[name](object, skipKey) end)
        if ok then
            skipName[classKey], skippedAt[address] = name, os.clock()
            local who = "?"
            pcall(function() who = object:GetClass():GetFName():ToString() end)
            log("igc: pressed skip on %s", who)
            return true
        end
    end
    skipName[classKey] = false
    return false
end

-- Moves a running conversation or cutscene along the way a player would: Continue on its text box
-- (lib/dialogue.lua), or the skip button on a cutscene with no text box (pressSkip). Called as often as
-- convenient; the presses are spaced out.
--
-- This used to end conversations from outside: SkipCheck, "Dialogue Complete", then EndIGC, followed by
-- resetting the controller's ignore flags and cinematic mode, and forcing game-only input. That is how
-- input went missing after a drop-in, and ending a conversation from outside skips what it was going to
-- start -- which, next to an NPC who runs a minigame, is the minigame. So it only presses buttons now.
-- Returns 1 while a text box or a cutscene is up, 0 when there is neither.
function igc.close(pc, pawn, level)
    if dialogue.advance() then return 1 end
    local running, pressed = false, false
    local saying = nil
    for _, entry in ipairs(instances(level)) do
        if isActive(entry) then
            running = true
            if not quiet then
                -- Which actors say they are running, for the line below. Only collected while that
                -- line is still to be logged, so the normal case costs nothing.
                saying = saying or {}
                local name = "?"
                pcall(function() name = entry.object:GetClass():GetFName():ToString() end)
                saying[name] = (saying[name] or 0) + 1
            end
            local ok, did = pcall(pressSkip, entry.object)
            pressed = pressed or (ok and did)
        end
    end
    if running and not pressed and not quiet then
        -- Running, with no text box and nothing that takes the skip button. Either it really does end
        -- on its own, or one of these actors is answering CurrentlyActiveIGC when it has no such
        -- property -- which it cannot be told apart from the real thing without knowing which actor it
        -- is, so the class is named here.
        quiet = true
        local who = {}
        for name, count in pairs(saying or {}) do who[#who + 1] = string.format("%s x%d", name, count) end
        table.sort(who)
        log("igc: a cinematic is running that has no skip and no text box, said by %s; "
            .. "waiting for it to end by itself", #who > 0 and table.concat(who, ", ") or "nothing")
    end
    return running and 1 or 0
end

return igc
