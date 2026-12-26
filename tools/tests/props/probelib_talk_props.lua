-- lib/textbox.lua, replayevents.lua, replaytalk.lua: a take's text boxes, recorded and closed again in its replay
local H = require("harness")
local P = require("probelib_model")
local BOX, EVENTS, TALK = "probe:lib/textbox.lua", "probe:lib/replayevents.lua", "probe:lib/replaytalk.lua"
local FILE, TAKE = ".\\replay_T_events.txt", "T"
local OUTRO, RELEASE, BLEND = 0.1, 1.5, 0.05

-- The game's side: conversations { at, boxes = { pages... } } whose boxes open one after the other, each needing a
-- confirm to skip the text, one per further page, and one that closes it. Enter acts two frames after it is posted.
local function newGame(w, hooks)
    P.setup(w)
    local g = { t = 0, frame = 0, keys = {}, closed = {}, freed = {}, stray = 0, enters = 0 }
    w.stubs["lib.invuln"] = { health = function() return 4 end }
    w.stubs["lib.realkeys"] = { ENTER = 13, start = function() return true end, ready = function() return true end,
        tap = function()
            g.enters = g.enters + 1
            if not g.box then g.stray = g.stray + 1 end
            g.keys[#g.keys + 1] = g.frame + 2
            return true
        end }
    w.env.StaticFindObject = function() return hooks and { IsValid = function() return true end } or nil end
    w.env.RegisterHook = function(_, fn) g.construct = fn end
    function g.confirm()
        local f = g.box and P.fields(g.box)
        if not f or f.closed then return end
        if f["question shown"] then
            f["returned reply"], f.closed = true, true
            g.closed[#g.closed + 1] = g.t
            g.cameraAt, w.actors.UI_Dialogue_C, g.box, g.nextAt = g.t + BLEND, {}, nil, g.t + OUTRO
        else
            g.pages = g.pages - 1
            f["question shown"] = g.pages <= 0
        end
    end
    function g.open(pages)
        g.pages = pages
        g.box = P.object(w, "UI_Dialogue_C", { closed = false, ["question shown"] = false, ["returned reply"] = false,
            IsVisible = function() return true end })
        w.actors.UI_Dialogue_C = { g.box }
        if g.construct then g.construct { get = function() return g.box end } end
    end
    function g.tick(dt, talks)
        g.t, g.frame, w.now = g.t + dt, g.frame + 1, w.now + dt
        while g.keys[1] and g.keys[1] <= g.frame do table.remove(g.keys, 1) g.confirm() end
        local talk = talks[(g.n or 0) + 1]
        if g.talking then
            if not g.box and g.t >= g.nextAt then
                g.i = g.i + 1
                if g.talking.boxes[g.i] then g.open(g.talking.boxes[g.i])
                else g.talking = nil g.freed[#g.freed + 1] = g.t + RELEASE end
            end
        elseif talk and g.t >= talk.at then
            g.n, g.talking, g.i = (g.n or 0) + 1, talk, 1
            g.open(talk.boxes[1])
        end
    end
    return g
end

-- A hand's recording: rows with the talk camera, and the events file.
local function record(w, talks, wait, length, hooks)
    local g = newGame(w, hooks)
    local events, rows, lastPress = w.require("lib.replayevents"), {}, 0
    local ev, yaw = events.open(TAKE, true), 0
    local serial, since = nil, 0
    while g.t < length do
        g.tick(1 / 30, talks)
        if g.box ~= serial then serial, since = g.box, g.t end
        if g.box and g.t - since > wait and g.t - lastPress > 0.4 then lastPress = g.t g.confirm() end
        if not (g.box and g.t - since > 0.5) then yaw = yaw + 1 end
        rows[#rows + 1] = { t = g.t, cyaw = yaw, cpitch = 0 }
        events.frame(ev, g.t, nil)
        if g.freed[#talks] and g.t > g.closed[#g.closed] + 0.5 then break end -- stopped soon after the last box
    end
    events.close(ev)
    return g, rows, w.files[FILE]
end

local function replay(w, talks, rows, file, fps, length)
    local g = newGame(w, true)
    w.files[FILE] = file
    local events, talk = w.require("lib.replayevents"), w.require("lib.replaytalk")
    local plans, ev = talk.plans(events.read(TAKE), rows), events.open(TAKE, false)
    while g.t < length do
        g.tick(1 / fps, talks)
        events.frame(ev, g.t, nil)
        talk.step(plans, g.t, 1 / fps, ev.box)
    end
    return g
end

-- The same take as written before version 2: no presses, and a box missed up to a second late (a search found it).
local function older(file)
    file = file:gsub("version,2\n", ""):gsub("press,[^\n]*\n", "")
    return (file:gsub("box,([%d.]+),([%d.]+)[^\n]*", function(t, len)
        local from, to = tonumber(t), math.ceil(t + len)
        return string.format("box,%.5f,%.3f", from, to - from)
    end))
end

local function world(patchedWorld)
    -- The recording's modules are loaded fresh for the replay, as after a restart.
    patchedWorld.loaded, patchedWorld.stubs = {}, {}
    return patchedWorld
end

H.property {
    name = "a replay closes each recorded text box when the recording did, whatever its pages, and never presses without one",
    world = "probe", cases = 60,
    gen = function(r)
        local talks, at = {}, r:float(1, 3)
        for i = 1, 3 do
            talks[i] = { at = at, boxes = { r:int(1, 4) } }
            at = at + r:float(12, 16)
        end
        return { talks = talks, wait = r:float(1.8, 3), fps = r:pick { 30, 60, 120, 320 }, old = r:bool(0.5), late = r:float(-0.3, 0.3), length = at }
    end,
    check = function(w, c)
        local first, rows, file = record(w, c.talks, c.wait, c.length, not c.old)
        if c.old then file = older(file) end
        local late = {}
        for i, talk in ipairs(c.talks) do late[i] = { at = talk.at + c.late, boxes = talk.boxes } end
        local again = replay(world(w), late, rows, file, c.fps, c.length)
        assert(#first.closed == 3 and #again.closed == 3, #again.closed .. " of 3 boxes closed")
        for i, t in ipairs(first.closed) do
            H.near(again.closed[i], t, c.old and 0.15 or 0.05, (c.old and "older" or "new") .. " take, box " .. i)
        end
        assert(again.stray == 0, again.stray .. " presses with no text box up")
        P.untouched(w)
    end,
    breaks = {
        { file = EVENTS, old = 'add(w, "press", t)', new = "" },
        { file = EVENTS, old = "        endBox(w)\n    end\n    if w.file", new = "    end\n    if w.file" },
        { file = TALK, old = "if not box.shown then due, every = closeAt - PAGES_LEAD, PAGE_EVERY end", new = "" },
        { file = TALK, old = "replaytalk.cameraCue(rows, to - ROUGH, to) or ", new = "" },
        { file = TALK, old = "local due, every = closeAt - KEY_FRAMES * dt, CLOSE_EVERY", new = "local due, every = closeAt - 1, CLOSE_EVERY" },
        { file = BOX, old = "if not ok or closed then b.up = false end", new = "" },
        { file = BOX, old = "    read(b) -- before the search, which drops a box that has just closed\n", new = "" },
    },
}

H.property {
    name = "several text boxes in a row are all closed, in new takes when the recording closed them",
    world = "probe", cases = 40,
    gen = function(r)
        local boxes = {}
        for i = 1, r:int(2, 6) do boxes[i] = r:int(1, 3) end
        return { boxes = boxes, wait = r:float(0.6, 2), fps = r:pick { 30, 120, 320 }, old = r:bool(0.4) }
    end,
    check = function(w, c)
        local talks = { { at = 1.5, boxes = c.boxes } }
        local first, rows, file = record(w, talks, c.wait, 30, not c.old)
        if c.old then file = older(file) else H.near(tonumber(file:match("box,([%d.]+)")), 1.5, 0.05, "the box's start") end
        local again = replay(world(w), talks, rows, file, c.fps, 40)
        assert(#again.closed == #c.boxes, #again.closed .. " of " .. #c.boxes .. " boxes closed")
        for i, t in ipairs(first.closed) do
            if not c.old then H.near(again.closed[i], t, 0.05, "box " .. i) end
        end
        assert(again.stray == 0, again.stray .. " presses with no text box up")
    end,
    breaks = {
        { file = TALK, old = " or p.closes[#p.closes]", new = " or math.huge" },
        { file = TALK, old = "plans.closedAt, p.done = true, t, p.done + 1", new = "plans.closedAt = true, t" },
        { file = TALK, old = "more and not other and before or ", new = "" },
        { file = BOX, old = "if widget:IsValid() then follow(b, widget, true) end", new = "" },
    },
}

H.property {
    name = "an older take's closed box does not hide the next one's plan",
    world = "probe", cases = 1,
    gen = function() return {} end,
    check = function(w)
        local g = newGame(w, true)
        local talk = w.require("lib.replaytalk")
        local plans = talk.plans({ talks = { { kind = "box", t = 5, len = 2 }, { kind = "box", t = 8, len = 2 } } }, {})
        talk.step(plans, 5, 0.1, { serial = 1, up = true, shown = true, replied = false })
        talk.step(plans, 6.6, 0.1, { serial = 1, up = false, replied = true })
        g.enters = 0
        for t = 80, 85 do talk.step(plans, t / 10, 0.1, { serial = 2, up = true, shown = true, replied = false }) end
        assert(g.enters == 0, "the second box was pressed as soon as it opened")
    end,
    breaks = {
        { file = TALK, old = "if p.done < #p.closes then return p end", new = "if p.rough or p.done < #p.closes then return p end" },
    },
}

H.property {
    name = "a box still up when the recording stops is saved",
    world = "probe", cases = 1,
    gen = function() return {} end,
    check = function(w)
        local g = newGame(w, false)
        local events = w.require("lib.replayevents")
        g.open(1)
        local ev = events.open(TAKE, true)
        events.frame(ev, 3, nil)
        events.frame(ev, 4, nil)
        events.close(ev)
        assert(w.files[FILE]:find("box,3.00000,1.000", 1, true), "the open box was not saved")
    end,
    breaks = {
        { file = EVENTS, old = "w.boxEnd = w.boxEnd or w.lastT", new = "if not w.boxEnd then return end" },
    },
}
