-- How much of the probe runs each frame (docs/probe.md, run modes): full; replay, only what a level replay needs;
-- off, the command channel only. A tracker skipped by a mode keeps its state, so don't measure across a switch.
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
