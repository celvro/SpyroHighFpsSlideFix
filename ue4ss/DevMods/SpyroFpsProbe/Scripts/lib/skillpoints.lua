-- A level's skill points, taken away while a take is recorded or replayed so they can be earned again, and put back
-- afterwards: docs/findings/replay-world-state.md. skillpoints_held.txt gives them back after a crash or a closed game.
local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local paths = require("lib.paths")
local controller = require("lib.controller")

local skillpoints = {}

local HELD_FILE = paths.modDir .. "\\skillpoints_held.txt"
local ITEM = 36 -- EInventoryType::EIT_SkillPoint
local RETRY = 2 -- seconds between tries to give them back while the game has no state to write to
-- ESkillPoint per level, from SkillPointsTable: 1-14 Spyro 1, 15-30 Spyro 2, 31-50 Spyro 3.
local LEVELS = {
    LS101 = { 1 }, LS102 = { 2 }, LS104 = { 3 }, LS107 = { 4 }, LS112 = { 5 }, LS115 = { 6 }, LS118 = { 7 }, LS120 = { 8 },
    LS124 = { 9 }, LS125 = { 10 }, LS128 = { 11 }, LS127 = { 12 }, LS130 = { 13 }, LS134 = { 14 },
    LS207 = { 15 }, LS204 = { 16 }, LS216 = { 17 }, LS205 = { 18 }, LS203 = { 19 }, LS215 = { 20 }, LS212 = { 21, 22 },
    LS208 = { 23 }, LS219 = { 24, 26 }, LS227 = { 25 }, LS209 = { 27 }, LS228 = { 28 }, LS220 = { 29 }, LS221 = { 30 },
    LS302 = { 31, 32 }, LS304 = { 33, 34 }, LS305 = { 35 }, LS311 = { 36 }, LS312 = { 37 }, LS313 = { 38 }, LS315 = { 39 },
    LS321 = { 40 }, LS320 = { 41 }, LS322 = { 42 }, LS323 = { 43, 44 }, LS324 = { 45 }, LS330 = { 46 }, LS331 = { 47 },
    LS332 = { 48, 49 }, LS333 = { 50 },
}

local held = nil  -- { game, slot, had = { [id] = bool }, earned = { [id] = true } } (earned: in a level left meanwhile)
local due = nil   -- { keepNew, at }: to be given back

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function context(world)
    if not valid(world) then return nil end
    local gs = UEHelpers.GetGameplayStatics():GetGameState(world)
    if not (valid(gs) and valid(gs.skillPointComponent)) then return nil end
    local g, s = {}, {}
    gs["get game index"](gs, g)
    gs["get slot index"](gs, s)
    return { gs = gs, game = g["the game index"], slot = s["slot index"] }
end

local function pointsIn(list)
    for i = 1, list:GetArrayNum() do
        if list[i].itemData.ItemType == ITEM then return list[i].itemParamList.saveParams end
    end
end

-- The game asks the live list; the save file is written from the saved one.
local function lists(c)
    local live = pointsIn(c.gs.PhasmidObjectSave.objectSaveData.saveDataList)
    if not live then error("no skill point list on the game state") end
    local out = { live }
    local record = FindFirstOf("FalconGameSaveComponent"):GetFalconSaveGameObject().saveDataMapArray[c.game * 3 + c.slot + 1]
    record.levelObjectMap:ForEach(function(level, objects)
        if level:get():ToString() ~= "Global" then return end
        objects:get().objectDataMap:ForEach(function(name, data)
            if name:get():ToString():find("^FalconGameState") then out[#out + 1] = pointsIn(data:get().saveDataList) end
        end)
    end)
    return out
end

local function setObtained(c, want)
    for _, points in ipairs(lists(c)) do
        local keep = {}
        for i = 1, points:GetArrayNum() do
            local id = math.floor(points[i].paramValue + 0.5)
            if want[id] == nil then keep[#keep + 1] = id end
        end
        for id, on in pairs(want) do if on then keep[#keep + 1] = id end end
        points:Empty()
        for i, id in ipairs(keep) do points[i] = { paramName = "", paramValue = id } end
    end
end

local function obtained(c, id) return c.gs.skillPointComponent:GetSkillPointObtained(id) == true end

local function names(t, on)
    local out = {}
    for id, v in pairs(t) do if v == on then out[#out + 1] = id end end
    table.sort(out)
    return table.concat(out, " ")
end

local function writeHeld()
    local file = io.open(HELD_FILE, "w")
    if not file then error("could not write " .. HELD_FILE) end
    local keep = {}
    for id, had in pairs(held.had) do keep[id] = had or held.earned[id] end
    file:write(string.format("%d %d %s\n", held.game, held.slot, names(keep, true)))
    file:close()
end

local function giveBack()
    local c = context(controller.get())
    if not c or c.game ~= held.game or c.slot ~= held.slot then return false end
    local want = {}
    for id, had in pairs(held.had) do want[id] = had or (due.keepNew and (held.earned[id] or obtained(c, id))) or false end
    setObtained(c, want)
    os.remove(HELD_FILE)
    log("skill points: put back as they were (earned: %s)", names(want, true) ~= "" and names(want, true) or "none")
    held, due = nil, nil
    return true
end

local failed = false
local function tryGiveBack()
    due.at = os.clock() + RETRY
    local ok, err = pcall(giveBack)
    if not ok and not failed then
        failed = true
        log("skill points: NOT put back yet, still trying (also after a restart): %s", tostring(err))
    end
end

-- What a crash or a closed game left taken away.
local checkedFile = false
local function readHeld()
    if checkedFile then return end
    checkedFile = true
    local file = io.open(HELD_FILE, "r")
    if not file then return end
    local game, slot, ids = (file:read("l") or ""):match("^(%d+) (%d+) ?(.*)$")
    file:close()
    if not game then return end
    held, due = { game = tonumber(game), slot = tonumber(slot), had = {}, earned = {} }, { keepNew = true, at = 0 }
    for id in ids:gmatch("%d+") do held.had[tonumber(id)] = true end
end

function skillpoints.ofLevel(level) return LEVELS[level] end

-- For tools/tests/game/skillpoint_reset.ps1.
function skillpoints.set(world, id, on) setObtained(context(world), { [id] = on }) end

-- Takes the level's skill points away until release(). A take across levels holds each level it enters.
function skillpoints.hold(world, level)
    local ids = LEVELS[level or ""]
    if not ids then return end
    local ok, err = pcall(function()
        readHeld()
        if due then tryGiveBack() end
        if due then error("an earlier take's are not back yet") end
        local c = context(world)
        if not c then error("no game state") end
        if held and (held.game ~= c.game or held.slot ~= c.slot) then error("another game's skill points are still held") end
        held = held or { game = c.game, slot = c.slot, had = {}, earned = {} }
        local want = {}
        for _, id in ipairs(ids) do
            if held.had[id] == nil then held.had[id] = obtained(c, id)
            elseif obtained(c, id) then held.earned[id] = true end
            want[id] = false
        end
        writeHeld() -- before they are gone
        setObtained(c, want)
        for id in pairs(want) do if obtained(c, id) then error("skill point " .. id .. " still counts as earned") end end
        log("skill points: %s reset for this take (%s)", level, names(want, false))
    end)
    if not ok then log("skill points: NOT reset for %s: %s", tostring(level), tostring(err)) end
end

-- keepNew: one earned meanwhile stays earned (a recording); a replay leaves everything as it was.
function skillpoints.release(keepNew)
    if not held or due then return end
    due = { keepNew = keepNew, at = 0 }
    tryGiveBack()
end

function skillpoints.update()
    readHeld()
    if due and os.clock() >= due.at then tryGiveBack() end
end

return skillpoints
