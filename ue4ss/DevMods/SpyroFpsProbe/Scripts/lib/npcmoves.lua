-- Records characters' random AI with a take (wander moves, random next states) and feeds it back in replays:
-- docs/findings/replay-world-state.md. The AI's request is used in the NEXT frame's movement, so the probe's loop can overwrite it.
local log = require("lib.log")
local paths = require("lib.paths")
local NONE = { random = {}, wander = {} }
local okRs, generated = pcall(require, "lib.randomstates")
if not okRs then generated = NONE end
local randomstates = generated -- the table in use this run (NONE when REPLAY_RANDOM_AI is off)

local npcmoves = {}

local WANDER = 10          -- EFalconMovementMode::Wander
local WALK_LIMIT = 80      -- a derived row faster than this is a launch or a knockback, not a wander step
local REACH = 30           -- derived requests: velocity * this (the AI asks for several frames' reach)
local CHOICE_WINDOW = 1.5  -- seconds: the farthest apart a replayed and a recorded state change are paired
local CHOICE_LOG = 20      -- fed choices logged per run
local GRID_STEP = 1 / 32   -- position step on the 300,000 grid every level streams onto

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function nameOf(o) return o:GetFName():ToString() end

-- By class address, reset per run: is it covered, and which states can each of its random triggers choose.
local classInfo = {}

local function infoFor(actor, extra)
    local cls = actor:GetClass()
    local key = cls:GetAddress()
    local info = classInfo[key]
    if info then return info end
    info = { covered = false, sets = {}, sources = {} }
    local c, guard = cls, 0
    while valid(c) and guard < 32 do
        local n = nameOf(c)
        if extra[n] or randomstates.wander[n] then info.covered = true end
        local r = randomstates.random[n]
        if r then
            info.covered = true
            for _, s in ipairs(r) do
                local set = {}
                for opt in s:gmatch("[^,]+") do set[opt] = true end
                info.sets[#info.sets + 1] = set
            end
        end
        for _, src in ipairs(randomstates.sources and randomstates.sources[n] or {}) do info.sources[src] = true end
        c = c:GetSuperStruct()
        guard = guard + 1
    end
    classInfo[key] = info
    return info
end

-- Can one random trigger of the character choose either state?
local function siblings(info, a, b)
    for _, set in ipairs(info.sets) do
        if set[a] and set[b] then return true end
    end
    return false
end

local function extraSet(classes)
    local set = {}
    for _, c in ipairs(classes or {}) do set[c] = true end
    return set
end

-- Every living covered character, from one object-array walk.
local function collect(classes, useTable)
    classInfo = {}
    local extra = extraSet(classes)
    randomstates = useTable and generated or NONE
    local list = {}
    for _, fe in ipairs(FindAllOf("FalconEnemyComponent") or {}) do
        local ok, e = pcall(function()
            if not fe:IsValid() then return nil end
            local actor = fe:GetOuter()
            if not valid(actor) then return nil end
            local name = nameOf(actor)
            if name:match("^Default__") or name:match("_GEN_VARIABLE$") then return nil end
            local info = infoFor(actor, extra)
            if not info.covered then return nil end
            local cmc = actor.CharacterMovement
            return { actor = actor, cmc = valid(cmc) and cmc or nil, fe = fe, name = name, info = info }
        end)
        if ok and e then list[#list + 1] = e end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- The state component, its name, is it a Wander state, the state's own name, and was it entered this frame.
-- A trigger that draws the state it is in changes no component: there the state's time going back shows the entry.
local function currentState(e)
    local cur = e.fe.CurrentState
    if not valid(cur) then return nil, "", false, "", false end
    local address = cur:GetAddress()
    local entered = false
    if e.stateAddress ~= address then
        e.stateAddress = address
        e.stateName = nameOf(cur)
        local ok, mode = pcall(function() return cur.State.MovementMode end)
        e.stateWander = ok and mode == WANDER
        local okn, sn = pcall(function() return cur:GetStateName():ToString() end)
        e.stateShort = okn and sn or e.stateName
        e.stateTime = nil
        entered = true
    end
    if e.info.sources[e.stateName] then
        local ok, time = pcall(function() return e.fe:GetCurrentStateTime() end)
        if ok and type(time) == "number" then
            if e.stateTime and time < e.stateTime - 1e-4 then entered = true end
            e.stateTime = time
        end
    end
    if entered then e.entries = (e.entries or 0) + 1 end
    return cur, e.stateName, e.stateWander, e.stateShort, entered
end

function npcmoves.openRecord(path, classes, useTable)
    local list = collect(classes, useTable)
    if #list == 0 then return nil end
    local file = io.open(path, "w")
    if not file then
        log("replay: npc moves: could not open %s", path)
        return nil
    end
    file:write("t,name,state,h,qx,qy,qz,sn,k\n")
    log("replay: npc moves: recording %d character(s) -> %s", #list, path)
    return { file = file, list = list }
end

local function sampleRecord(st, t)
    for _, e in ipairs(st.list) do
        if not e.gone then
            if e.actor:IsValid() and e.fe:IsValid() and (e.cmc == nil or e.cmc:IsValid()) then
                local _, name, _, short = currentState(e)
                local h, qx, qy, qz = 0, 0, 0, 0
                if e.cmc then
                    local q = e.cmc.RequestedVelocity
                    h, qx, qy, qz = e.cmc.bHasRequestedVelocity and 1 or 0, q.X, q.Y, q.Z
                end
                st.file:write(string.format("%.5f,%s,%s,%d,%.3f,%.3f,%.3f,%s,%d\n", t, e.name, name, h, qx, qy, qz, short, e.entries or 0))
            else
                e.gone = true
            end
        end
    end
end

-- A per-frame error turns the module off for the run instead of breaking the replay.
local function guarded(fn, what)
    return function(st, ...)
        if not st or st.failed then return end
        local ok, err = pcall(fn, st, ...)
        if not ok then
            st.failed = true
            log("replay: npc moves: %s failed, off for this run: %s", what, tostring(err))
        end
    end
end
npcmoves.sampleRecord = guarded(sampleRecord, "recording")

function npcmoves.closeRecord(st)
    if st then st.file:close() end
end

local function split(line)
    local f = {}
    for v in (line .. ","):gmatch("([^,]*),") do f[#f + 1] = v end
    return f
end

-- Rows per character, and its state changes ({ t, from, to }) when the take recorded them.
function npcmoves.parseRecorded(lines)
    local data = {}
    for line in lines do
        local f = split(line)
        local t = tonumber(f[1])
        if t and #f >= 7 then
            local name = f[2]
            local d = data[name]
            if not d then d = { rows = {}, changes = {} } data[name] = d end
            local sn = f[8]
            if sn == "" then sn = nil end
            local prev = d.rows[#d.rows]
            d.rows[#d.rows + 1] = { t = t, state = f[3], h = f[4] == "1", x = tonumber(f[5]), y = tonumber(f[6]), z = tonumber(f[7]), sn = sn }
            local k = tonumber(f[9])
            d.rows[#d.rows].k = k
            local changed = prev and prev.sn and sn and ((k and prev.k and k ~= prev.k) or (not k and prev.sn ~= sn))
            if changed then
                d.changes[#d.changes + 1] = { t = t, from = prev.sn, to = sn }
            end
            if sn and not d.initial then d.initial = sn end
        end
    end
    return data
end

local function readRecorded(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local data = npcmoves.parseRecorded(file:lines())
    file:close()
    return data
end

-- Takes without a npcmoves file: frame k's request is frame k+1's velocity.
local function readDerived(path, classes)
    local file = io.open(path, "r")
    if not file then return nil end
    local want, names = extraSet(classes), {}
    local raw = {}
    for line in file:lines() do
        if line:sub(1, 8) == "# actor," then
            local name, class = line:match("^# actor,([^,]*),([^,]*)")
            if name and want[class] then names[name] = true end
        elseif line:sub(1, 2) ~= "t," then
            local t, name, rest = line:match("^([^,]*),([^,]*),(.*)$")
            if name and names[name] then
                local _, _, _, vx, vy, vz, mode = rest:match("^([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*)")
                local r = raw[name]
                if not r then r = {} raw[name] = r end
                r[#r + 1] = { t = tonumber(t), vx = tonumber(vx) or 0, vy = tonumber(vy) or 0, vz = tonumber(vz) or 0,
                              mode = tonumber(mode) or 0 }
            end
        end
    end
    file:close()
    local data = {}
    for name, r in pairs(raw) do
        local rows = {}
        for k = 1, #r - 1 do
            local n = r[k + 1]
            local speed = math.sqrt(n.vx * n.vx + n.vy * n.vy)
            local walking = (n.mode == 1 or n.mode == 2) and speed > 1 and speed < WALK_LIMIT
            rows[k] = { t = r[k].t, state = nil, h = walking,
                        x = n.vx * REACH, y = n.vy * REACH, z = 0, skip = not walking and speed >= WALK_LIMIT }
        end
        data[name] = { rows = rows, changes = {} }
    end
    return data
end

-- What the take's AI did, per character name, and where it came from ("recorded" / "derived"), or nil.
function npcmoves.read(takeId, classes)
    local recorded = readRecorded(string.format("%s\\replay_%s_npcmoves.csv", paths.modDir, takeId))
    if recorded then return recorded, "recorded" end
    if not classes or #classes == 0 then return nil end
    local derived = readDerived(string.format("%s\\replay_%s_ref_actors.csv", paths.modDir, takeId), classes)
    if derived then return derived, "derived from the recorded character trace" end
    return nil
end

-- Every state component by owner and state name, looked up once so that feeding a choice costs no search.
local function mapStates(list)
    local byActor = {}
    for _, e in ipairs(list) do byActor[e.actor:GetAddress()] = e end
    for _, c in ipairs(FindAllOf("FalconEnemyStateComponent") or {}) do
        pcall(function()
            if not c:IsValid() then return end
            local owner = c:GetOuter()
            if not valid(owner) then return end
            local e = byActor[owner:GetAddress()]
            if not e then return end
            local sn = c:GetStateName():ToString()
            e.states = e.states or {}
            e.states[sn] = c
        end)
    end
end

function npcmoves.openPlay(data, source, classes, useTable)
    if not data then return nil end
    local list, choices, chooser = {}, 0, false
    for _, e in ipairs(collect(classes, useTable)) do
        local d = data[e.name]
        if d and #d.rows > 0 then
            e.rows, e.i, e.fed, e.mismatch, e.chosen = d.rows, 1, 0, 0, 0
            e.changes, e.initial = d.changes or {}, d.initial
            if #e.info.sets == 0 then e.changes, e.initial = {}, nil end
            choices = choices + #e.changes
            chooser = chooser or #e.info.sets > 0
            list[#list + 1] = e
        end
    end
    if chooser then mapStates(list) end
    log("replay: npc moves: feeding %d character(s) the take's wander moves and random choices (%s; %d recorded state changes)",
        #list, source, choices)
    return { list = list, request = { X = 0, Y = 0, Z = 0 }, logged = 0 }
end

-- Puts the character into the recording's choice `to` at once.
local function choose(st, e, to, from, t)
    local comp = e.states and e.states[to]
    local ok = false
    if valid(comp) then
        ok = pcall(function() e.fe:BP_ChangeState_StateComponent(comp, true) end)
    end
    if ok then
        e.chosen = e.chosen + 1
        -- The drawn state's AI has already asked for its first step: drop it.
        if e.cmc then
            local q = st.request
            q.X, q.Y, q.Z = 0, 0, 0
            e.cmc.RequestedVelocity = q
            e.cmc.bHasRequestedVelocity = false
        end
        -- The forced entry is not the AI's next draw.
        local _, _, _, short = currentState(e)
        e.lastShort = short
    end
    if st.logged < CHOICE_LOG then
        st.logged = st.logged + 1
        log("replay: npc moves: %s chose %s at %.2f s, %s the take's %s", e.name, from, t, ok and "fed" or "could not feed", to)
    end
end

-- Pairs the replay's state changes with the recording's in order, since AI timers drift apart by some frames,
-- and feeds the recording's choice when one trigger drew another option.
local function checkChoice(st, e, from, now, t)
    local changes = e.changes
    local k = e.cursor or 1
    local c = changes[k]
    if not (c and c.from == from and math.abs(c.t - t) <= CHOICE_WINDOW * 4) then
        c = nil
        for j = k, #changes do
            local cj = changes[j]
            if cj.t > t + CHOICE_WINDOW then break end
            if cj.from == from and math.abs(cj.t - t) <= CHOICE_WINDOW then c, k = cj, j break end
        end
    end
    if not c then return false end
    e.cursor = k + 1
    if c.to ~= now and siblings(e.info, c.to, now) then
        choose(st, e, c.to, now, t)
        return true
    end
    return false
end

-- The fix mod's npcwalk runs before this loop and steers for the AI's own request. A walker it tracks for the whole walk
-- (it never counts as cruising) would be pulled between the two, so its wander is left alone.
local function steeredByFix(e, dt)
    if e.slowAccel == nil then
        local a = e.cmc.MaxAcceleration
        e.slowAccel = type(a) == "number" and a > 0 and a or false
    end
    if not e.slowAccel or e.slowAccel * dt * dt >= GRID_STEP / 2 then return false end
    if not e.capLogged then
        e.capLogged = true
        log("replay: npc moves: %s's wander not fed above %.0f FPS (npcwalk steers it there)", e.name,
            math.sqrt(2 * e.slowAccel / GRID_STEP))
    end
    return true
end

-- Call at the end of the replayed frame whose trace time is `t`.
local function feed(st, t, dt)
    local limit = t + dt * 0.5
    local q = st.request
    for _, e in ipairs(st.list) do
        if not e.gone then
            if e.actor:IsValid() and e.fe:IsValid() and (e.cmc == nil or e.cmc:IsValid()) then
                local _, name, wander, short, entered = currentState(e)
                if e.lastShort == nil then
                    e.lastShort = short
                    -- The take starts on one option of a random trigger and the replay on another.
                    if e.initial and e.initial ~= short and siblings(e.info, e.initial, short) then
                        choose(st, e, e.initial, short, t)
                        _, name, wander = currentState(e)
                    end
                elseif entered then
                    local from = e.lastShort
                    e.lastShort = short
                    if #e.changes > 0 and checkChoice(st, e, from, short, t) then _, name, wander = currentState(e) end
                end
                local rows = e.rows
                while e.i < #rows and rows[e.i + 1].t <= limit do e.i = e.i + 1 end
                local row = rows[e.i]
                if e.cmc and row and row.t <= limit + dt then
                    if wander and not row.skip and not steeredByFix(e, dt) and (row.state == nil or row.state == name) then
                        -- The AI's request is its walk speed over the frame time.
                        local nextRow = rows[e.i + 1]
                        local rowDt = nextRow and (nextRow.t - row.t) or dt
                        local scale = (rowDt > 0 and dt > 0) and rowDt / dt or 1
                        if scale < 0.05 then scale = 0.05 elseif scale > 20 then scale = 20 end
                        q.X, q.Y, q.Z = row.x * scale, row.y * scale, row.z * scale
                        e.cmc.RequestedVelocity = q
                        e.cmc.bHasRequestedVelocity = row.h
                        e.fed = e.fed + 1
                    elseif row.state ~= nil and row.state ~= name then
                        e.mismatch = e.mismatch + 1
                    end
                end
            else
                e.gone = true
            end
        end
    end
end

npcmoves.feed = guarded(feed, "feeding")

function npcmoves.closePlay(st)
    if not st then return end
    local parts = {}
    for _, e in ipairs(st.list) do
        if e.fed > 0 or e.chosen > 0 or e.mismatch > 0 then
            parts[#parts + 1] = string.format("%s %d%s%s", e.name, e.fed,
                e.chosen > 0 and string.format(" (%d choices)", e.chosen) or "",
                e.mismatch > 0 and string.format(" (%d in another state)", e.mismatch) or "")
        end
    end
    if #parts > 0 then log("replay: npc moves: frames fed: %s", table.concat(parts, ", ")) end
end

-- For tools/tests/npcmoves_test.lua.
npcmoves._siblings = siblings
npcmoves._feed = feed
npcmoves._setTable = function(t) generated = t end

return npcmoves
