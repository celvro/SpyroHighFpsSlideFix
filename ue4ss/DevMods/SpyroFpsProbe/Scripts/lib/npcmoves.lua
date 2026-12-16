-- Records wanderers' random moves with a take and feeds them back: docs/findings/replay-world-state.md.
-- The AI's request is used in the NEXT frame's movement, so the end-of-frame loop can overwrite it.
local log = require("lib.log")
local paths = require("lib.paths")

local npcmoves = {}

local WANDER = 10          -- EFalconMovementMode::Wander
local WALK_LIMIT = 80      -- a derived row faster than this is a launch or a knockback, not a wander step
local REACH = 30           -- derived requests: velocity * this (the AI asks for several frames' reach)

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function wanted(classes)
    local set = {}
    for _, c in ipairs(classes or {}) do set[c] = true end
    return set
end

-- Every living character of the listed classes: { actor, cmc, fe, name }.
local function collect(classes)
    local list = {}
    for _, class in ipairs(classes or {}) do
        for _, actor in ipairs(FindAllOf(class) or {}) do
            local ok, e = pcall(function()
                if not actor:IsValid() then return nil end
                local name = actor:GetFName():ToString()
                if name:match("^Default__") then return nil end
                local fe, cmc = actor.FalconEnemy, actor.CharacterMovement
                if not (valid(fe) and valid(cmc)) then return nil end
                return { actor = actor, cmc = cmc, fe = fe, name = name }
            end)
            if ok and e then list[#list + 1] = e end
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- The character's current state component, its name and whether it is a Wander state.
local function currentState(e)
    local cur = e.fe.CurrentState
    if not valid(cur) then return nil, "", false end
    local address = cur:GetAddress()
    if e.stateAddress ~= address then
        e.stateAddress = address
        e.stateName = cur:GetFName():ToString()
        local ok, mode = pcall(function() return cur.State.MovementMode end)
        e.stateWander = ok and mode == WANDER
    end
    return cur, e.stateName, e.stateWander
end

function npcmoves.openRecord(path, classes)
    if not classes or #classes == 0 then return nil end
    local list = collect(classes)
    if #list == 0 then return nil end
    local file = io.open(path, "w")
    if not file then
        log("replay: npc moves: could not open %s", path)
        return nil
    end
    file:write("t,name,state,h,qx,qy,qz\n")
    log("replay: npc moves: recording %d character(s) -> %s", #list, path)
    return { file = file, list = list }
end

local function sampleRecord(st, t)
    for _, e in ipairs(st.list) do
        if not e.gone then
            if e.actor:IsValid() and e.cmc:IsValid() and e.fe:IsValid() then
                local _, name = currentState(e)
                local q = e.cmc.RequestedVelocity
                st.file:write(string.format("%.5f,%s,%s,%d,%.3f,%.3f,%.3f\n", t, e.name, name,
                    e.cmc.bHasRequestedVelocity and 1 or 0, q.X, q.Y, q.Z))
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

local function readRecorded(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local data = {}
    for line in file:lines() do
        local t, name, state, h, qx, qy, qz = line:match("^([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*)$")
        t = tonumber(t)
        if t then
            local d = data[name]
            if not d then d = { rows = {} } data[name] = d end
            d.rows[#d.rows + 1] = { t = t, state = state, h = h == "1", x = tonumber(qx), y = tonumber(qy), z = tonumber(qz) }
        end
    end
    file:close()
    return data
end

-- Takes without a npcmoves file: frame k's request is frame k+1's velocity.
local function readDerived(path, classes)
    local file = io.open(path, "r")
    if not file then return nil end
    local want, names = wanted(classes), {}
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
        data[name] = { rows = rows }
    end
    return data
end

-- What the take's AI asked for, per character name, and where it came from ("recorded" / "derived"), or nil.
function npcmoves.read(takeId, classes)
    if not classes or #classes == 0 then return nil end
    local recorded = readRecorded(string.format("%s\\replay_%s_npcmoves.csv", paths.modDir, takeId))
    if recorded then return recorded, "recorded" end
    local derived = readDerived(string.format("%s\\replay_%s_ref_actors.csv", paths.modDir, takeId), classes)
    if derived then return derived, "derived from the recorded character trace" end
    return nil
end

function npcmoves.openPlay(data, source, classes)
    if not data then return nil end
    local list = {}
    for _, e in ipairs(collect(classes)) do
        local d = data[e.name]
        if d and #d.rows > 0 then
            e.rows, e.i, e.fed, e.mismatch = d.rows, 1, 0, 0
            list[#list + 1] = e
        end
    end
    log("replay: npc moves: feeding %d character(s) the take's wander moves (%s)", #list, source)
    return { list = list, request = { X = 0, Y = 0, Z = 0 } }
end

-- Call at the end of the replayed frame whose trace time is `t`.
local function feed(st, t, dt)
    local limit = t + dt * 0.5
    local q = st.request
    for _, e in ipairs(st.list) do
        if not e.gone then
            if e.actor:IsValid() and e.cmc:IsValid() and e.fe:IsValid() then
                local rows = e.rows
                while e.i < #rows and rows[e.i + 1].t <= limit do e.i = e.i + 1 end
                local row = rows[e.i]
                if row and row.t <= limit + dt then
                    local _, name, wander = currentState(e)
                    if wander and not row.skip and (row.state == nil or row.state == name) then
                        q.X, q.Y, q.Z = row.x, row.y, row.z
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
        parts[#parts + 1] = string.format("%s %d%s", e.name, e.fed, e.mismatch > 0 and string.format(" (%d in another state)", e.mismatch) or "")
    end
    if #parts > 0 then log("replay: npc moves: frames fed: %s", table.concat(parts, ", ")) end
end

return npcmoves
