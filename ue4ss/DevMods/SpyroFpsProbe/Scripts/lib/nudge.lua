-- When a mirror copy's Spyro may be put quietly onto the source's: docs/findings/mirror-sync.md, "Drift".
-- Only while both stand still: a run, jump or glide has to end where the framerate takes it, or no bug would show.
local util = require("lib.util")

local nudge = {}

nudge.REST = 0.25    -- seconds both must have stood still, camera included
nudge.STALE = 0.5    -- a source's note older than this says nothing
nudge.MAX = 150      -- units; further apart is no drift
nudge.MAX_UP = 40    -- another ledge, not drift
nudge.LEAST = 3      -- units; less cannot be seen, and equal taps end 1 to 2 apart
nudge.LEAST_FACING = 2 -- degrees; equal short turns end 1 to 1.5 apart
nudge.LEAST_CAMERA = 0.25 -- degrees
nudge.TRIES = 3      -- something pushes him off that spot: leave him until the source moves

local WALKING = 1

function nudge.new() return { source = {}, here = {}, tries = 0 } end

local function apart(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end
local function angle(a, b) return math.abs(util.angleDiff(a or 0, b or 0)) end
-- The tilt is left out: a sync cannot set it (lib/spyroplace.lua), so a difference would call for one again and again.
local function look(a, b) return angle(a.camYaw, b.camYaw) end

-- Has this Spyro stood still for REST seconds? A moving platform moves him at speed 0, so his place counts too.
local function rests(track, s, clock)
    local at = track.at
    local speed = math.sqrt((s.vx or 0) ^ 2 + (s.vy or 0) ^ 2 + (s.vz or 0) ^ 2)
    if not at or speed > 1 or s.mode ~= at.mode or apart(s, at) > 0.5 or look(s, at) > 0.2 then
        track.at, track.since = s, clock
        return false
    end
    return clock - track.since >= nudge.REST
end

local function standsOrSwims(s) return s.jumping ~= 1 and (s.mode == WALKING or s.swimming == 1) end

-- source, here: spyroplace.read's; stamp: when the source noted its. Returns "nudge", "apart" (once: too far to be
-- drift, or only one swims) or nil, then the gap in units and the facing's and camera's in degrees.
function nudge.step(n, source, stamp, here, now)
    local moved = n.source.at and apart(source, n.source.at) > 0.5
    local there, still = rests(n.source, source, stamp), rests(n.here, here, now)
    if moved then n.tries = 0 end
    if not (there and still) or now - stamp > nudge.STALE then return nil end
    if not (standsOrSwims(source) and standsOrSwims(here)) then return nil end
    local gap, facing, camera = apart(source, here), angle(source.yaw, here.yaw), look(source, here)
    local alike = source.mode == here.mode and source.swimming == here.swimming
    if not alike or gap > nudge.MAX or math.abs(source.z - here.z) > nudge.MAX_UP then
        if n.apart then return nil end
        n.apart = true
        return "apart", gap, facing, camera
    end
    n.apart = false
    if moved then n.facing = nil end
    -- A nudge that left the facing as it was cannot turn this character: only the gap and the camera count from then on.
    if facing < nudge.LEAST_FACING then n.facing, n.fixed = nil, false
    elseif n.facing and math.abs(facing - n.facing) < 0.5 then n.fixed = true end
    local turned = n.fixed or facing < nudge.LEAST_FACING
    if gap < nudge.LEAST and turned and camera < nudge.LEAST_CAMERA then n.tries = 0 return nil end
    if n.tries >= nudge.TRIES then return nil end
    n.tries, n.here, n.facing = n.tries + 1, {}, facing
    return "nudge", gap, facing, camera
end

return nudge
