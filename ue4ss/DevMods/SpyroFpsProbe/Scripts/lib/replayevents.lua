-- Columns of replay_<take>_events.txt (what a take's player went through besides moving, for lib/divergence.lua):
--   pause,<t>,<real seconds>     the game stood still at take time t
--   box,<t>,<game seconds>       a text box was up from t
--   death,<t>                    Spyro's health reached 0 at t
local dialogue = require("lib.dialogue")
local invuln = require("lib.invuln")
local log = require("lib.log")
local paths = require("lib.paths")

local replayevents = {}

local BOX_EVERY = 1.0   -- real seconds between text box checks: a search that finds none costs ~10 ms
local DEATH_MATCH = 1.5 -- seconds a run's death may be from the recording's and still be the same death

local function pathOf(id) return string.format("%s\\replay_%s_events.txt", paths.modDir, id) end

-- Watches one recording or one run: the same bookkeeping, a file only when recording.
function replayevents.open(id, recording)
    local w = { boxAt = nil, nextBox = 0, pauseAt = nil, pauseClock = nil, dead = false, list = {} }
    if recording then
        w.file = io.open(pathOf(id), "w")
        if not w.file then log("replay: could not open %s", pathOf(id)) end
    end
    return w
end

local function add(w, kind, t, len)
    local e = { kind = kind, t = t, len = len }
    w.list[#w.list + 1] = e
    if w.file then
        w.file:write(len and string.format("%s,%.5f,%.3f\n", kind, t, len) or string.format("%s,%.5f\n", kind, t))
        w.file:flush()
    end
    return e
end

-- Each paused tick (main.lua, game time standing still) at take time t. Returns the pause's start, its real length,
-- and whether a text box is behind it: a pause without one is the pause menu, which a replay never presses.
local PAUSE_LOOK_EVERY = 0.25 -- real seconds between looks for the text box behind a pause (the game is still meanwhile)
function replayevents.paused(w, t)
    if not w then return nil end
    local now = os.clock()
    if not w.pauseAt then w.pauseAt, w.pauseClock, w.pauseTalk, w.pauseLook = t, now, false, 0 end
    if not w.pauseTalk and now >= w.pauseLook then
        w.pauseLook = now + PAUSE_LOOK_EVERY
        w.pauseTalk = dialogue.up() ~= nil
    end
    return w.pauseAt, now - w.pauseClock, w.pauseTalk
end

-- Each frame the game runs, at take time t. Returns a list of what started or ended: { kind, t, len, ended }.
function replayevents.frame(w, t, pawn)
    if not w then return nil end
    local out = nil
    if w.pauseAt then
        local len = os.clock() - w.pauseClock
        -- Only a text box's pause is the take's; the pause menu's is the player stepping away.
        local e = w.pauseTalk and add(w, "pause", w.pauseAt, len) or { kind = "pause", t = w.pauseAt, len = len, menu = true }
        e.ended = true
        out = { e }
        w.pauseAt, w.pauseClock = nil, nil
    end
    local health = invuln.health(pawn)
    local dead = health ~= nil and health <= 0
    if dead and not w.dead then
        out = out or {}
        out[#out + 1] = add(w, "death", t)
    end
    w.dead = dead
    local now = os.clock()
    if now >= w.nextBox then
        w.nextBox = now + BOX_EVERY
        local up = dialogue.up() ~= nil
        if up and not w.boxAt then
            w.boxAt = t
            out = out or {}
            out[#out + 1] = { kind = "box", t = t, started = true }
        elseif not up and w.boxAt then
            local e = add(w, "box", w.boxAt, t - w.boxAt)
            e.ended = true
            out = out or {}
            out[#out + 1] = e
            w.boxAt = nil
        end
    end
    return out
end

-- Game seconds the current text box has been up, or nil.
function replayevents.boxFor(w, t)
    return w and w.boxAt and (t - w.boxAt) or nil
end

function replayevents.close(w)
    if w and w.file then w.file:close() end
end

-- A take's recorded events: talks (boxes and pauses, for divergence.setTalks) and deaths. nil when the take has none
-- (taken before this file existed).
function replayevents.read(id)
    local file = io.open(pathOf(id), "r")
    if not file then return nil end
    local talks, deaths = {}, {}
    for line in file:lines() do
        local kind, t, len = line:match("^(%a+),([%d.]+),?([%d.]*)")
        t, len = tonumber(t), tonumber(len)
        if kind == "death" and t then deaths[#deaths + 1] = { t = t }
        elseif (kind == "box" or kind == "pause") and t then talks[#talks + 1] = { kind = kind, t = t, len = len or 0 } end
    end
    file:close()
    return { talks = talks, deaths = deaths }
end

-- True once for a run's death at t that the recording also had (the run then plays on through the respawn).
function replayevents.recordedDeath(recorded, t)
    if not recorded then return false end
    for _, d in ipairs(recorded.deaths) do
        if not d.used and math.abs(d.t - t) <= DEATH_MATCH then
            d.used = true
            return true
        end
    end
    return false
end

return replayevents
