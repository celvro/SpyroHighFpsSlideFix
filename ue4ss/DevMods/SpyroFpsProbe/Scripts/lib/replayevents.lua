-- Columns of replay_<take>_events.txt (what a take's player went through besides moving, for lib/divergence.lua):
--   pause,<t>,<real seconds>     the game stood still at take time t
--   version,2                    first line; without it a box's times are up to a second late and no press is noted
--   box,<t>,<game seconds>[,exact]  a text box was up from t (several in a row are one); exact: seen as it opened
--   press,<t>                    the confirm that closed a text box
--   death,<t>                    Spyro's health reached 0 at t
local dialogue = require("lib.dialogue")
local invuln = require("lib.invuln")
local log = require("lib.log")
local paths = require("lib.paths")
local textbox = require("lib.textbox")

local replayevents = {}

local BOX_JOIN = 1.0    -- take seconds after a box closes in which the next one still belongs to it
local DEATH_MATCH = 1.5 -- seconds a run's death may be from the recording's and still be the same death

local function pathOf(id) return string.format("%s\\replay_%s_events.txt", paths.modDir, id) end

-- Watches one recording or one run: the same bookkeeping, a file only when recording.
function replayevents.open(id, recording)
    local w = { boxAt = nil, box = textbox.new(), pauseAt = nil, pauseClock = nil, dead = false, list = {} }
    if recording then
        w.file = io.open(pathOf(id), "w")
        if w.file then w.file:write("version,2\n") else log("replay: could not open %s", pathOf(id)) end
    end
    return w
end

local function add(w, kind, t, len, note)
    local e = { kind = kind, t = t, len = len }
    w.list[#w.list + 1] = e
    if w.file then
        w.file:write(string.format("%s,%.5f", kind, t), len and string.format(",%.3f", len) or "", note and "," .. note or "", "\n")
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

local function endBox(w)
    local e = add(w, "box", w.boxAt, w.boxEnd - w.boxAt, w.boxExact and "exact" or nil)
    e.ended = true
    w.boxAt, w.boxEnd = nil, nil
    return e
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
    w.lastT = t
    local box = textbox.frame(w.box, os.clock())
    if box.replied and w.repliedTo ~= box.serial then
        w.repliedTo = box.serial
        add(w, "press", t)
    end
    if box.up then
        w.boxEnd = nil
        if not w.boxAt then
            w.boxAt, w.boxExact = t, box.exact
            out = out or {}
            out[#out + 1] = { kind = "box", t = t, started = true }
        end
    elseif w.boxAt then
        w.boxEnd = w.boxEnd or t
        if t - w.boxEnd >= BOX_JOIN then
            out = out or {}
            out[#out + 1] = endBox(w)
        end
    end
    return out
end

-- Game seconds the current text box has been up, or nil.
function replayevents.boxFor(w, t)
    return w and w.boxAt and ((w.boxEnd or t) - w.boxAt) or nil
end

function replayevents.close(w)
    if not w then return end
    if w.boxAt then -- a box still up ends at the last frame
        w.boxEnd = w.boxEnd or w.lastT
        endBox(w)
    end
    if w.file then w.file:close() end
end

-- A take's recorded events: talks (boxes and pauses, for divergence.setTalks), deaths, and presses (nil when the take
-- is older than version 2). nil when the take has no file.
function replayevents.read(id)
    local file = io.open(pathOf(id), "r")
    if not file then return nil end
    local talks, deaths, presses = {}, {}, nil
    for line in file:lines() do
        local kind, t, len = line:match("^(%a+),([%d.]+),?([%d.]*)")
        t, len = tonumber(t), tonumber(len)
        if kind == "version" then presses = {}
        elseif kind == "press" and t and presses then presses[#presses + 1] = t
        elseif kind == "death" and t then deaths[#deaths + 1] = { t = t }
        elseif (kind == "box" or kind == "pause") and t then
            talks[#talks + 1] = { kind = kind, t = t, len = len or 0, rough = kind == "box" and not line:find(",exact", 1, true) }
        end
    end
    file:close()
    return { talks = talks, deaths = deaths, presses = presses }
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
