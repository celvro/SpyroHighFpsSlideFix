-- Usage (where a replay run first parts from its recording: a stop, fall or teleport only one has, the gap, other
-- characters, text boxes; pure Lua, tested by tools/tests/divergence_test.lua):
--   local d = divergence.new(refRows)        -- rows: { t, x, y, z, speed, mode } of the recording (_ref.csv)
--   local events = divergence.step(d, t, x, y, z, speed, mode)  -- each frame of the run; returns new events or nil
--   divergence.first(d)                      -- the earliest event that counts as parting, or nil
--   divergence.describe(e)                   -- one line for the log, the overlay and the run summary
local divergence = {}

local TELEPORT = 200        -- units in one frame: a teleport (a respawn, a transporter), never a move
local STOP_FROM = 250       -- a stop is a speed at or above this...
local STOP_TO = 40          -- ...falling under this...
local STOP_WITHIN = 0.15    -- ...within this many seconds (a wall, an enemy, a ledge)
local FALL_MODE = 3         -- EMovementMode Falling
local FALL_DROP = 150       -- a fall is a Falling stretch that ends this far below where it began
local FREEFALL = 1.0         -- seconds falling while the recording, MATCH either way, is on the ground
local MATCH = 0.4           -- seconds either way an event of the run may be from the recording's and still match
local GAPS = { 25, 100, 500 }
local PARTING_GAP = 100     -- a gap this big counts as parting when no event came first

-- Event finders over one trace, fed a frame at a time: stops, falls and teleports as { kind, t, ... }.
local function newFinder()
    return { speeds = {}, fallFrom = nil, prev = nil }
end

local function findEvents(f, t, x, y, z, speed, mode, out)
    local prev = f.prev
    if prev then
        local dx, dy, dz = x - prev.x, y - prev.y, z - prev.z
        local jump = math.sqrt(dx * dx + dy * dy + dz * dz)
        if jump > TELEPORT then out[#out + 1] = { kind = "teleport", t = t, size = jump } end
    end
    -- Stops: the top speed of the last STOP_WITHIN seconds against now.
    local speeds = f.speeds
    speeds[#speeds + 1] = { t = t, v = speed }
    while #speeds > 1 and speeds[1].t < t - STOP_WITHIN do table.remove(speeds, 1) end
    local top = 0
    for _, s in ipairs(speeds) do if s.v > top then top = s.v end end
    if speed < STOP_TO and top >= STOP_FROM and not f.stopped then
        f.stopped = true
        out[#out + 1] = { kind = "stop", t = t, from = top }
    elseif speed >= STOP_FROM then
        f.stopped = false
    end
    -- Falls: a Falling stretch that ends FALL_DROP below its start (a jump that lands where it left is no fall).
    if mode == FALL_MODE then
        if not f.fallFrom then f.fallFrom = { t = t, z = z, low = z } end
        if z < f.fallFrom.low then f.fallFrom.low = z end
        if not f.fallFrom.counted and f.fallFrom.z - f.fallFrom.low >= FALL_DROP then
            f.fallFrom.counted = true
            out[#out + 1] = { kind = "fall", t = f.fallFrom.t, drop = f.fallFrom.z - f.fallFrom.low }
        end
    else
        f.fallFrom = nil
    end
    f.prev = { x = x, y = y, z = z }
end

function divergence.new(refRows)
    local d = { ref = refRows or {}, i = 1, refEvents = {}, matched = {}, reported = {}, events = {}, gapsSeen = {}, maxGap = 0 }
    local f, list = newFinder(), d.refEvents
    for _, r in ipairs(d.ref) do
        if r.x and r.y and r.z then findEvents(f, r.t, r.x, r.y, r.z, r.speed or 0, r.mode or 0, list) end
    end
    d.runFinder = newFinder()
    -- The recording's Falling stretches, widened by MATCH, for the freefall check.
    d.refFalls, d.fallI = {}, 1
    for _, r in ipairs(d.ref) do
        if r.mode == FALL_MODE then
            local last = d.refFalls[#d.refFalls]
            if last and r.t - last.to <= 2 * MATCH then last.to = r.t + MATCH
            else d.refFalls[#d.refFalls + 1] = { from = r.t - MATCH, to = r.t + MATCH } end
        end
    end
    return d
end

-- The recording's position at t, interpolated between its frames.
local function refAt(d, t)
    local ref = d.ref
    if #ref == 0 then return nil end
    while d.i < #ref and ref[d.i + 1].t <= t do d.i = d.i + 1 end
    local a, b = ref[d.i], ref[math.min(d.i + 1, #ref)]
    if not (a.x and b.x) then return nil end
    local k = (b.t > a.t) and math.max(0, math.min(1, (t - a.t) / (b.t - a.t))) or 0
    -- Never between the two ends of a teleport.
    if (b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2 > TELEPORT * TELEPORT then k = 0 end
    return a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k, a.z + (b.z - a.z) * k
end

local function claim(list, used, kind, t)
    for i, e in ipairs(list) do
        if not used[i] and e.kind == kind and math.abs(e.t - t) <= MATCH then
            used[i] = true
            return e
        end
    end
end

local HITCH = 0.1            -- seconds: a frame this long while Spyro moves is a stall, after which nothing compares

-- dt (optional): the frame that just ran.
function divergence.step(d, t, x, y, z, speed, mode, dt)
    local new = {}
    local mine = {}
    if dt and dt > HITCH and not d.hitchSeen and ((speed or 0) > 50 or mode == FALL_MODE) then
        d.hitchSeen = true
        local e = { kind = "hitch", t = t, dt = dt }
        d.events[#d.events + 1] = e
        new[#new + 1] = e
    end
    findEvents(d.runFinder, t, x, y, z, speed or 0, mode or 0, mine)
    -- Freefall: falling on and on where the recording stood (a misplaced start, a missed ledge). A recorded fall
    -- near the same time does not excuse a much longer one.
    while d.fallI <= #d.refFalls and d.refFalls[d.fallI].to < t do d.fallI = d.fallI + 1 end
    local stretch = d.refFalls[d.fallI]
    local refFalling = stretch and stretch.from <= t
    if mode == FALL_MODE and not refFalling and #d.ref > 0 then
        d.freeFrom = d.freeFrom or t
        if not d.freefallSeen and t - d.freeFrom >= FREEFALL then
            d.freefallSeen = true
            new[#new + 1] = { kind = "freefall", t = d.freeFrom, side = "run", secs = t - d.freeFrom, z = z }
        end
    else
        d.freeFrom = nil
    end
    for _, e in ipairs(mine) do
        if e.kind == "teleport" then d.lastTeleport = t end
        -- Teleports both had are the game (a transporter, a reset the take also had); one-sided ones are a finding.
        if not claim(d.refEvents, d.matched, e.kind, e.t) then
            e.side = "run"
            new[#new + 1] = e
        end
    end
    -- The recording's events the run has not matched within MATCH: it went on where the recording stopped, fell...
    for i, e in ipairs(d.refEvents) do
        if not d.matched[i] and not d.reported[i] and t > e.t + MATCH then
            d.reported[i] = true
            new[#new + 1] = { kind = e.kind, t = e.t, side = "recording", size = e.size, from = e.from, drop = e.drop, at = t }
        end
    end
    local rx, ry, rz = refAt(d, t)
    -- Around a teleport the two land a frame apart: the gap waits until both are through it.
    local nearTeleport = d.lastTeleport and t - d.lastTeleport <= MATCH
    for _, e in ipairs(d.refEvents) do
        if e.kind == "teleport" and math.abs(e.t - t) <= MATCH then nearTeleport = true break end
        if e.t > t + MATCH then break end
    end
    if rx and not nearTeleport then
        local gap = math.sqrt((x - rx) ^ 2 + (y - ry) ^ 2 + (z - rz) ^ 2)
        if gap > d.maxGap then d.maxGap = gap end
        for _, g in ipairs(GAPS) do
            if gap > g and not d.gapsSeen[g] then
                d.gapsSeen[g] = true
                new[#new + 1] = { kind = "gap", t = t, size = g, gap = gap }
            end
        end
    end
    for _, e in ipairs(new) do d.events[#d.events + 1] = e end
    return #new > 0 and new or nil
end

-- ---------------------------------------------------------------- other characters
local ACTOR_MOVE = 30        -- speed (units/s) at which a character counts as moving
local ACTOR_MOVE_DIST = 100  -- ...and only a move that covers this much within ACTOR_MATCH counts (not a twitch)
local ACTOR_MATCH = 1.0      -- seconds a character's move or death may be late in the run and still match

-- From the recording's _actors.csv (a table of lines or a lines iterator): per character its first real move and its
-- death, and who was there.
function divergence.readActors(lines)
    local chars, rows = {}, {}
    local deathsLogged = false
    local nextLine = lines
    if type(lines) == "table" then
        local i = 0
        nextLine = function() i = i + 1 return lines[i] end
    end
    for line in nextLine do
        local name, class, alive = line:match("^# actor,([^,]*),([^,]*),(%a+)")
        if name then
            chars[name] = { name = name, class = class, alive = alive == "alive" }
        elseif line:find("# deaths,on", 1, true) then
            deathsLogged = true
        else
            local dt, dname = line:match("^# death,([^,]*),([^,]*),")
            if dt and chars[dname] and not chars[dname].deadAt then chars[dname].deadAt = tonumber(dt) end
            local t, n, x, y, _, vx, vy = line:match("^([%d.]+),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*)")
            local c = n and chars[n]
            if c and not c.moveAt then
                t, x, y, vx, vy = tonumber(t), tonumber(x), tonumber(y), tonumber(vx), tonumber(vy)
                local list = rows[n] or {}
                rows[n] = list
                if t and vx and math.sqrt(vx * vx + vy * vy) >= ACTOR_MOVE then
                    list[#list + 1] = { t = t, x = x, y = y }
                    local first = list[1]
                    if t - first.t > ACTOR_MATCH then table.remove(list, 1) first = list[1] end
                    if math.sqrt((x - first.x) ^ 2 + (y - first.y) ^ 2) >= ACTOR_MOVE_DIST then c.moveAt = first.t end
                end
            end
        end
    end
    -- An older take has no death lines whoever died, so it can't say that one is new.
    for _, c in pairs(chars) do c.deathsLogged = deathsLogged end
    return chars
end

-- run: name -> { present, movedAt, deadAt } from the replay's own actor trace (lib/actortrace.lua).
function divergence.stepActors(d, t, run)
    if not d.actors then return nil end
    local new = {}
    d.actorSeen = d.actorSeen or {}
    for name, c in pairs(d.actors) do
        local r = run[name]
        local key = function(k) return name .. ":" .. k end
        local function add(k, e)
            if d.actorSeen[key(k)] then return end
            d.actorSeen[key(k)] = true
            e.kind, e.name, e.class = "actor", name, c.class
            new[#new + 1] = e
        end
        if c.alive and (not r or not r.present) and (not c.deadAt or c.deadAt > t) then
            add("missing", { t = t, what = "is missing from the run" })
        end
        if c.moveAt and t > c.moveAt + ACTOR_MATCH and r and r.present and not (r.movedAt and r.movedAt <= c.moveAt + ACTOR_MATCH) then
            add("still", { t = c.moveAt, what = string.format("stood still where it moved at %.2f s in the recording", c.moveAt) })
        end
        if c.deadAt and t > c.deadAt + ACTOR_MATCH and r and not r.deadAt then
            add("alive", { t = c.deadAt, what = string.format("did not die (it died at %.2f s in the recording)", c.deadAt) })
        end
        if c.deathsLogged and r and r.deadAt and not (c.deadAt and math.abs(c.deadAt - r.deadAt) <= ACTOR_MATCH) then
            add("died", { t = r.deadAt, what = "died where it did not in the recording" })
        end
    end
    for _, e in ipairs(new) do d.events[#d.events + 1] = e end
    return #new > 0 and new or nil
end

-- ---------------------------------------------------------------- conversations and pauses
local TALK_MATCH = 1.0       -- seconds a text box or pause may start late in the run and still match
local TALK_ROUGH = 0.5       -- ...and this much more when the recording's start is up to a second late itself
local TALK_STUCK = 15        -- real seconds a run may sit in a text box or pause beyond the recording's

-- talks: the recording's { kind = "box" | "pause", t, len, rough } (len: game seconds for a box, real seconds for a pause).
function divergence.setTalks(d, talks)
    d.talks = talks
    d.talkUsed = {}
end

-- One of the run's text boxes or pauses starting at take time t.
function divergence.talkStarted(d, kind, t)
    if not d.talks then return nil end
    for i, e in ipairs(d.talks) do
        if not d.talkUsed[i] and e.kind == kind and math.abs(e.t - t) <= TALK_MATCH + (e.rough and TALK_ROUGH or 0) then
            d.talkUsed[i] = true
            return e
        end
    end
    local e = { kind = "talk", t = t, what = (kind == "box" and "a text box opened" or "the game paused")
        .. " where the recording had none" }
    d.events[#d.events + 1] = e
    return nil, e
end

-- Called while the run is in a text box or pause that began at take time t: stuck once it outlasts the recording's.
function divergence.talkLasting(d, kind, t, seconds, matched)
    local allowed = (matched and matched.len or 0) + TALK_STUCK
    if seconds <= allowed or d.stuckSeen then return nil end
    d.stuckSeen = true
    local e = { kind = "talk", t = t, what = string.format("stuck in %s for %.0f s (the recording: %s)",
        kind == "box" and "a text box" or "a pause", seconds, matched and string.format("%.0f s", matched.len) or "none") }
    d.events[#d.events + 1] = e
    return e
end

-- Each frame: the recording's text boxes and pauses the run has not had by TALK_MATCH after.
function divergence.stepTalks(d, t)
    if not d.talks then return nil end
    local new = {}
    for i, e in ipairs(d.talks) do
        if not d.talkUsed[i] and t > e.t + TALK_MATCH then
            d.talkUsed[i] = true
            local ev = { kind = "talk", t = e.t, what = (e.kind == "box" and "no text box opened" or "the game did not pause")
                .. string.format(" where the recording had one at %.2f s", e.t) }
            d.events[#d.events + 1] = ev
            new[#new + 1] = ev
        end
    end
    return #new > 0 and new or nil
end

-- A run trimmed to start at t: what the recording did before it is not asked of the run.
function divergence.skipBefore(d, t)
    for i, e in ipairs(d.refEvents) do if e.t < t then d.matched[i] = true end end
    for i, e in ipairs(d.talks or {}) do if e.t < t then d.talkUsed[i] = true end end
    for _, c in pairs(d.actors or {}) do
        if c.moveAt and c.moveAt < t then c.moveAt = nil end
        if c.deadAt and c.deadAt < t then c.alive, c.deadAt = false, nil end
    end
end

-- Counts as the run parting from the recording: any one-sided stop, fall, teleport, character or conversation
-- difference, or a gap of PARTING_GAP.
local function parting(e)
    return e.kind ~= "gap" or e.size >= PARTING_GAP
end

function divergence.first(d)
    local best = nil
    for _, e in ipairs(d.events) do
        -- On a tie the cause (a stop, a teleport) is named rather than the gap it made.
        if parting(e) and (not best or e.t < best.t or (e.t == best.t and best.kind == "gap")) then best = e end
    end
    return best
end

local WHAT = {
    run = { stop = "stopped (a wall, an edge, an enemy?) where the recording kept going",
            fall = "fell where the recording did not",
            teleport = "was teleported (respawn, reset) where the recording was not",
            freefall = "fell for over a second where the recording was on the ground (a misplaced start, a missed ledge?)" },
    recording = { stop = "kept going where the recording stopped",
                  fall = "did not fall where the recording did",
                  teleport = "was not teleported where the recording was (respawn, reset)" },
}

function divergence.describe(e)
    if not e then return "no divergence" end
    if e.kind == "gap" then return string.format("%.2f s: %.0f units from the recording", e.t, e.gap) end
    if e.kind == "actor" then return string.format("%.2f s: %s (%s) %s", e.t, e.name, e.class or "?", e.what) end
    if e.kind == "talk" or e.kind == "death" then return string.format("%.2f s: %s", e.t, e.what) end
    if e.kind == "hitch" then
        return string.format("%.2f s: a %.0f ms frame while Spyro moved (a stall, not the framerate's own behaviour)",
            e.t, e.dt * 1000)
    end
    local detail = e.kind == "stop" and string.format(" (speed %.0f -> under %d)", e.from or 0, STOP_TO)
        or e.kind == "fall" and string.format(" (dropped %.0f)", e.drop or 0)
        or e.kind == "teleport" and string.format(" (%.0f units)", e.size or 0)
        or e.kind == "freefall" and string.format(" (%.1f s so far, z %.0f)", e.secs or 0, e.z or 0) or ""
    return string.format("%.2f s: %s%s", e.t, WHAT[e.side][e.kind], detail)
end

return divergence
