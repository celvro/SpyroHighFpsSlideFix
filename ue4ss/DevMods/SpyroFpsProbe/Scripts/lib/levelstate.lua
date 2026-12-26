-- What the player has opened in a level, carried with a take: docs/findings/replay-world-state.md ("Opened levels").
-- Sets what differs between each placed actor and the reloaded one, so it needs no list of levels.

local log = require("lib.log")
local paths = require("lib.paths")
local playerready = require("lib.playerready")
local util = require("lib.util")

local levelstate = {}

levelstate.WATCH = 10 -- seconds of a take in which timeline starts are recorded, and held to the recording in a replay
local DRIFT = 0.1     -- seconds a held timeline may be off its recording
local NEAR = 5000     -- a Vector variable this close to its actor is taken for a position when the level sits at 0,0
local LOGGED = 40
local WAS_LOADED = 0x00080000 -- RF_WasLoaded: placed in the level, not spawned (a spawned one gets another name each time)

local VALUE_KINDS = { BoolProperty = "b", IntProperty = "n", FloatProperty = "n", ByteProperty = "n", EnumProperty = "n",
                      NameProperty = "s" }

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local natives = {} -- native classes are never unloaded
local function isA(object, path)
    if not valid(natives[path]) then natives[path] = StaticFindObject(path) end
    local ok, yes = pcall(function() return object:IsA(natives[path]) end)
    return ok and yes == true
end

local function nameOf(o) return o:GetFName():ToString() end
-- Two sublevels can each have an actor of the same name.
local PENDING_KILL = 0x20000000 -- EInternalObjectFlags::PendingKill
-- A destroyed actor stays valid, and listed, until the next garbage collection.
local function destroyed(actor)
    local ok, gone = pcall(function() return actor:HasAnyInternalFlags(PENDING_KILL) end)
    return ok and gone == true
end
levelstate.destroyed = destroyed
local function idOf(actor) return tostring(playerready.sublevelOf(actor)) .. "/" .. nameOf(actor) end
local function far(origin) return math.abs(origin.x) > 1e5 or math.abs(origin.y) > 1e5 end
local function yes(v) return v and "1" or "0" end
local function near(a, b, limit) return math.abs(a - b) <= limit end

-- ---------------------------------------------------------------- reading

-- UE4SS remembers a Blueprint's properties and functions by class address for good, so using one of a class whose address
-- was reused after a reload crashes the game. A class in the asset manager's list is never freed, and keeps its address.
local manager, kept = nil, {}
local function keepClass(class)
    local key = class:GetAddress()
    if kept[key] then return true end
    if not valid(manager) then manager = FindFirstOf("AssetManager") end
    if not valid(manager) then return false end
    local list = manager.ObjectReferenceList
    list[list:GetArrayNum() + 1] = class
    kept[key] = true
    kept.count = (kept.count or 0) + 1
    return true
end

-- The Blueprint-declared properties of a kept class: { { name, kind }, ... }.
local properties = {}
local function propertiesOf(class)
    local key = class:GetAddress()
    if properties[key] then return properties[key] end
    local list = {}
    local at = class
    while valid(at) and at:GetClass():GetFName():ToString():find("BlueprintGeneratedClass", 1, true) do
        at:ForEachProperty(function(prop)
            local name, kind = nameOf(prop), prop:GetClass():GetFName():ToString()
            if name == "UberGraphFrame" then return end
            if VALUE_KINDS[kind] then
                list[#list + 1] = { name = name, kind = VALUE_KINDS[kind] }
            elseif kind == "ObjectProperty" then
                list[#list + 1] = { name = name, kind = "o" }
            elseif kind == "StructProperty" then
                local struct = nameOf(prop:GetStruct())
                if struct == "Vector" then list[#list + 1] = { name = name, kind = "v" }
                elseif struct == "Rotator" then list[#list + 1] = { name = name, kind = "r" } end
            end
        end)
        at = at:GetSuperStruct()
    end
    properties[key] = list
    return list
end

-- A Vector variable that holds a place in the world moves with the level's origin, which differs per load.
function levelstate.isPlace(v, at, origin)
    if far(origin) then
        return near(v.X, origin.x, 1e5) and near(v.Y, origin.y, 1e5)
    end
    local off = math.sqrt((v.X - at.X) ^ 2 + (v.Y - at.Y) ^ 2 + (v.Z - at.Z) ^ 2)
    return off < NEAR and off < math.sqrt(v.X ^ 2 + v.Y ^ 2 + v.Z ^ 2)
end

local function vector(v) return string.format("%.3f %.3f %.3f", v.X, v.Y, v.Z) end
local function rotator(v) return string.format("%.3f %.3f %.3f", v.Pitch, v.Yaw, v.Roll) end
local function three(text)
    local a, b, c = text:match("(%S+) (%S+) (%S+)$")
    return tonumber(a), tonumber(b), tonumber(c)
end

local function timelineText(t)
    return string.format("%.4f %s %s %.4g", t:GetPlaybackPosition(), yes(t:IsPlaying()), yes(t:IsReversing()), t:GetPlayRate())
end
local function timelineOf(text)
    local pos, playing, reversing, rate = text:match("^(%S+) (%d) (%d) (%S+)$")
    return { pos = tonumber(pos), playing = playing == "1", reversing = reversing == "1", rate = tonumber(rate) }
end

local function readComponent(out, comp, name, root)
    if isA(comp, "/Script/Engine.TimelineComponent") then
        out["t:" .. name] = timelineText(comp)
        return
    end
    if not isA(comp, "/Script/Engine.SceneComponent") then return end
    if comp:GetAddress() ~= root then
        out["cl:" .. name] = vector(comp.RelativeLocation)
        out["cr:" .. name] = rotator(comp.RelativeRotation)
    end
    out["cv:" .. name] = yes(comp.bVisible)
    out["ch:" .. name] = yes(comp.bHiddenInGame)
    if isA(comp, "/Script/Engine.PrimitiveComponent") then out["cc:" .. name] = tostring(comp:GetCollisionEnabled()) end
    if isA(comp, "/Script/Engine.ParticleSystemComponent") then out["ca:" .. name] = yes(comp:IsActive()) end
end

local function readActor(actor, origin)
    local out = {}
    local loc, root = actor:K2_GetActorLocation(), nil
    pcall(function() root = actor.RootComponent:GetAddress() end)
    out["@loc"] = vector({ X = loc.X - origin.x, Y = loc.Y - origin.y, Z = loc.Z - (origin.z or 0) })
    out["@rot"] = rotator(actor:K2_GetActorRotation())
    out["@hidden"] = yes(actor.bHidden)
    out["@collision"] = yes(actor:GetActorEnableCollision())
    for _, p in ipairs(propertiesOf(actor:GetClass())) do
        pcall(function()
            local v = actor[p.name]
            local key = "v:" .. p.name
            if p.kind == "o" and not valid(v) then out[key] = "o -" return end
            if v == nil then return end
            if p.kind == "b" then out[key] = "b " .. yes(v)
            elseif p.kind == "n" then out[key] = string.format(math.type(v) == "integer" and "n %d" or "n %.9g", v)
            elseif p.kind == "s" then out[key] = "s " .. v:ToString()
            elseif p.kind == "r" then out[key] = "r " .. rotator(v)
            elseif p.kind == "v" then
                if levelstate.isPlace(v, loc, origin) then
                    out[key] = "p " .. vector({ X = v.X - origin.x, Y = v.Y - origin.y, Z = v.Z - (origin.z or 0) })
                else
                    out[key] = "v " .. vector(v)
                end
            elseif valid(v) then
                if isA(v, "/Script/Engine.Actor") then
                    -- A spawned one is the actor's own doing: the reloaded actor has spawned its own, under another name.
                    if v:HasAnyFlags(WAS_LOADED) then out[key] = "o " .. idOf(v) end
                elseif isA(v, "/Script/Engine.ActorComponent") then
                    local owner = v:GetOwner()
                    if valid(owner) and owner:GetAddress() == actor:GetAddress() then
                        readComponent(out, v, p.name, root)
                    elseif valid(owner) and owner:HasAnyFlags(WAS_LOADED) then
                        out[key] = "o " .. idOf(owner) .. "." .. nameOf(v)
                    end
                end
            end
        end)
    end
    pcall(function()
        local current = actor.FalconLevelActorStateMachine.CurrentState
        if valid(current) then out["@state"] = nameOf(current) end
    end)
    return out
end

-- A level script's class is part of the level, which must be freed.
local function keepable(actor) return not isA(actor, "/Script/Engine.LevelScriptActor") end

-- Characters are actorstart's, chests chestreset's; of gems only whether they are there matters.
local function namesOnly(actor)
    return isA(actor, "/Script/Engine.Character") or playerready.derives(actor, "BP_TreasureChest_BASE_C")
        or playerready.derives(actor, "BP_Loot_BASE_C")

end

-- fn(actor, readable) for each placed actor of the level's reloaded sublevels; readable: its values may be read. Every
-- actor's class there is kept, spawned ones too: playerready and the trackers use those.
local function eachPlaced(level, fn)
    playerready.forgetClasses()
    for _, actor in ipairs(FindAllOf("Actor") or {}) do
        pcall(function()
            if not valid(actor) or destroyed(actor) or not playerready.wanted(playerready.sublevelOf(actor), level) then return end
            local safe = keepable(actor) and keepClass(actor:GetClass())
            if actor:HasAnyFlags(WAS_LOADED) then fn(actor, safe and not namesOnly(actor)) end
        end)
    end
end

-- { ["sublevel/name"] = { actor, class, character, chest, keys (nil: names only) } }
function levelstate.read(level, origin)
    local found = {}
    eachPlaced(level, function(actor, readable)
        local e = { actor = actor, class = nameOf(actor:GetClass()), character = isA(actor, "/Script/Engine.Character"),
            chest = playerready.derives(actor, "BP_TreasureChest_BASE_C") }
        found[idOf(actor)] = e -- before the values: an actor missing from a take is removed by its replays
        if readable then e.keys = readActor(actor, origin) end
    end)
    return found
end

-- Before every sublevel reload, so that it frees no class of the level. They stay loaded until the game closes.
function levelstate.keepClasses(level)
    local ok, err = pcall(eachPlaced, level, function() end)
    if ok then log("reload: %d class(es) kept loaded", kept.count or 0)
    else log("reload: classes not kept: %s", tostring(err)) end
end

-- ---------------------------------------------------------------- setting

local function sameAngle(a, b) return near(util.angleDiff(a, b), 0, 0.05) end -- -180 and 180 are one facing

local function differs(key, a, b)
    if a == b then return false end
    if a == nil or b == nil then return true end
    local ka, kb = a:sub(1, 1), b:sub(1, 1)
    local place = key == "@loc" or key == "@rot" or key:sub(1, 3) == "cl:" or key:sub(1, 3) == "cr:"
    if place or (ka == kb and (ka == "v" or ka == "p" or ka == "r")) then
        local x, y, z = three(a)
        local u, v, w = three(b)
        if key == "@rot" or ka == "r" or key:sub(1, 3) == "cr:" then return not (sameAngle(x, u) and sameAngle(y, v) and sameAngle(z, w)) end
        return not (near(x, u, 0.05) and near(y, v, 0.05) and near(z, w, 0.05))
    end
    return true
end

local function setTimeline(comp, want)
    comp:SetPlayRate(want.rate)
    comp:SetPlaybackPosition(want.pos, false, true)
    if not want.playing then comp:Stop() elseif want.reversing then comp:Reverse() else comp:Play() end
end

-- "sublevel/Actor" or "sublevel/Actor.Component", in the level as it is now. A miss costs ~10 ms, so each is searched for once per restore.
local missing = {}
-- "sublevel/Actor" -> actor for the sublevels a reload leaves alone (a level's exit portal is in its Transport one).
local others = nil
local function elsewhere(text)
    if not others then
        others = {}
        for _, actor in ipairs(FindAllOf("Actor") or {}) do
            pcall(function() if actor:IsValid() and actor:HasAnyFlags(WAS_LOADED) then others[idOf(actor)] = actor end end)
        end
    end
    local actor = others[text]
    return valid(actor) and actor or nil
end
local function resolve(text, live)
    local owner, comp = text:match("^([^.]+)%.(.+)$")
    local e = live[owner or text]
    local actor = e and e.actor or elsewhere(owner or text)
    if not valid(actor) then return nil end
    if not comp then return actor end
    if missing[text] then return nil end
    local path = actor:GetFullName():match("^%S+ (.+)$")
    local found = path and StaticFindObject(path .. "." .. comp)
    if valid(found) then return found end
    missing[text] = true
    return nil
end

local function setKey(actor, key, text, origin, live)
    if key == "@loc" or key == "@rot" then return end -- both at once, in setActor
    if key == "@hidden" then actor:SetActorHiddenInGame(text == "1") return end
    if key == "@collision" then actor:SetActorEnableCollision(text == "1") return end
    if key == "@state" then
        local state = nil
        pcall(function() state = actor[text] end)
        if not valid(state) then error("no state " .. text) end
        actor.FalconLevelActorStateMachine:BP_ChangeState_StateComponent(state, true)
        return
    end
    local kind, name = key:match("^(%a+):(.+)$")
    if kind == "v" then
        local how, value = text:match("^(%a) (.*)$")
        if how == "b" then actor[name] = value == "1"
        elseif how == "n" then actor[name] = math.tointeger(tonumber(value)) or tonumber(value)
        elseif how == "s" then actor[name] = FName(value)
        elseif value == "-" and how == "o" then actor[name] = nil
        elseif how == "o" then
            local target = resolve(value, live)
            if not target then error("no " .. value) end
            actor[name] = target
        else
            local a, b, c = three(value)
            if how == "r" then actor[name] = { Pitch = a, Yaw = b, Roll = c }
            elseif how == "p" then actor[name] = { X = a + origin.x, Y = b + origin.y, Z = c + (origin.z or 0) }
            else actor[name] = { X = a, Y = b, Z = c } end
        end
        return
    end
    local comp = actor[name]
    if not valid(comp) then error("no component " .. name) end
    if kind == "t" then setTimeline(comp, timelineOf(text))
    elseif kind == "cl" then
        local x, y, z = three(text)
        comp:K2_SetRelativeLocation({ X = x, Y = y, Z = z }, false, {}, true)
    elseif kind == "cr" then
        local p, y, r = three(text)
        comp:K2_SetRelativeRotation({ Pitch = p, Yaw = y, Roll = r }, false, {}, true)
    elseif kind == "cv" then comp:SetVisibility(text == "1", false)
    elseif kind == "ch" then comp:SetHiddenInGame(text == "1", false)
    elseif kind == "cc" then comp:SetCollisionEnabled(math.tointeger(tonumber(text)))
    elseif kind == "ca" then if text == "1" then comp:Activate(true) else comp:Deactivate() end end
end

-- A state change runs the state's own code and a timeline its update, so the values come after both.
local ORDER = { ["@"] = 1, t = 2, c = 3, v = 4 }

-- With the level at 0,0 a take could only guess which vectors are places; the reloaded actor at a far origin knows.
-- An unset one (all zero) tells nothing.
local function placeOrNot(text, now, take)
    if not now or not take.from or far(take.from) then return text end
    local a, b = text:sub(1, 2), now:sub(1, 2)
    if (a == "v " and b == "p ") or (a == "p " and b == "v " and now ~= "v 0.000 0.000 0.000") then return b .. text:sub(3) end
    return text
end

-- The keys of `want` that `now` has otherwise, in the order they are to be set. take: { from } of the file, or nil.
function levelstate.changed(want, now, take)
    local keys = {}
    for key, text in pairs(want) do
        text = placeOrNot(text, now[key], take or {})
        -- Empty in the take and not a plain reference here: the actor's own component, or one it spawned.
        local own = text == "o -" and now[key] == nil
        if differs(key, text, now[key]) and not own then keys[#keys + 1] = key end
    end
    table.sort(keys, function(a, b)
        local x, y = ORDER[a:sub(1, 1)], ORDER[b:sub(1, 1)]
        if x ~= y then return x < y end
        return a < b
    end)
    return keys
end

-- Returns the keys set and those that failed.
local function setActor(actor, want, now, take)
    local origin, live = take.origin, take.live
    local keys, set, failed = {}, {}, {}
    if want["@state"] and differs("@state", want["@state"], now["@state"]) then
        local ok, err = pcall(setKey, actor, "@state", want["@state"], origin, live)
        if ok then set[1] = "@state" else failed[1] = "@state (" .. tostring(err) .. ")" end
        now = readActor(actor, origin) -- the state's own code has changed values
        now["@state"] = want["@state"]
    end
    keys = levelstate.changed(want, now, take)
    if #keys == 0 and #set == 0 then return set, failed end
    for _, key in ipairs(keys) do
        local ok, err = pcall(setKey, actor, key, placeOrNot(want[key], now[key], take), origin, live)
        if ok then set[#set + 1] = key else failed[#failed + 1] = key .. " (" .. tostring(err) .. ")" end
    end
    -- After the rest: a timeline's update function moves the actor too.
    if want["@loc"] and (differs("@loc", want["@loc"], now["@loc"]) or differs("@rot", want["@rot"], now["@rot"])
        or #set > 0) then
        pcall(function()
            local x, y, z = three(want["@loc"])
            local p, w, r = three(want["@rot"])
            actor:K2_SetActorLocationAndRotation({ X = x + origin.x, Y = y + origin.y, Z = z + (origin.z or 0) },
                { Pitch = p, Yaw = w, Roll = r }, false, {}, true)
        end)
    end
    return set, failed
end

-- ---------------------------------------------------------------- recording

-- Tab-separated: "A name class" starts an actor, "K key value" is a value of it, "E seconds name" starts its values when
-- one of its timelines started, stopped or jumped during the take, "O x y" is the level's origin.
local function filePath(takeId) return string.format("%s\\replay_%s_level.txt", paths.modDir, takeId) end

local function writeKeys(file, keys)
    local order = {}
    for key in pairs(keys) do order[#order + 1] = key end
    table.sort(order)
    for _, key in ipairs(order) do file:write("K\t", key, "\t", (keys[key]:gsub("[\t\r\n]", " ")), "\n") end
end

local function timelinesOf(found)
    local list = {}
    for name, e in pairs(found) do
        for key in pairs(e.keys or {}) do
            local prop = key:match("^t:(.+)$")
            if prop then
                local ok, comp = pcall(function() return e.actor[prop] end)
                if ok and valid(comp) then
                    local tl = { name = name, key = key, actor = e.actor, comp = comp, length = 0 }
                    pcall(function() tl.length, tl.looping = comp:GetTimelineLength(), comp:IsLooping() end)
                    list[#list + 1] = tl
                end
            end
        end
    end
    return list
end

-- The walk takes a long frame, so it runs a few frames before the take starts; begin() writes it.
function levelstate.capture(level, origin)
    local started = os.clock()
    local ok, found = pcall(levelstate.read, level, origin)
    if not ok then
        log("replay: opened level: not read: %s", tostring(found))
        return nil
    end
    return { found = found, origin = origin, took = os.clock() - started }
end

-- The "O" and "A"/"K" lines of what capture() read, into an open file. Returns the number of actors.
function levelstate.write(file, captured)
    file:write(string.format("O\t%.3f\t%.3f\n", captured.origin.x, captured.origin.y))
    local actors, names = 0, {}
    for name in pairs(captured.found) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local e = captured.found[name]
        file:write("A\t", name, "\t", e.class, "\n")
        if e.keys then writeKeys(file, e.keys) end
        actors = actors + 1
    end
    return actors
end

function levelstate.begin(takeId, captured)
    if not captured then return nil end
    local file = io.open(filePath(takeId), "w")
    if not file then
        log("replay: could not write %s", filePath(takeId))
        return nil
    end
    local actors = levelstate.write(file, captured)
    local rec = { file = file, origin = captured.origin, timelines = timelinesOf(captured.found) }
    log("replay: opened level: %d actor(s) saved with the take, %d timeline(s) watched (read in %.2f s)", actors,
        #rec.timelines, captured.took)
    return rec
end

-- Where a timeline that played on from pos would be after dt.
local function playedOn(tl, pos, dt, rate, reversing)
    pos = pos + dt * rate * (reversing and -1 or 1)
    if tl.looping and tl.length > 0 then return pos % tl.length end
    return math.max(0, math.min(tl.length, pos))
end

local function apart(tl, a, b)
    local off = math.abs(a - b)
    return tl.looping and math.min(off, tl.length - off) or off
end

function levelstate.sampleRecord(rec, t)
    if not rec or not rec.file then return end
    if t > levelstate.WATCH then levelstate.close(rec) return end
    for _, tl in ipairs(rec.timelines) do
        pcall(function()
            if not (valid(tl.actor) and valid(tl.comp)) then return end
            local playing = tl.comp:IsPlaying()
            local reversing, pos, rate = false, 0, 1
            if playing then reversing, pos, rate = tl.comp:IsReversing(), tl.comp:GetPlaybackPosition(), tl.comp:GetPlayRate() end
            -- One that starts itself again when it ends is never seen stopped: its position jumps.
            local jumped = playing and tl.playing
                and apart(tl, pos, playedOn(tl, tl.pos, t - tl.t, tl.rate, tl.reversing)) > DRIFT * math.max(1, rate)
            if playing ~= (tl.playing or false) or reversing ~= (tl.reversing or false) or jumped then
                rec.file:write(string.format("E\t%.5f\t%s\n", t, tl.name))
                writeKeys(rec.file, readActor(tl.actor, rec.origin))
            end
            tl.playing, tl.reversing, tl.pos, tl.rate, tl.t = playing, reversing, pos, rate, t
        end)
    end
end

function levelstate.close(rec)
    if rec and rec.file then
        rec.file:close()
        rec.file, rec.timelines = nil, nil
    end
end

-- ---------------------------------------------------------------- replaying

-- An empty take and the function that adds a line of a level file to it; other lines are ignored (false).
function levelstate.reader()
    local take = { actors = {}, events = {}, sublevels = {} }
    local keys = nil
    return take, function(line)
        local kind, a, b = line:match("^(%u)\t([^\t]*)\t(.*)$")
        if kind == "A" then
            keys = {}
            take.actors[a] = { class = b, keys = keys }
            take.sublevels[a:match("^[^/]*")] = true
        elseif kind == "O" then
            take.from = { x = tonumber(a), y = tonumber(b) }
        elseif kind == "E" then
            keys = {}
            take.events[#take.events + 1] = { t = tonumber(a), name = b, keys = keys }
        elseif kind == "K" and keys then
            keys[a] = b
        else
            return false
        end
        return true
    end
end

-- nil for a take without the file: it was recorded from a reset level.
function levelstate.load(takeId)
    local file = io.open(filePath(takeId), "r")
    if not file then return nil end
    local take, feed = levelstate.reader()
    for line in file:lines() do feed(line) end
    file:close()
    return next(take.actors) and take or nil
end

-- Puts the freshly reloaded level where the take found it. Returns set (actors), removed, failed (keys), all names.
function levelstate.restore(take, level, origin)
    local live = levelstate.read(level, origin)
    missing, others = {}, nil
    take.live, take.origin = live, origin
    local set, removed, failed = {}, {}, {}
    for name, e in pairs(live) do
        -- A sublevel the take has nothing of was not loaded yet when it started.
        local known = take.actors[name] or not take.sublevels[name:match("^[^/]*")]
        if not known and not e.character and not e.chest and valid(e.actor) then
            if pcall(function() e.actor:K2_DestroyActor() end) then removed[#removed + 1] = name end
        end
    end
    take.held, take.touched = {}, take.touched or {}
    for name, want in pairs(take.actors) do
        local e = live[name]
        if e and e.keys and valid(e.actor) and next(want.keys) then
            local keys, bad = setActor(e.actor, want.keys, e.keys, take)
            if #keys > 0 then set[#set + 1], take.touched[name] = name, true end
            for _, key in ipairs(bad) do failed[#failed + 1] = name .. " " .. key end
        end
    end
    -- Held to the take: timelines of opened actors that ran in its first seconds. A closed door is left to the player.
    for _, tl in ipairs(timelinesOf(live)) do
        local list = {}
        for _, ev in ipairs(take.events) do if ev.name == tl.name and ev.keys[tl.key] then list[#list + 1] = ev end end
        if #list > 0 and take.touched[tl.name] then
            tl.events = list
            take.held[#take.held + 1] = tl
        end
    end
    table.sort(set); table.sort(removed); table.sort(failed)
    others = nil
    return set, removed, failed
end

local function some(list)
    if #list == 0 then return "" end
    local shown = {}
    for i = 1, math.min(#list, LOGGED) do shown[i] = list[i] end
    return ": " .. table.concat(shown, ", ") .. (#list > LOGGED and ", ..." or "")
end

function levelstate.restoreAndLog(take, level, origin, when)
    if not take then return end
    local started = os.clock()
    local ok, set, removed, failed = pcall(levelstate.restore, take, level, origin)
    if not ok then
        log("replay: opened level: NOT put back (%s): %s", when, tostring(set))
        return
    end
    log("replay: opened level (%s, %.2f s): %d actor(s) set%s; %d removed%s; %d value(s) not set%s", when,
        os.clock() - started, #set, some(set), #removed, some(removed), #failed, some(failed))
end

-- Where the recording had a timeline at t: its last recorded change before t, played on. ended: seconds since it ran out.
function levelstate.expected(tl, t)
    local last = nil
    for _, ev in ipairs(tl.events) do if ev.t <= t + 1e-6 then last = ev end end
    if not last then return nil end
    local want = timelineOf(last.keys[tl.key])
    if want.playing then
        local left = want.reversing and want.pos or tl.length - want.pos
        want.pos = playedOn(tl, want.pos, t - last.t, want.rate, want.reversing)
        local ended = t - last.t - left / math.max(1e-6, want.rate)
        if not tl.looping and ended >= 0 then want.playing, want.ended = false, ended end
    end
    return want, last
end

-- A reloaded actor still has its own start-up delays, and none that the opened one was waiting on.
function levelstate.hold(take, t)
    if not take or not take.held then return end
    if t > levelstate.WATCH then take.live = nil return end
    for _, tl in ipairs(take.held) do
        pcall(function()
            if not (valid(tl.actor) and valid(tl.comp)) then return end
            local want, last = levelstate.expected(tl, t)
            if not want then return end
            if tl.placed and want.ended and want.ended < DRIFT then return end -- it may have started again already
            local playing = tl.comp:IsPlaying()
            local off = apart(tl, tl.comp:GetPlaybackPosition(), want.pos)
            local limit = tl.placed and DRIFT * math.max(1, want.rate) or 0
            local turned = playing and want.playing and tl.comp:IsReversing() ~= want.reversing
            -- At a start or an end the two may be a frame apart.
            local stopped = playing ~= want.playing and off > limit
            local missed = want.playing and not playing and (not tl.placed or t - last.t > DRIFT)
            if not (off > limit or turned or stopped or missed) then return end
            -- The values every time: a start-up delay that fired meanwhile has changed them (which way to go next).
            local keys = {}
            for key, text in pairs(last.keys) do if key:sub(1, 2) ~= "t:" and key ~= "@state" then keys[key] = text end end
            setActor(tl.actor, keys, readActor(tl.actor, take.origin), take)
            setTimeline(tl.comp, want)
            if tl.placed then take.corrections = (take.corrections or 0) + 1 end
            tl.placed = true
        end)
    end
end

function levelstate.finish(take)
    if not take or not take.held then return end
    log("replay: opened level: %d moving actor(s) followed the recording for %d s, %d correction(s)", #take.held,
        levelstate.WATCH, take.corrections or 0)
    take.held = nil
end

return levelstate
