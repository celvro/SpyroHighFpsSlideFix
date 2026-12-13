-- How much of the probe runs each frame. config.MODE picks it at load, and `mode <name>` in cmd.txt
-- (tools/Invoke-Probe.ps1 "mode replay") changes it at runtime, with no restart:
--
--   full    everything main.lua's sample() does: the trackers config.lua turns on, the per-frame trace,
--           every tool's update (tour, sweeps, quicksave, ...). The default.
--   replay  what a level replay needs and nothing else: the command channel, the title-screen resume,
--           Sparx kept full, quicksave's reload (a replay starts with one), the replay tool itself with
--           its actor trace, and a row cut down to the fields those read (lib/row.lua buildLite). No
--           trackers, no trace_*.csv rows, no trigger-file tools (world tour, sweeps, animtest, minigame,
--           scan, dumpstate). For replays that have to reach the real framerate cap
--           (docs/findings/frame-rate-ceiling.md, 2026-12-12).
--   off     the command channel only: the probe as close to not loaded as it gets while it can still be
--           switched back. A measurement baseline, not something to play in.
--
-- A tracker skipped by a mode keeps its state; turning full back on resumes it where it was, so a
-- measurement that straddles a switch is not to be trusted.
local config = require("config")
local log = require("lib.log")

local mode = {}

mode.NAMES = { full = true, replay = true, off = true }

local current = mode.NAMES[config.MODE] and config.MODE or "full"
if config.MODE ~= nil and config.MODE ~= current then
    log("config.MODE '%s' is not full, replay or off; running full", tostring(config.MODE))
end

function mode.get() return current end
function mode.full() return current == "full" end

-- Returns true, or false and why not.
function mode.set(name)
    if not mode.NAMES[name] then return false, "mode full|replay|off" end
    if name ~= current then log("mode %s -> %s", current, name) end
    current = name
    return true
end

return mode
