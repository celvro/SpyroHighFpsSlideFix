-- lib/nudge.lua: docs/findings/mirror-sync.md, "Drift".
local H = require("harness")
local FILE = "probe:lib/nudge.lua"

local function spyro(x, more)
    local s = { x = x, y = 0, z = 50, yaw = 0, camYaw = 10, vx = 0, vy = 0, vz = 0, mode = 1, jumping = 0, swimming = 0 }
    for k, v in pairs(more or {}) do s[k] = v end
    return s
end
-- Both games' Spyros every 0.1 s; at(t) returns the source's and this one's. A nudge puts this one on the source.
local function play(w, seconds, at)
    local nudge = w.require("lib.nudge")
    local n, seen, off = nudge.new(), {}, nil
    for i = 0, seconds * 10 do
        local t = 1000 + i / 10
        local source, here, stuck = at(i / 10)
        if off and not stuck then here = off(source, here) end
        local what, gap = nudge.step(n, source, t - 0.05, here, t)
        if what then seen[#seen + 1] = { what = what, gap = gap, t = i / 10 } end
        if what == "nudge" then off = function(s, h) return spyro(s.x, { vx = h.vx, mode = h.mode }) end end
    end
    return seen
end

H.property {
    name = "a standing copy is put once onto the standing source, and never while either moves, jumps or falls",
    world = "probe", cases = 60,
    gen = function(r) return { gap = r:float(3.1, 140), stops = r:int(5, 20) / 10, late = r:int(0, 3) / 10, air = r:bool(0.3), jumping = r:int(0, 1) } end,
    check = function(w, c)
        local seen = play(w, 4, function(t)
            local function one(stop, x)
                if t < stop then return spyro(x - (stop - t) * 269, { vx = 269 }) end
                return spyro(x, c.air and { jumping = c.jumping, mode = 3 } or nil)
            end
            return one(c.stops, 0), one(c.stops + c.late, c.gap)
        end)
        if c.air then assert(#seen == 0, "nudged in the air") return end
        assert(#seen == 1 and seen[1].what == "nudge", #seen .. " nudges")
        assert(seen[1].t >= c.stops + c.late + 0.2, "nudged at " .. seen[1].t .. " while he still moved")
        H.near(seen[1].gap, c.gap, 0.01, "gap")
    end,
    breaks = {
        { file = FILE, old = "return clock - track.since >= nudge.REST", new = "return true" },
        { file = FILE, old = "speed > 1 or s.mode ~= at.mode or apart(s, at) > 0.5 or", new = "s.mode ~= at.mode or" },
        { file = FILE, old = "if not (standsOrSwims(source) and standsOrSwims(here)) then return nil end", new = "" },
    },
}

H.property {
    name = "two Spyros too far apart to have drifted are reported once and left where they are",
    world = "probe", cases = 20,
    gen = function(r) return { gap = r:float(151, 5000), up = r:bool(0.3) } end,
    check = function(w, c)
        local seen = play(w, 3, function() return spyro(0), c.up and spyro(5, { z = 100 }) or spyro(c.gap) end)
        assert(#seen == 1 and seen[1].what == "apart", #seen .. " events, first " .. tostring(seen[1] and seen[1].what))
    end,
    breaks = {
        { file = FILE, old = "gap > nudge.MAX or math.abs(source.z - here.z) > nudge.MAX_UP", new = "false" },
        { file = FILE, old = "if n.apart then return nil end", new = "" },
    },
}

H.property {
    name = "a swimming and a standing Spyro are reported once, not put together",
    world = "probe", cases = 10,
    gen = function(r) return { gap = r:float(2, 140), here = r:bool(0.5) } end,
    check = function(w, c)
        local swims = { mode = 5, swimming = 1 }
        local seen = play(w, 3, function() return spyro(0, not c.here and swims or nil), spyro(c.gap, c.here and swims or nil) end)
        assert(#seen == 1 and seen[1].what == "apart", #seen .. " events, first " .. tostring(seen[1] and seen[1].what))
    end,
    breaks = { { file = FILE, old = "if not alike or gap", new = "if gap" } },
}

H.property {
    name = "a copy that is pushed off the source's spot is not put back for ever",
    world = "probe", cases = 5,
    gen = function(r) return { gap = r:float(5, 50) } end,
    check = function(w, c)
        local seen = play(w, 20, function() return spyro(0), spyro(c.gap), true end)
        assert(#seen == 3, #seen .. " nudges")
    end,
    breaks = { { file = FILE, old = "if n.tries >= nudge.TRIES then return nil end", new = "" } },
}

H.property {
    name = "a character whose facing no nudge changes is not nudged for it again, and still for a gap",
    world = "probe", cases = 20,
    gen = function(r) return { yaw = r:float(5, 175), gap = r:float(5, 100) } end,
    check = function(w, c)
        local nudge = w.require("lib.nudge")
        local n, gap, facings, gaps = nudge.new(), 0, 0, 0
        for i = 0, 120 do
            local t = 1000 + i / 10
            local x = math.floor(i / 20) * 40 -- the source walks on every 2 s, and this one with it
            if i == 100 then gap = c.gap end
            if nudge.step(n, spyro(x), t - 0.05, spyro(x + gap, { yaw = c.yaw }), t) then
                if gap > 0 then gaps, gap = gaps + 1, 0 else facings = facings + 1 end
            end
        end
        assert(facings == 1, facings .. " nudges for the facing alone")
        assert(gaps == 1, gaps .. " nudges for a gap")
    end,
    breaks = {
        { file = FILE, old = "n.fixed = true end", new = "end" },
        { file = FILE, old = "if gap < nudge.LEAST and turned and", new = "if turned and" },
    },
}

H.property {
    name = "a source that stopped writing nudges nobody",
    world = "probe", cases = 1,
    gen = function() return {} end,
    check = function(w)
        local nudge = w.require("lib.nudge")
        local n = nudge.new()
        nudge.step(n, spyro(0), 1000, spyro(20), 1000)
        nudge.step(n, spyro(0), 1000.4, spyro(20), 1000.4)
        n = nudge.new()
        nudge.step(n, spyro(0), 1000, spyro(20), 1000)
        assert(nudge.step(n, spyro(0), 1000.4, spyro(20), 1002) == nil, "nudged onto a place 1.6 s old")
    end,
    breaks = { { file = FILE, old = " or now - stamp > nudge.STALE", new = "" } },
}

H.property {
    name = "a camera turned a little less is put right too, and one that only tilts differently or still levels out is left alone",
    world = "probe", cases = 40,
    gen = function(r) return { pitch = r:float(0.3, 2), yaw = r:float(0.3, 2), up = r:bool(0.5) } end,
    check = function(w, c)
        local seen = play(w, 2, function(t)
            return spyro(0, { ctrlPitch = -9 }), spyro(0, { ctrlPitch = -9 + c.pitch * 5 * math.exp(-0.7 * t), camYaw = c.up and 10 or 10 + c.yaw })
        end)
        assert(#seen == (c.up and 0 or 1), #seen .. " nudges")
    end,
    breaks = {
        { file = FILE, old = "return angle(a.camYaw, b.camYaw) end", new = "return math.max(angle(a.camYaw, b.camYaw), angle(a.ctrlPitch, b.ctrlPitch)) end" },
        { file = FILE, old = "camera < nudge.LEAST_CAMERA", new = "camera < 2.1" },
    },
}

H.property {
    name = "taps that end a unit or two apart are left alone until the gap adds up",
    world = "probe", cases = 20,
    gen = function(r) return { each = r:float(1, 2) } end,
    check = function(w, c)
        local seen = play(w, 6, function(t)
            local taps = math.floor(t)
            return spyro(taps * 20), spyro(taps * (20 + c.each))
        end)
        assert(#seen >= 1, "never put right")
        assert(seen[1].gap >= 3, "put right at " .. seen[1].gap .. " units")
    end,
    breaks = { { file = FILE, old = "nudge.LEAST = 3 ", new = "nudge.LEAST = 1 " } },
}

H.property {
    name = "short turns that end a degree or so apart are left alone, a bigger difference is put right",
    world = "probe", cases = 20,
    gen = function(r) return { small = r:float(1.1, 1.8), big = r:float(2.2, 60) } end,
    check = function(w, c)
        local function seen(off) return #play(w, 3, function() return spyro(0), spyro(0, { yaw = off }) end) end
        assert(seen(c.small) == 0, "put right at " .. c.small .. " degrees")
        assert(seen(c.big) >= 1, "left at " .. c.big .. " degrees")
    end,
    breaks = {
        { file = FILE, old = "nudge.LEAST_FACING = 2 ", new = "nudge.LEAST_FACING = 1 " },
        { file = FILE, old = "nudge.LEAST_FACING = 2 ", new = "nudge.LEAST_FACING = 90 " },
    },
}
