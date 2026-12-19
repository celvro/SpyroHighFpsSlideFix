-- Puts a Spyro 3 egg back as if never taken, in the live board and the save: docs/findings/s3-reports-2026-11.md.
-- A quest target already broken in the world only comes back from a restart into the level after `save`.
local UEHelpers = require("UEHelpers")

local eggreset = {}

local FIELD_STATE = 3      -- ETargetField::CurrentState
local FIELD_NEXT = 7       -- ETargetField::NextState
local FIELD_EGGS = 4       -- ETargetField::Eggs (on the game board)
local EGG_ITEM = 29        -- EInventoryType::EIT_S3Egg
local SLOT_BOARD_BASE = 197121

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

-- The level's quest actor that counts this egg in its TotalEggs: a level has one per quest (Icy Peak: IceSkate,
-- ThiefRace...), and the first one found may not own it. Falls back to the first.
local function questFor(egg)
    local first = nil
    for _, q in ipairs(FindAllOf("QuestLevelActor") or {}) do
        if valid(q) then
            first = first or q
            local owns = false
            pcall(function()
                q.TotalEggs:ForEach(function(_, e) if e:get():ToString():lower() == egg:lower() then owns = true end end)
            end)
            if owns then return q end
        end
    end
    return first
end

local function context(pawn, egg)
    local gs = UEHelpers.GetGameplayStatics():GetGameState(pawn)
    local s, g, l = {}, {}, {}
    gs["get slot index"](gs, s)
    gs["get game index"](gs, g)
    gs["get current level name"](gs, l)
    local saveComp = FindFirstOf("FalconGameSaveComponent")
    if not valid(saveComp) then error("no FalconGameSaveComponent") end
    local level = questFor(egg)
    if not valid(level) then error("no QuestLevelActor in this level (not a Spyro 3 quest level?)") end
    return {
        gs = gs, slot = s["slot index"], game = g["the game index"],
        levelPath = l["level name"]:ToString(),
        save = saveComp:GetFalconSaveGameObject(),
        quest = level,
        boardName = level.Script:GetFName():ToString(), -- e.g. LS301_SunriseSpringHome
        recordName = level:GetFName():ToString(),       -- e.g. Main
    }
end

-- The saved name table: name -> index (case-insensitive, as FNames are).
local function nameTable(q)
    local idx = {}
    q.names.m_names.m_names:ForEach(function(i, s)
        local n = s:get():ToString():lower()
        if idx[n] == nil then idx[n] = i - 1 end
    end)
    return idx
end

local function slotBoard(q, idx, name, valPart)
    local want = idx[name:lower()]
    if want == nil then return nil end
    local found = nil
    q.Boards:ForEach(function(k, v)
        local kk = k:get()
        if kk.namePart == want and kk.valPart == valPart then found = v:get().keyValues end
    end)
    return found
end

-- Sets <key>#field to <value> in a saved board, where the entry exists and the value is a known name.
local function setSaved(kv, idx, key, field, value, notes, label)
    if not kv then return end
    local k, v = idx[key:lower()], idx[value:lower()]
    if k == nil then return end
    if v == nil then
        notes[#notes + 1] = string.format("%s: '%s' is not in the save's name table, saved %s#%d left", label, value, key, field)
        return
    end
    local changed = false
    kv:ForEach(function(a, b)
        local ka = a:get()
        if ka.namePart == k and ka.valPart == field then
            local vb = b:get()
            if vb.namePart ~= v then vb.namePart = v; changed = true end
        end
    end)
    if changed then notes[#notes + 1] = string.format("%s: saved %s#%d = %s", label, key, field, value) end
end

local function liveSet(c, key, field, value, notes)
    if not c.quest:IsActive() then return end
    c.quest:SetBoardValue(FName(string.format("%s_%d", key, field - 1)), FName(value))
    notes[#notes + 1] = string.format("board %s#%d = %s", key, field, value)
end

local function liveGet(c, key, field)
    if not c.quest:IsActive() then return "(script not running)" end
    return c.quest:GetBoardValueWithField(FName(key), field):ToString()
end

-- UE4SS hands back the record's inner saveDataList array directly.
local function levelRecords(c)
    local found = nil
    c.save.saveDataMapArray[c.game * 3 + c.slot + 1].levelObjectMap:ForEach(function(k, v)
        if k:get():ToString() == c.levelPath then found = v:get().objectDataMap end
    end)
    return found
end

local function eggItem(records, recordName, egg)
    local item = nil
    if not records then return nil end
    records:ForEach(function(k, v)
        if k:get():ToString() ~= recordName then return end
        local list = v:get().saveDataList
        for i = 1, list:GetArrayNum() do
            local e = list[i]
            local okName, name = pcall(function() return e.itemParamList.saveParams[1].paramName:ToString() end)
            if okName and name == egg and e.itemData.ItemType == EGG_ITEM then item = e end
        end
    end)
    return item
end

local function eggCount(gs)
    local o = {}
    gs["get player inventory item count"](gs, EGG_ITEM, false, o)
    return o["item count"] or 0
end

-- opts: state ("Revealed"), target, targetState ("Idle"), record (a save record to drop), save. Returns what it did.
function eggreset.reset(pawn, egg, opts)
    opts = opts or {}
    local state = opts.state or "Revealed"
    local c = context(pawn, egg)
    local q = c.save.QuestSaveData
    local idx = nameTable(q)
    local valPart = SLOT_BOARD_BASE + c.slot
    local levelBoard = slotBoard(q, idx, c.boardName, valPart)
    local gameBoard = slotBoard(q, idx, "GameBoard", valPart)
    local notes = {}
    notes[#notes + 1] = string.format("%s in %s, Spyro %d slot %d, script %s; %s was %s", egg, c.boardName,
        c.game + 1, c.slot, c.quest:IsActive() and "running" or "NOT running", egg, liveGet(c, egg, FIELD_STATE))

    liveSet(c, egg, FIELD_STATE, state, notes)
    setSaved(levelBoard, idx, egg, FIELD_STATE, state, notes, "level board")

    if gameBoard and idx[egg:lower()] then
        local k = idx[egg:lower()]
        local has = false
        gameBoard:ForEach(function(a) local ka = a:get(); if ka.namePart == k and ka.valPart == FIELD_EGGS then has = true end end)
        if has then
            gameBoard:Remove({ namePart = k, valPart = FIELD_EGGS })
            notes[#notes + 1] = "game board: removed " .. egg .. "#4 (collectedegg)"
        end
    end

    local records = levelRecords(c)
    local item = eggItem(records, c.recordName, egg)
    if item then
        if item.itemData.collected then
            item.itemData.collected = false
            local count = eggCount(c.gs)
            if count > 0 then c.gs["set player inventory item count"](c.gs, EGG_ITEM, count - 1, false) end
            notes[#notes + 1] = string.format("%s record: %s not collected; egg count %d -> %d", c.recordName, egg,
                count, eggCount(c.gs))
        end
    else
        notes[#notes + 1] = string.format("no EIT_S3Egg item '%s' in the %s record", egg, c.recordName)
    end

    if opts.target then
        local ts = opts.targetState or "Idle"
        liveSet(c, opts.target, FIELD_STATE, ts, notes)
        liveSet(c, opts.target, FIELD_NEXT, ts, notes)
        setSaved(levelBoard, idx, opts.target, FIELD_STATE, ts, notes, "level board")
        setSaved(levelBoard, idx, opts.target, FIELD_NEXT, ts, notes, "level board")
    end
    if opts.record and records then
        if records:Contains(opts.record) then
            records:Remove(opts.record)
            notes[#notes + 1] = string.format("save record %s removed (whole again from the next load)", opts.record)
        end
    end

    if opts.save then
        -- EPST_Checkpoint and no path: writes the save and the Steam copy, which is the one the game loads.
        local ok, err = pcall(function() FindFirstOf("FalconGameSaveComponent"):SaveGame(1, "") end)
        notes[#notes + 1] = ok and "saved (restart into the level to load it)" or ("save failed: " .. tostring(err))
    end
    notes[#notes + 1] = string.format("%s now %s", egg, liveGet(c, egg, FIELD_STATE))
    return notes
end

return eggreset
