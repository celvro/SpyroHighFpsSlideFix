-- Characters' random AI, recorded with a take and fed back in its replays (tools/replay.lua; config
-- REPLAY_NPC_MOVES for extra classes, REPLAY_RANDOM_AI for the generated list in lib/randomstates.lua).
--
-- Why: two parts of the enemy AI are random, and a replay parts from its recording at them even at 30 FPS.
-- Both draw from the CRT rand() (the exe imports rand and srand from the UCRT, one state per thread), which
-- nothing reflected can seed, and Lua cannot call srand.
--   * Wander steering. A Wander state (FalconEnemyStateComponent, State.MovementMode 10) is native steering in
--     FalconEnemyComponent: turn and straight phases of random length (WanderMinTurnTime, ...). Each run's
--     cowleks walked elsewhere, and Spyro's flames and charges missed them (docs/probe.md).
--   * Random next state. A state trigger with bChooseRandomNextState picks the next state from its
--     RandomNextState weights when it fires: the Seashell Shore diving duck, after 3.333 s of Idle, goes to
--     Idle 25, Idle_Alt 25 or Wander 50, so in one run it walks off at 1.9 s and in the next at 5.2, 11.4 or
--     not within the take (docs/findings/npc-stalls.md). 141 classes have such a choice
--     (tools/Scan-RandomStates.ps1, which writes lib/randomstates.lua).
--
-- What the AI hands the movement (measured 2026-12-13, tools/worldexp.lua): every frame it walks, a
-- requested move on the character's CMC, RequestedVelocity aimed past one frame's reach (its length is the
-- walk speed divided by the frame time: 1634 for a 55 units/s cowlek at 30 FPS, 13,700-20,100 for a 66.7
-- units/s duck at ~250) with bHasRequestedVelocity set. Both still hold the request at the probe's
-- end-of-frame loop: the AI ticks after the CMC, and the CMC uses the request in the NEXT frame. So the
-- probe's loop comes between the AI and the movement that uses its choice.
--   * While a covered character is in a Wander state, its request is overwritten with what the recording's AI
--     asked for at the same moment, its length rescaled to this frame's time the way the AI's own is (so the
--     request changes from frame to frame at a high cap, as the game's does; npcwalk's live-request test
--     relies on that). The CMC then accelerates, walks, collides and rounds it as the game does.
--   * When a covered character's AI makes a random choice (it changes state within CHOICE_WINDOW of the
--     recording changing from the same state) and lands on a different option of the same random trigger,
--     it is moved to the recording's choice at once (FalconEnemyComponent.BP_ChangeState_StateComponent,
--     forced immediate), as if the AI had drawn it. A state change that is not a random sibling of the
--     recording's (a hit, a flee, the player coming close) is the game's own and is left alone, and so is
--     the time a state is left: only the outcome of a draw is fed, never when the trigger fires.
-- Every other state (a hit, a flee, a launch) is left to the game.
--
-- Files:
--   replay_<take>_npcmoves.csv   written while recording: "t,name,state,h,qx,qy,qz,sn", one row per covered
--                                character per frame (t as in the take's other files; state = the current
--                                state component's name; h = bHasRequestedVelocity; q = RequestedVelocity;
--                                sn = the state's own name, GetStateName, which the triggers choose by)
--   older takes                  no sn column: moves are fed, choices are not. Takes with no file: moves
--                                derived from replay_<take>_ref_actors.csv (the request of frame k is the
--                                velocity of frame k+1, scaled past a frame's reach), fed only in a Wander state.
--
-- Log lines: "replay: npc moves: ..." (what was recorded or read, each fed choice, and at the end how many
-- frames and choices were fed).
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
local GRID_STEP = 1 / 32    -- position step on the 300,000 grid every level streams onto (docs/probe.md)

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function nameOf(o) return o:GetFName():ToString() end

-- ------------------------------------------------------------------ which characters

-- Per class (keyed by the class object's address, reset per run): covered or not, and the random
-- trigger option sets of the class and every class it inherits from ({ [stateName] = true } each).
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

-- Two state names one random trigger of the character chooses between.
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

-- Every living covered character: { actor, cmc (or nil), fe, name, info }. One object-array walk.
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

-- The character's current state component, its component name, whether it is a Wander state, the state's
-- own name (what random triggers choose by), and whether it entered a state this frame. Cached until the state
-- component changes. A re-entry of the same state (a random trigger drawing the state it is in: the duck's
-- Idle to Idle) changes no component, so in a state holding a random trigger the state's time is read too
-- (FalconEnemyComponent.GetCurrentStateTime, one call): a time that went back is a new entry.
-- e.entries counts the entries.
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

-- ------------------------------------------------------------------ recording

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

-- A per-frame error turns the module off for the run (logged once) instead of breaking the replay.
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

-- ------------------------------------------------------------------ reading

local function split(line)
    local f = {}
    for v in (line .. ","):gmatch("([^,]*),") do f[#f + 1] = v end
    return f
end

-- The recorded rows per name, and each character's state changes ({ t, from, to } by state name) when the
-- file has the sn column.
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

-- Older takes: requests derived from the recorded character trace.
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

-- ------------------------------------------------------------------ replaying

-- Every state component of the characters in `list`, by owner and state name: one object-array walk, before
-- the run starts, so a fed choice costs no lookup.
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
        -- the drawn state's AI already wrote this frame's request (a Wander step), which the movement would
        -- use next frame: drop it, so the forced state starts clean (the forced state's AI writes its own)
        if e.cmc then
            local q = st.request
            q.X, q.Y, q.Z = 0, 0, 0
            e.cmc.RequestedVelocity = q
            e.cmc.bHasRequestedVelocity = false
        end
        -- absorb the forced entry, so it is not taken for the AI's next draw
        local _, _, _, short = currentState(e)
        e.lastShort = short
    end
    if st.logged < CHOICE_LOG then
        st.logged = st.logged + 1
        log("replay: npc moves: %s chose %s at %.2f s, %s the take's %s", e.name, from, t, ok and "fed" or "could not feed", to)
    end
end

-- A random choice the replay made differently from the recording: the replay's state changed from 'from' to
-- 'now' at t. The replay's state changes are paired with the recording's in order (e.cursor): the next
-- recorded change, when it leaves the same state, is the same draw, however far its time has drifted (a
-- replay's AI timers can run a few frames apart from the recording's from the start, and each state can end
-- a frame later at 30 FPS than at a high cap). When it leaves another state (the replay went its own way: a
-- hit, the player coming close), the pairing resyncs on the next recorded change from 'from' within
-- CHOICE_WINDOW, and nothing is fed when there is none. A pair that drew different options of one random
-- trigger is fed the recording's.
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

-- At the end of the replayed frame whose trace time is `t` (the probe's loop, after the AI, before the next
-- frame's movement): fed choices first, then each covered character in a Wander state gets the request the
-- recording had at t.
local function feed(st, t, dt)
    local limit = t + dt * 0.5
    local q = st.request
    for _, e in ipairs(st.list) do
        if not e.gone then
            if e.actor:IsValid() and e.fe:IsValid() and (e.cmc == nil or e.cmc:IsValid()) then
                local _, name, wander, short, entered = currentState(e)
                if e.lastShort == nil then
                    e.lastShort = short
                    -- the take starts on one option of a random trigger and the replay on another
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
                -- Above the framerate where the fix mod's npcwalk corrects this character's walk, its wander is not
                -- fed: both mods run once a frame from LoopInGameThreadAfterFrames and the fix mod loads first, so
                -- npcwalk would correct the walk for the AI's own request and this would then swap in another
                -- direction (the diving duck at ~200 FPS: 20-51 units/s after 0.5 s and top speeds of 49-67, against
                -- 43-51 and 67 every time without the wander fed, 2026-12-13). The choices are still fed.
                local feedWander = true
                if e.cmc and dt > 0 then
                    if e.walkCap == nil then
                        local ok, a = pcall(function() return e.cmc.MaxAcceleration end)
                        e.walkCap = (ok and type(a) == "number" and a > 0) and math.sqrt(2 * GRID_STEP * a) or false
                    end
                    -- npcwalk's rule: a frame's move from rest, a dt^2, under two position steps
                    if e.walkCap and 1 / dt > e.walkCap / (2 * GRID_STEP) then
                        feedWander = false
                        if not e.capLogged then
                            e.capLogged = true
                            log("replay: npc moves: %s's wander not fed above %.0f FPS (npcwalk corrects it there)", e.name, e.walkCap / (2 * GRID_STEP))
                        end
                    end
                end
                if e.cmc and row and row.t <= limit + dt then
                    if feedWander and wander and not row.skip and (row.state == nil or row.state == name) then
                        -- the AI's request is the walk speed over the frame time: rescale the recorded one
                        local nextRow = rows[e.i + 1]
                        local rowDt = nextRow and (nextRow.t - row.t) or dt
                        local scale = (rowDt > 0 and dt > 0) and rowDt / dt or 1
                        if scale < 0.05 then scale = 0.05 elseif scale > 20 then scale = 20 end
                        -- between two recorded frames of the same walk, the direction in between (the AI steers
                        -- every frame; holding one 30 FPS frame's direction for several frames turns in steps,
                        -- and each step costs the walk speed through the CMC's turning friction)
                        local x, y, z = row.x, row.y, row.z
                        if nextRow and nextRow.h and row.h and rowDt > 0 and nextRow.state == row.state then
                            local a = (t - row.t) / rowDt
                            if a > 0 then
                                if a > 1 then a = 1 end
                                x, y, z = x + (nextRow.x - x) * a, y + (nextRow.y - y) * a, z + (nextRow.z - z) * a
                            end
                        end
                        q.X, q.Y, q.Z = x * scale, y * scale, z * scale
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
