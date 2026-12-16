-- Whether an in-game cinematic (conversation, save fairy, cutscene) is running, and pressing through it as a player does.
-- Never end one from outside: that skips what it was about to start and can lose the player's input.
local dialogue = require("lib.dialogue")
local log = require("lib.log")

local igc = {}

-- Kept actors can be freed by a streamed-out sublevel: check alive() before every touch, pcall does not catch it.
local CACHE_SECONDS = 5
local found = nil      -- { { object = actor, kind = "igc"|"dragon"|"movie" }, ... }
local foundFor = nil
local foundAt = 0
local droppedNoted = false -- the "actors were freed under the list" line, once per sweep

local quiet = false -- whether "a cutscene is running" has already been said for this level
local lastSummary = nil -- what the last sweep found, so an unchanged one is not logged again
local SKIP_KEY = "Gamepad_FaceButton_Top"
local SKIP_AGAIN = 2.0 -- seconds between presses on a cutscene that is still playing
local skipName = {}    -- class address -> the event name, or false when the class has none
local skippedAt = {}   -- actor address -> os.clock() of the last press
local skipKey = nil

-- Only the class chain tells: reading a property an actor lacks does not come back nil in this UE4SS build.
local isBase = {}      -- class address -> { name = class name, answer = kind or false }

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
                log("igc: %d cinematic(s) were freed since the sweep (dropped, not asked)", dropped)
            end
        end
        return found
    end
    local list = {}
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
        local summary = string.format("%d cinematic(s) in %s out of %d actors: %s", #list,
            tostring(level), #actors, #parts > 0 and table.concat(parts, ", ") or "none")
        if summary ~= lastSummary then
            lastSummary = summary
            log("igc: %s", summary)
        end
    end
    return list
end

function igc.active(level)
    for _, entry in ipairs(instances(level)) do
        if isActive(entry) then return true end
    end
    return false
end

function igc.forget()
    found, foundFor, foundAt, quiet, lastSummary, droppedNoted = nil, nil, 0, false, nil, false
    skippedAt = {}
    isBase, skipName = {}, {} -- both keyed on class addresses, which the next level's classes may reuse
end

-- Calls the actor's SkipCutscene input event; the <n> in its name differs per class.
-- Only while the cutscene runs: Spyro_IGC_Sequence and the movies do not check it themselves.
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

-- Returns 1 while a text box or a cutscene is up, else 0.
function igc.close(pc, pawn, level)
    if dialogue.advance() then return 1 end
    local running, pressed = false, false
    local saying = nil
    for _, entry in ipairs(instances(level)) do
        if isActive(entry) then
            running = true
            if not quiet then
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
