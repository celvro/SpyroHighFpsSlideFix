-- lib/divergence.lua (the probe's replay divergence check) on made-up recordings and runs: a faithful run reports
-- nothing, and each way of parting is caught at its time and only once.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path
local divergence = require("lib.divergence")

local failures = 0
local function check(cond, what)
    if not cond then failures = failures + 1 print("FAIL: " .. what) end
end

-- A walk along +X at `speed` with optional changes: f(t, row) may edit the row.
local function trace(dt, len, f)
    local rows, x = {}, 0
    for i = 0, math.floor(len / dt) do
        local t = i * dt
        local row = { t = t, x = x, y = 0, z = 100, speed = 500, mode = 1 }
        if f then f(t, row) end
        rows[#rows + 1] = row
        x = row.x + row.speed * dt
    end
    return rows
end

local function run(ref, rows)
    local d = divergence.new(ref)
    for _, r in ipairs(rows) do divergence.step(d, r.t, r.x, r.y, r.z, r.speed, r.mode) end
    return d, divergence.first(d)
end

local ref = trace(1 / 30, 10)

-- The same walk at another framerate: nothing.
local d, first = run(ref, trace(1 / 320, 10))
check(first == nil, "a faithful 320 FPS run parts: " .. divergence.describe(first))
check(d.maxGap < 1, string.format("a faithful run's gap is %.2f", d.maxGap))

-- A wall at 5 s in the run only.
d, first = run(ref, trace(1 / 320, 10, function(t, r) if t >= 5 then r.speed = 0 end end))
check(first and first.kind == "stop" and first.side == "run" and math.abs(first.t - 5) < 0.05,
    "a wall at 5 s: " .. divergence.describe(first))

-- The recording stopped at 4 s, the run kept going: found once the run is MATCH past it.
local stopRef = trace(1 / 30, 10, function(t, r) if t >= 4 then r.speed = 0 end end)
d, first = run(stopRef, trace(1 / 320, 10))
check(first and first.kind == "stop" and first.side == "recording" and math.abs(first.t - 4) < 0.05,
    "kept going where the recording stopped at 4 s: " .. divergence.describe(first))

-- Both stop at 4 s (a frame apart): matched, nothing.
d, first = run(stopRef, trace(1 / 320, 10, function(t, r) if t >= 4.01 then r.speed = 0 end end))
check(first == nil, "a stop both had: " .. divergence.describe(first))

-- Off an edge at 6 s in the run only.
d, first = run(ref, trace(1 / 320, 10, function(t, r) if t >= 6 then r.mode = 3 r.z = 100 - (t - 6) * 600 end end))
check(first and first.kind == "fall" and first.side == "run" and math.abs(first.t - 6) < 0.05,
    "a fall at 6 s: " .. divergence.describe(first))

-- A jump that lands where it left is no fall.
d, first = run(ref, trace(1 / 320, 10, function(t, r) if t >= 6 and t < 6.5 then r.mode = 3 r.z = 100 + 50 end end))
check(not (first and first.kind == "fall"), "a jump counted as a fall: " .. divergence.describe(first))

-- A 270 ms stall at 3.46 s while walking is named as such, ahead of the gap it makes; one while standing is not.
d = divergence.new(ref)
local hitch = nil
for _, r in ipairs(trace(1 / 320, 5, function(t, r) if t >= 3.46 then r.x = r.x + 135 end end)) do
    local e = divergence.step(d, r.t, r.x, r.y, r.z, r.speed, r.mode, math.abs(r.t - 3.46) < 1 / 640 and 0.27 or 1 / 320)
    hitch = hitch or e
end
first = divergence.first(d)
check(first and first.kind == "hitch" and math.abs(first.t - 3.46) < 0.01, "a stall: " .. divergence.describe(first))
d = divergence.new(ref)
divergence.step(d, 1, 500, 0, 100, 0, 1, 0.27)
check(divergence.first(d) == nil, "a stall while standing still counted")

-- A respawn at 3 s in both: matched; in the recording only: reported.
local tpRef = trace(1 / 30, 10, function(t, r) if t >= 3 and t < 3.02 then r.x = r.x + 5000 end end)
d, first = run(tpRef, trace(1 / 320, 10, function(t, r) if t >= 3 and t < 3 + 1 / 640 then r.x = r.x + 5000 end end))
check(first == nil, "a teleport both had: " .. divergence.describe(first))
-- ...also when the run goes through it a frame before the recording.
d, first = run(tpRef, trace(1 / 320, 10, function(t, r) if t >= 2.996 and t < 2.996 + 1 / 320 then r.x = r.x + 5000 end end))
check(first == nil, "a teleport the run had a frame early: " .. divergence.describe(first))
d, first = run(tpRef, trace(1 / 320, 10))
check(first and first.kind == "teleport" and first.side == "recording" and math.abs(first.t - 3) < 0.05,
    "a respawn only the recording had: " .. divergence.describe(first))

-- Characters: the thief ran at 4 s in the recording; in the run he stands still, or is missing; another dies only in the run.
local actorLines = { "# actor,Thief,BP_Thief_C,alive", "# actor,Rhynoc,BP_Rhynoc_C,alive", "# deaths,on",
    "t,name,x,y,z,vx,vy,vz,mode,yaw" }
for i = 0, 300 do
    local t = i / 30
    local moving = t >= 4
    actorLines[#actorLines + 1] = string.format("%.5f,Thief,%.2f,0,0,%.1f,0,0,1,0", t, moving and (t - 4) * 500 or 0,
        moving and 500 or 0)
end
local chars = divergence.readActors(actorLines)
check(chars.Thief and chars.Thief.moveAt and math.abs(chars.Thief.moveAt - 4) < 0.05,
    "the thief's first move read as " .. tostring(chars.Thief and chars.Thief.moveAt))

d = divergence.new(ref)
d.actors = chars
local still = nil
for i = 0, 3200 do
    local t = i / 320
    local e = divergence.stepActors(d, t, { Thief = { present = true }, Rhynoc = { present = true } })
    if e and not still then still = e[1] end
end
check(still and still.name == "Thief" and math.abs(still.t - 4) < 0.05,
    "a thief standing still: " .. divergence.describe(still))

d = divergence.new(ref)
d.actors = chars
local missing = divergence.stepActors(d, 0, { Rhynoc = { present = true } })
check(missing and missing[1].name == "Thief" and missing[1].t == 0, "a missing thief: " ..
    divergence.describe(missing and missing[1]))

d = divergence.new(ref)
d.actors = chars
local died = divergence.stepActors(d, 2, { Thief = { present = true }, Rhynoc = { present = true, deadAt = 2 } })
check(died and died[1].name == "Rhynoc", "a death only the run had: " .. divergence.describe(died and died[1]))
local old = divergence.new({})
old.actors = divergence.readActors({ "# actor,Rhynoc,BP_Rhynoc_C,alive" })
check(not divergence.stepActors(old, 2, { Rhynoc = { present = true, deadAt = 2 } }), "a take from before deaths were logged can't call one new")

-- Conversations: a text box at 5 s in the recording; the run never opens it, or opens one at 2 s, or sits in it.
d = divergence.new(ref)
divergence.setTalks(d, { { kind = "box", t = 5, len = 3 } })
local none = nil
for i = 0, 300 do none = none or divergence.stepTalks(d, i / 30) end
check(none and math.abs(none[1].t - 5) < 0.05, "a text box the run never opened: " .. divergence.describe(none and none[1]))

d = divergence.new(ref)
divergence.setTalks(d, { { kind = "box", t = 5, len = 3 } })
local matched, extra = divergence.talkStarted(d, "box", 2)
check(not matched and extra, "a text box only the run opened: " .. divergence.describe(extra))
matched = divergence.talkStarted(d, "box", 5.2)
check(matched, "the recording's text box, opened 0.2 s late, did not match")
check(divergence.talkLasting(d, "box", 5.2, 10, matched) == nil, "10 s in a box the recording sat 3 s in counts as stuck")
local stuck = divergence.talkLasting(d, "box", 5.2, 30, matched)
check(stuck, "30 s in a box the recording sat 3 s in was not caught")

-- Freefall: a run placed off its start falls from 0.5 s on while the recording walks; and a fall the recording
-- also had, but 0.3 s long against the run's 3 s; and a 2 s fall both had.
local function falling(from, len) return function(t, row) if t >= from and t < from + len then row.mode = 3; row.speed = 0; row.z = 100 - 400 * (t - from) end end end
local fd, ffirst = run(ref, trace(1 / 320, 10, falling(0.5, 3)))
local free = nil
for _, e in ipairs(fd.events) do if e.kind == "freefall" then free = e end end
check(free and math.abs(free.t - 0.5) < 0.05, "a run falling from a misplaced start: " .. divergence.describe(free))
check(ffirst and ffirst.t <= 0.55, "the misplaced start's fall is not the first parting: " .. divergence.describe(ffirst))
local shortRef = trace(1 / 30, 10, falling(6, 0.3))
fd = run(shortRef, trace(1 / 320, 10, falling(6, 3)))
free = nil
for _, e in ipairs(fd.events) do if e.kind == "freefall" then free = e end end
check(free and free.t > 6.3 and free.t < 7.0, "a 3 s fall where the recording fell 0.3 s: " .. divergence.describe(free))
local longRef = trace(1 / 30, 10, falling(4, 2))
fd, ffirst = run(longRef, trace(1 / 320, 10, falling(4, 2)))
check(ffirst == nil, "a 2 s fall both had parts: " .. divergence.describe(ffirst))

-- A run trimmed to start at 10 s: a character that died at 8 s in the recording is not asked to die again.
d = divergence.new(ref)
d.actors = { Goat = { name = "Goat", class = "Goat_C", alive = true, deadAt = 8 } }
divergence.skipBefore(d, 10)
check(divergence.stepActors(d, 12, { Goat = { present = true } }) == nil, "a death before a trimmed run's start counts as parting")

if failures > 0 then print(failures .. " failure(s)") os.exit(1) end
print("divergence_test: all checks passed")
