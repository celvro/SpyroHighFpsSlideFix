-- lib/skillpoints.lua: docs/findings/replay-world-state.md. The model is the game's two lists and its "already earned" rule.
local H = require("harness")
local M = require("probetools_model")
local FILE = "probe:lib/skillpoints.lua"
local ITEM, LEVEL, OTHER_ITEM = 36, "LS332", 11 -- Dino Mines has two: 48 and 49
local POINTS = { 48, 49 }

local function text(s) return { ToString = function() return s end, get = function(self) return self end } end
local function map(key, value)
    return { ForEach = function(_, f) f(text(key), { get = function() return value end }) end }
end
local function list(items)
    items.GetArrayNum = function(self) return #self end
    items.Empty = function(self) for i = #self, 1, -1 do self[i] = nil end end
    return items
end
local function valid() return true end

local function game(w, earned)
    local function data()
        local points = list {}
        for i, id in ipairs(earned) do points[i] = { paramName = "", paramValue = id } end
        return list { { itemData = { ItemType = OTHER_ITEM }, itemParamList = { saveParams = list {} } },
            { itemData = { ItemType = ITEM }, itemParamList = { saveParams = points } } }
    end
    local live, saved = data(), data()
    local g = { here = true, index = 2 }
    local function has(l, id)
        for _, p in ipairs(l[2].itemParamList.saveParams) do if p.paramValue == id then return true end end
        return false
    end
    function g.earned(id) return has(live, id) end
    function g.saved(id) return has(saved, id) end
    function g.earn(id)
        if has(live, id) then return end
        for _, l in ipairs { live, saved } do table.insert(l[2].itemParamList.saveParams, { paramName = "", paramValue = id }) end
    end
    local gs = { IsValid = valid, PhasmidObjectSave = { objectSaveData = { saveDataList = live } },
        skillPointComponent = { IsValid = valid, GetSkillPointObtained = function(_, id) return has(live, id) end },
        ["get game index"] = function(_, o) o["the game index"] = g.index end, ["get slot index"] = function(_, o) o["slot index"] = 0 end }
    local record = { levelObjectMap = map("Global", { objectDataMap = map("FalconGameState_C_0", { saveDataList = saved }) }) }
    local records = { [4] = record, [7] = record }
    w.env.FindFirstOf = function() return { GetFalconSaveGameObject = function() return { saveDataMapArray = records } end } end
    w.stubs["UEHelpers"] = { GetGameplayStatics = function() return { GetGameState = function() return gs end } end }
    g.pc = { IsValid = function() return g.here end }
    w.stubs["lib.controller"] = { get = function() return g.pc end }
    return g
end

local function start(w, c)
    M.files(w)
    local earned = { 41 }
    for i, id in ipairs(POINTS) do if c.had[i] then earned[#earned + 1] = id end end
    local g = game(w, earned)
    return g, w.require("lib.skillpoints")
end
local function gen(r) return { had = { r:bool(), r:bool() }, again = { r:bool(), r:bool() }, keep = r:bool(), crash = r:bool(), back = r:bool() } end

H.property {
    name = "a take starts without its level's skill points, in the live list and the saved one, and other levels' stay",
    world = "probe", cases = 30, gen = gen,
    check = function(w, c)
        local g, sp = start(w, c)
        sp.hold(g.pc, LEVEL)
        for _, id in ipairs(POINTS) do assert(not g.earned(id) and not g.saved(id), "still earned: " .. id) end
        assert(g.earned(41) and g.saved(41), "another level's point is gone")
    end,
    breaks = {
        { file = FILE, old = "local out = { live }", new = "local out = {}" },
        { file = FILE, old = "if want[id] == nil then keep", new = "if false then keep" },
    },
}

H.property {
    name = "after a take the player has what they had, plus what a recording earned; after a crash the next start gives it back",
    world = "probe", cases = 60, gen = gen,
    check = function(w, c)
        local g, sp = start(w, c)
        sp.hold(g.pc, LEVEL)
        for i, id in ipairs(POINTS) do if c.again[i] then g.earn(id) end end
        if c.back and not c.crash then sp.hold(g.pc, LEVEL) end -- left the level and came back
        local keep = c.keep or c.crash
        if c.crash then
            w.loaded = {}
            sp = w.require("lib.skillpoints")
            if c.back then sp.hold(g.pc, LEVEL) sp.release(true) end -- a take armed at startup, before the first update
        else
            g.here = false -- the level is loading as the take ends
            sp.release(c.keep)
            g.here, w.clock = true, w.clock + 5
        end
        sp.update()
        for i, id in ipairs(POINTS) do
            local want = c.had[i] or (keep and c.again[i])
            assert(g.earned(id) == want and g.saved(id) == want, string.format("point %d: %s, wanted %s", id, tostring(g.earned(id)), tostring(want)))
        end
        assert(not w.files["D:\\skillpoints_held.txt"], "still marked as taken away")
    end,
    breaks = {
        { file = FILE, old = "want[id] = had or (h.keepNew and (h.earned[id] or obtained(c, id))) or false", new = "want[id] = had" },
        { file = FILE, old = "writeHeld() -- before", new = "-- before" },
        { file = FILE, old = "elseif obtained(c, id) then held.earned[id] = true end", new = "end" },
        { file = FILE, old = "        readHeld()\n        local c", new = "        local c" },
    },
}

H.property {
    name = "skill points still held for another game don't block a take, and are given back once that game is loaded",
    world = "probe", cases = 20,
    gen = function(r) return { had = { r:bool(), r:bool() }, left = r:bool() } end,
    check = function(w, c)
        local g, sp = start(w, c)
        w.files["D:\\skillpoints_held.txt"] = c.left and "1 0 16\n" or "1 0 \n"
        sp.update()
        sp.hold(g.pc, LEVEL)
        for _, id in ipairs(POINTS) do assert(not g.earned(id), "still earned: " .. id) end
        sp.release(true)
        for i, id in ipairs(POINTS) do assert(g.earned(id) == c.had[i], "not as it was: " .. id) end
        assert(not g.earned(16), "given to the wrong game")
        assert((w.files["D:\\skillpoints_held.txt"] ~= nil) == c.left, "the other game's record is wrong")
        g.index, w.clock = 1, w.clock + 5
        sp.update()
        assert(g.earned(16) == c.left, "not given back in its own game")
        assert(not w.files["D:\\skillpoints_held.txt"], "still marked as taken away")
    end,
    breaks = {
        { file = FILE, old = "if h.game == c.game and h.slot == c.slot then", new = "if true then" },
        { file = FILE, old = "if not held and #owed > 0", new = "if false" },
    },
}

H.property {
    name = "points earned since note() are taken away by restore(), those from before stay",
    world = "probe", cases = 30, gen = gen,
    check = function(w, c)
        local g, sp = start(w, c)
        local noted = sp.note(g.pc, LEVEL)
        for i, id in ipairs(POINTS) do if c.again[i] then g.earn(id) end end
        sp.restore(g.pc, noted)
        for i, id in ipairs(POINTS) do assert(g.earned(id) == c.had[i] and g.saved(id) == c.had[i], "not as it was: " .. id) end
        assert(g.earned(41) and g.saved(41), "another level's point is gone")
        assert(sp.note(g.pc, "LS300") == nil and sp.restore(g.pc, nil) == nil, "a level without points")
    end,
    breaks = { { file = FILE, old = "if not had and obtained(c, id) then new[id] = false end", new = "" } },
}
