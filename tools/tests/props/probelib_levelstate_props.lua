-- lib/levelstate.lua: docs/findings/replay-world-state.md. The model is Colossus' pillar (a timeline up, 2 s of waiting, down
-- again, started by a trigger and never saved), a blocker the player removed and a door the player opens during the take.
local H = require("harness")
local M = require("probetools_model")
local FILE = "probe:lib/levelstate.lua"
local LENGTH, PAUSE, RISE, FPS_REF = 2.5, 2, 270, 30

local function fname(s) return { ToString = function() return s end } end
local address = 0
local function object(fields)
    address = address + 16
    local o, at = fields or {}, address
    function o:IsValid() return not self.gone end
    function o:GetAddress() return at end
    return o
end
local META = { GetFName = function() return fname("BlueprintGeneratedClass") end }
local STRUCTS = { v = "Vector", r = "Rotator" }
local KINDS = { b = "BoolProperty", n = "FloatProperty", s = "NameProperty", o = "ObjectProperty", v = "StructProperty" }

local function class(name, props)
    local c = object {}
    function c:GetFName() return fname(name) end
    function c:GetClass() return META end
    function c:GetSuperStruct() return nil end
    function c:ForEachProperty(f)
        for _, p in ipairs(props) do
            f { GetFName = function() return fname(p[1]) end, GetClass = function() return { GetFName = function() return fname(KINDS[p[2]]) end } end,
                GetStruct = function() return { GetFName = function() return fname(STRUCTS[p[2]]) end } end }
        end
    end
    return c
end

-- One loaded copy of the level at `origin`. world.step(dt) runs its timelines and delays.
local function world(origin)
    local lw = { actors = {}, origin = origin }
    local function actor(name, cls, loc, sublevel)
        local a = object { bHidden = false, name = name, loc = loc }
        function a:GetFName() return fname(name) end
        function a:GetClass() return cls end
        function a:GetFullName() return cls:GetFName():ToString() .. " /L." .. name end
        function a:GetOuter() return { GetOuter = function() return { GetFName = function() return fname(sublevel or "LS204_design") end } end } end
        function a:HasAnyFlags() return true end
        function a:IsA(p) return p == "/Script/Engine.Actor" end
        function a:K2_GetActorLocation() return { X = self.loc.X, Y = self.loc.Y, Z = self.loc.Z } end
        function a:K2_GetActorRotation() return { Pitch = 0, Yaw = 0, Roll = 0 } end
        function a:K2_SetActorLocationAndRotation(l) self.loc = { X = l.X, Y = l.Y, Z = l.Z } end
        function a:GetActorEnableCollision() return true end
        function a:K2_DestroyActor() self.gone = true end
        lw.actors[#lw.actors + 1] = a
        return a
    end
    local function timeline(a, onFinish, prop)
        local t = object { pos = 0, playing = false, reversing = false, rate = 1 }
        function t:IsA(p) return p == "/Script/Engine.TimelineComponent" or p == "/Script/Engine.ActorComponent" end
        function t:GetFName() return fname(prop or "Timeline_0") end
        function t:GetOwner() return a end
        function t:GetPlaybackPosition() return self.pos end
        function t:GetTimelineLength() return LENGTH end
        function t:IsLooping() return false end
        function t:IsPlaying() return self.playing end
        function t:IsReversing() return self.reversing end
        function t:GetPlayRate() return self.rate end
        function t:SetPlayRate(v) self.rate = v end
        function t:SetPlaybackPosition(v, _, update) self.pos = v if update then a:moved() end end
        function t:Stop() self.playing = false end
        function t:Play() self.playing, self.reversing = true, false end
        function t:Reverse() self.playing, self.reversing = true, true end
        function t:step(dt)
            if not self.playing then return end
            self.pos = math.max(0, math.min(LENGTH, self.pos + (self.reversing and -dt or dt)))
            a:moved()
            if self.pos == (self.reversing and 0 or LENGTH) then self.playing = false onFinish() end
        end
        a[prop or "Timeline_0"] = t
        return t
    end
    local ox, oy, oz = origin.x, origin.y, origin.z or 0
    local pillar = actor("Pillar", class("Pillar_C", { { "Direction", "b" }, { "StartPos", "v" }, { "EndPos", "v" }, { "Offset", "v" }, { "Timeline_0", "o" } }),
        { X = ox + 900, Y = oy - 700, Z = oz + 50 })
    pillar.Direction, pillar.Offset = false, { X = 0, Y = 0, Z = RISE }
    pillar.StartPos, pillar.EndPos = { X = 0, Y = 0, Z = 0 }, { X = 0, Y = 0, Z = 0 }
    function pillar:moved()
        local k = self.Timeline_0.pos / LENGTH
        self.loc = { X = self.StartPos.X, Y = self.StartPos.Y, Z = self.StartPos.Z + (self.EndPos.Z - self.StartPos.Z) * k }
    end
    local tl = timeline(pillar, function() pillar.delay = PAUSE end)
    function pillar:move(forward)
        self.Direction = not forward
        if forward then tl.pos = 0 tl:Play() else tl.pos = LENGTH tl:Reverse() end
    end
    function pillar:alert()
        self.StartPos = self:K2_GetActorLocation()
        self.EndPos = { X = self.loc.X, Y = self.loc.Y, Z = self.loc.Z + RISE }
        self.delay, self.Direction = PAUSE, true
    end
    local door = actor("Door", class("Door_C", { { "Timeline_0", "o" } }), { X = ox, Y = oy + 40, Z = oz })
    function door:moved() self.loc.Z = oz + self.Timeline_0.pos end
    timeline(door, function() end)
    -- Starts its first timeline again as soon as it ends; the second runs beside it, a while behind.
    local shuttle = actor("Shuttle", class("Shuttle_C", { { "Timeline_0", "o" }, { "Timeline_1", "o" }, { "Limit", "n" }, { "Target", "o" }, { "Far", "v" } }),
        { X = ox + 100, Y = oy, Z = oz })
    shuttle.Limit, shuttle.Target, shuttle.Far = 0, door, { X = ox + 8000, Y = oy, Z = oz + 50 }
    function shuttle:moved() self.loc.Z = oz + self.Timeline_0.pos * 100 end
    local again, beside
    again = timeline(shuttle, function() again.pos = 0 again:Play() end)
    beside = timeline(shuttle, function() beside.pos = 0 beside:Play() end, "Timeline_1")
    function shuttle:alert() again:Play() self.Limit, self.Target, self.Far = 2147483647, nil, { X = ox + 7000, Y = oy, Z = oz + 50 } end
    lw.shuttle = shuttle
    lw.twin = actor("Door", class("Twin_C", {}), { X = ox + 5000, Y = oy, Z = oz + 7 }, "LS204_cinematics")
    actor("Curtain", class("Curtain_C", {}), { X = ox, Y = oy, Z = oz }, "LS204_cinematics")
    lw.late = actor("Gem", class("Gem_C", {}), { X = ox, Y = oy, Z = oz }, "LS204_loot")
    lw.pillar, lw.door, lw.blocker = pillar, door, actor("Blocker", class("Blocker_C", {}), { X = ox, Y = oy, Z = oz })
    function lw.step(dt)
        tl:step(dt)
        door.Timeline_0:step(dt)
        again:step(dt)
        beside:step(dt)
        if pillar.delay then
            pillar.delay = pillar.delay - dt
            if pillar.delay <= 0 then pillar.delay = nil pillar:move(pillar.Direction) end
        end
    end
    return lw
end

local function setup(w)
    M.files(w)
    w.env.StaticFindObject = function(p) return { IsValid = function() return true end, path = p } end
    w.env.FindAllOf = function() return w.level.actors end
    local kept = { GetArrayNum = function(self) return #self end }
    local manager = object { ObjectReferenceList = kept }
    w.env.FindFirstOf = function(name) return name == "AssetManager" and manager or nil end
    w.kept = kept
    w.env.FName = fname
end

-- IsA is asked with the class object StaticFindObject gave.
local function classPaths(lw)
    local function fix(o)
        local real = o.IsA
        function o:IsA(c) return real(self, c.path) end
    end
    for _, a in ipairs(lw.actors) do fix(a) for _, t in ipairs { "Timeline_0", "Timeline_1" } do if rawget(a, t) then fix(a[t]) end end end
end

local function between(rows, t)
    for i = 2, #rows do
        if rows[i].t >= t then
            local a, b = rows[i - 1], rows[i]
            return a.z + (b.z - a.z) * (t - a.t) / (b.t - a.t)
        end
    end
    return rows[#rows].z
end

H.property {
    name = "a take started with the level opened replays on a reloaded level with the same things open and moving",
    world = "probe", cases = 40,
    gen = function(r)
        return { before = r:float(0.1, 12), fps = r:int(30, 330), recorded = r:pick { 0, 300000 }, replayed = r:pick { 300000, 600000 },
            doorAt = r:float(1, 5), twinGone = r:bool(), up = r:pick { 0, 300000, -100000 } }
    end,
    check = function(w, c)
        setup(w)
        local levelstate = w.require("lib.levelstate")
        local from, to = { x = c.recorded, y = -c.recorded, z = c.recorded > 0 and 300000 or 0 }, { x = c.replayed, y = 0, z = c.up }
        local opened = world(from)
        classPaths(opened)
        w.level = opened
        opened.pillar:alert()
        opened.blocker.gone, opened.late.gone, opened.twin.gone = true, true, c.twinGone
        opened.shuttle:alert()
        for i = 1, math.floor(c.before * FPS_REF) do
            if i == 2 then opened.shuttle.Timeline_1:Play() end
            opened.step(1 / FPS_REF)
        end
        local rec = levelstate.begin("T", levelstate.capture("LS204", from))
        assert(rec, "nothing captured")
        local rows, t = {}, 0
        for i = 0, 14 * FPS_REF do
            t = i / FPS_REF
            if t >= c.doorAt and not opened.used then opened.used = true opened.door.Timeline_0:Play() end
            levelstate.sampleRecord(rec, t)
            rows[#rows + 1] = { t = t, z = opened.pillar.loc.Z - from.z, a = opened.shuttle.Timeline_0.pos, b = opened.shuttle.Timeline_1.pos }
            opened.step(1 / FPS_REF)
        end
        levelstate.close(rec)

        local fresh = world(to)
        classPaths(fresh)
        for i = 1, #fresh.actors // 2 do -- the engine's order after a reload is another
            local j = #fresh.actors + 1 - i
            fresh.actors[i], fresh.actors[j] = fresh.actors[j], fresh.actors[i]
        end
        w.level = fresh
        local take = assert(levelstate.load("T"), "no level saved")
        for _ = 1, 2 do levelstate.restoreAndLog(take, "LS204", to, "test") end
        for _, line in ipairs(w.logs) do
            assert(not line:find("NOT put back", 1, true) and not line:find("[1-9]%d* value%(s%) not set"), line)
        end
        assert(fresh.blocker.gone, "the blocker is back")
        assert(not fresh.late.gone, "a sublevel that was not loaded when the take started was emptied")
        assert((fresh.twin.gone or false) == c.twinGone and not fresh.door.gone, "a namesake in another sublevel was confused")
        H.near(fresh.twin.loc.X - to.x, 5000, 0.1, "the namesake's place")
        H.near(fresh.twin.loc.Z - to.z, 7, 0.1, "the namesake's height")
        assert(fresh.shuttle.Limit == 2147483647, "a large whole number came back as " .. tostring(fresh.shuttle.Limit))
        assert(fresh.shuttle.Target == nil, "a reference the opened actor had emptied is set")
        H.near(fresh.shuttle.Far.X - to.x, 7000, 0.1, "a far place")
        local function around(a, b) local off = math.abs(a - b) return math.min(off, LENGTH - off) end
        local dt = 1 / c.fps
        for i = 0, math.floor(13 * c.fps) do
            levelstate.hold(take, i * dt)
            H.near(fresh.pillar.loc.Z - to.z, between(rows, i * dt), 25, "pillar height at " .. i * dt)
            local row = rows[math.min(#rows, math.floor(i * dt * FPS_REF + 0.5) + 1)]
            assert(around(fresh.shuttle.Timeline_0.pos, row.a) < 0.3, "the one that starts itself again is off at " .. i * dt)
            assert(around(fresh.shuttle.Timeline_1.pos, row.b) < 0.3, "the timeline beside it is off at " .. i * dt)
            H.near(fresh.pillar.loc.X - to.x, 900, 0.1, "pillar place")
            fresh.step(dt)
        end
        assert((take.corrections or 0) < 20, (take.corrections or 0) .. " corrections: two timelines fight")
        assert(fresh.door.Timeline_0.pos == 0, "a door the player has not opened yet was opened for them")
    end,
    breaks = {
        { file = FILE, old = "if playing ~= (tl.playing or false) or reversing ~= (tl.reversing or false) or jumped then", new = "if false then" },
        { file = FILE, old = "or jumped then", new = "then" },
        { file = FILE, old = "Z = loc.Z - (origin.z or 0)", new = "Z = loc.Z" },
        { file = FILE, old = "Z = c + (origin.z or 0)", new = "Z = c" },
        { file = FILE, old = "if key:sub(1, 2) ~= \"t:\" and", new = "if key ~= tl.key and" },
        { file = FILE, old = "return tostring(playerready.sublevelOf(actor)) .. \"/\" .. nameOf(actor)", new = "return \"LS204/\" .. nameOf(actor)" },
        { file = FILE, old = "not take.sublevels[name:match(\"^[^/]*\")]", new = "false" },
        { file = FILE, old = "out[key] = \"o -\" return end", new = "return end" },
        { file = FILE, old = "math.type(v) == \"integer\" and \"n %d\" or \"n %.9g\"", new = "\"n %.9g\"" },
        { file = FILE, old = "if not now or not take.from or far(take.from) then return text end", new = "if true then return text end" },
        { file = FILE, old = "if levelstate.isPlace(v, loc, origin) then", new = "if false then" },
        { file = FILE, old = "if pcall(function() e.actor:K2_DestroyActor() end) then", new = "if true then" },
        { file = FILE, old = "if #list > 0 and take.touched[tl.name] then", new = "if #list > 0 then" },
        { file = FILE, old = "setTimeline(tl.comp, want)", new = "" },
    },
}

H.property {
    name = "a Blueprint value is only read or set once its class can no longer be freed",
    world = "probe",
    gen = function(r) return { manager = r:int(1, 4) > 1, before = r:bool() } end,
    check = function(w, c)
        setup(w)
        if not c.manager then w.env.FindFirstOf = function() return nil end end
        local lw = world({ x = 0, y = 0 })
        classPaths(lw)
        w.level = lw
        local pillar, touched = lw.pillar, 0
        function lw.late:HasAnyFlags() return false end -- a spawned one, which playerready calls functions on
        local direction = pillar.Direction
        pillar.Direction = nil
        local function check()
            touched = touched + 1
            for _, k in ipairs(w.kept) do if k == pillar:GetClass() then return end end
            w.unsafe = true -- the game would be gone; levelstate's pcall must not hide it
        end
        setmetatable(pillar, { __index = function(_, k) if k == "Direction" then check() return direction end end,
            __newindex = function(t, k, v) if k == "Direction" then check() direction = v else rawset(t, k, v) end end })
        local levelstate = w.require("lib.levelstate")
        if c.before then
            levelstate.keepClasses("LS204")
            assert(#w.kept == (c.manager and 7 or 0), #w.kept .. " classes kept")
        end
        assert(levelstate.read("LS204", { x = 0, y = 0 })["LS204_design/Pillar"], "the pillar was not found")
        assert(not w.unsafe, "a value of a class that can be freed was read")
        assert((touched > 0) == c.manager, "values read: " .. touched)
        assert(#w.kept == (c.manager and 7 or 0), "a class was kept twice")
    end,
    breaks = {
        { file = FILE, old = "    list[list:GetArrayNum() + 1] = class\n", new = "" },
        { file = FILE, old = "keepable(actor) and keepClass(actor:GetClass())", new = "true" },
        { file = FILE, old = "            local safe = keep", new = "            if not actor:HasAnyFlags(WAS_LOADED) then return end\n            local safe = keep" },
    },
}

H.property {
    name = "after a reload, a class at a freed class's address is not taken for the freed one",
    world = "probe",
    gen = function(r) return { first = r:bool() } end,
    check = function(w, c)
        setup(w)
        local sent = {}
        local function level(name, clsName)
            local lw = world({ x = 0, y = 0 })
            local cls, a = class(clsName, {}), lw.actors[1]
            cls.GetAddress = function() return 0x5000 end -- the engine reuses it
            function a:GetClass() return cls end
            function a:PlayerReady() assert(clsName == "IGC_Selector_C", "sent to a " .. clsName) sent[#sent + 1] = name end
            lw.actors = { a }
            return lw
        end
        w.env.FindFirstOf = function() return nil end
        local playerready = w.require("lib.playerready")
        w.level = level("before", c.first and "IGC_Selector_C" or "Goat_C")
        playerready.notify("LS204")
        w.level = level("after", c.first and "Goat_C" or "IGC_Selector_C")
        local result = playerready.notify("LS204")
        assert(#result.readyFailed == 0, "failed on " .. (result.readyFailed[1] or ""))
        assert(#sent == 1, #sent .. " selectors told, not 1")
    end,
    breaks = { { file = "probe:lib/playerready.lua", old = "    playerready.forgetClasses()\n    local result", new = "    local result" } },
}
