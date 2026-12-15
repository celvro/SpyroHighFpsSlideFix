-- Offline test of fixes/submelee.lua (the SP3 sub-characters' melee phase timing): runs the real module against a model
-- of the native Melee ability (each phase ends on the first frame its elapsed time reaches m_timeMax's length, read
-- that frame; the next phase starts from zero), and checks every phase start and the attack's end at 31-500 FPS
-- against 30 FPS. Run: lua tools\tests\submelee_test.lua (exit 1 on a failure).
local root = arg[0]:gsub("[/\\]?tools[/\\]tests[/\\]submelee_test%.lua$", "")
if root == "" then root = "." end
package.path = root .. "/ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/?.lua;" .. package.path

package.loaded["config"] = { FIX_SUBCHAR_MELEE = true }
package.loaded["lib.log"] = setmetatable({}, { __call = function() end })
package.loaded["lib.util"] = {
    REFERENCE_FPS = 30,
    REFERENCE_DT = 1 / 30,
    MIN_TICK_TIME = 1e-6,
    aboveReferenceFps = function(dt) return dt >= 1e-6 and dt < 1 / 30 - 1e-4 end,
}
local fix = require("fixes.submelee")

local failures = 0
local function check(ok, fmt, ...)
    if not ok then failures = failures + 1; print("FAIL " .. string.format(fmt, ...)) end
end

-- A fake SP3 component: m_melee.m_attacks entries copy a struct written to them, as UE4SS writes through the property.
local function newAttack(t)
    local stored = { X = t[1], Y = t[2], Z = t[3], W = t[4] }
    return setmetatable({}, {
        __index = function(_, k) if k == "m_timeMax" then return { X = stored.X, Y = stored.Y, Z = stored.Z, W = stored.W } end end,
        __newindex = function(_, k, v)
            assert(k == "m_timeMax", "unexpected write " .. tostring(k))
            stored = { X = v.X, Y = v.Y, Z = v.Z, W = v.W }
        end,
    }), function() return stored end
end

local nextAddress = 1000
local function newPawn(attackTimes)
    local attacks, readers = {}, {}
    for i, t in ipairs(attackTimes) do attacks[i], readers[i] = newAttack(t) end
    nextAddress = nextAddress + 1
    local address = nextAddress
    local comp = { m_melee = { m_attacks = attacks } }
    function comp:IsValid() return true end
    function comp:GetAddress() return address end
    return { SP3_Character = comp }, readers
end

local KEYS = { "X", "Y", "Z", "W" }

-- One attack from rest at a fixed frame time: frames run the fix, then the native phase timer (as the fix runs in the
-- tick after the game's own, a new length takes effect from the next frame). Returns each phase's start and the end.
local function simulate(pawn, reader, dt, warm, nofix)
    local ctx = { pawn = pawn, dt = dt }
    local update = nofix and function() end or fix.update
    for _ = 1, warm do update(ctx) end
    local starts, t, phase, elapsed = { 0 }, 0, 1, 0
    for _ = 1, 100000 do
        local times = reader() -- what the native code reads this frame
        elapsed = elapsed + dt
        t = t + dt
        if elapsed >= times[KEYS[phase]] - 1e-6 then
            phase, elapsed = phase + 1, 0
            if phase > 4 then return starts, t end
            starts[phase] = t
        end
        update(ctx)
    end
    error("attack never ended")
end

local cases = {
    { "Sheila kick", { 0.05, 0.2, 0.25, 0.15 }, 0.700 },
    { "made-up 0.1/0.2/0.2/0.1", { 0.1, 0.2, 0.2, 0.1 }, nil },
    { "short phases", { 0.01, 0.04, 0.034, 0.5 }, nil },
}
local fpsList = { 31, 32, 33, 40, 60, 120, 144, 240, 320, 500 }

for _, case in ipairs(cases) do
    fix.reset()
    local pawn30, reader30 = newPawn({ case[2] })
    local s30, e30 = simulate(pawn30, reader30[1], 1 / 30, 3)
    if case[3] then check(math.abs(e30 - case[3]) < 1e-6, "%s: 30 FPS model ends at %.4f, measured %.3f", case[1], e30, case[3]) end
    -- at 30 FPS the fix leaves the lengths alone
    local back = reader30[1]()
    for i, k in ipairs(KEYS) do check(back[k] == case[2][i], "%s: 30 FPS length %s changed to %.4f", case[1], k, back[k]) end
    local line = { string.format("%-34s 30 FPS end %.4f |", case[1], e30) }
    for _, fps in ipairs(fpsList) do
        fix.reset()
        local dt = 1 / fps
        local pawn, reader = newPawn({ case[2] })
        local s, e = simulate(pawn, reader[1], dt, 3)
        for p = 2, 4 do
            check(math.abs(s[p] - s30[p]) <= dt + 1e-6, "%s at %d FPS: phase %d starts %.4f, 30 FPS %.4f", case[1], fps, p, s[p], s30[p])
        end
        -- unfixed: the native lengths at this frame time
        local rawPawn, rawReader = newPawn({ case[2] })
        local _, raw = simulate(rawPawn, rawReader[1], dt, 3, true)
        if fps >= 60 then
            check(math.abs(e - e30) <= dt + 1e-6, "%s at %d FPS: ends %.4f, 30 FPS %.4f (more than a frame)", case[1], fps, e, e30)
        else
            -- near 30 FPS each phase's half-frame error can add up to two frames: no further off than the engine alone
            check(math.abs(e - e30) <= 2 * dt + 1e-6 and math.abs(e - e30) <= math.abs(raw - e30) + 1e-6,
                "%s at %d FPS: ends %.4f, 30 FPS %.4f, unfixed %.4f", case[1], fps, e, e30, raw)
        end
        line[#line + 1] = string.format(" %d:%.4f(%.4f)", fps, e, raw)
        fix.reset()
    end
    print(table.concat(line))
end

-- Dropping to 30 FPS puts the original lengths back; a new pawn gets its own originals.
fix.reset()
local pawn, reader = newPawn({ { 0.05, 0.2, 0.25, 0.15 }, { 0.3, 0.1, 0.1, 0.2 } })
for _ = 1, 5 do fix.update({ pawn = pawn, dt = 1 / 320 }) end
local want1 = fix.lengthsFor({ X = 2 / 30, Y = 6 / 30, Z = 8 / 30, W = 5 / 30 }, 1 / 320, {})
local want2 = fix.lengthsFor({ X = 9 / 30, Y = 3 / 30, Z = 3 / 30, W = 6 / 30 }, 1 / 320, {})
check(math.abs(reader[1]().Z - want1.Z) < 1e-6, "320 FPS: phase 3 length %.5f, want %.5f", reader[1]().Z, want1.Z)
check(math.abs(reader[2]().X - want2.X) < 1e-6, "320 FPS: second attack phase 1 length %.5f, want %.5f", reader[2]().X, want2.X)
for _ = 1, 3 do fix.update({ pawn = pawn, dt = 1 / 30 }) end
check(reader[1]().Z == 0.25 and reader[2]().X == 0.3, "30 FPS again: lengths %.4f %.4f, not the originals", reader[1]().Z, reader[2]().X)
for _ = 1, 3 do fix.update({ pawn = pawn, dt = 1 / 320 }) end
local other, otherReader = newPawn({ { 0.1, 0.1, 0.1, 0.1 } })
for _ = 1, 61 do fix.update({ pawn = other, dt = 1 / 320 }) end
check(reader[1]().Z == 0.25, "a pawn that was left keeps %.4f, not its original 0.25", reader[1]().Z)
check(math.abs(otherReader[1]().X - fix.lengthsFor({ X = 3 / 30, Y = 3 / 30, Z = 3 / 30, W = 3 / 30 }, 1 / 320, {}).X) < 1e-6, "the new pawn's length %.5f", otherReader[1]().X)

-- A level change frees Sheila's component and Bentley's lands at the same address: he must get his own originals,
-- at 320 and back at 30 FPS, not her kick's.
fix.reset()
local sheila, sheilaReader = newPawn({ { 0.05, 0.2, 0.25, 0.15 } })
for _ = 1, 5 do fix.update({ pawn = sheila, dt = 1 / 320 }) end
local reused = sheila.SP3_Character:GetAddress()
sheila.SP3_Character.IsValid = function() return false end
fix.update({ pawn = {}, dt = 1 / 320 }) -- the loading frame: her component is gone
local bentley, bentleyReader = newPawn({ { 0.1, 0.3, 0.2, 0.1 } })
bentley.SP3_Character.GetAddress = function() return reused end
for _ = 1, 61 do fix.update({ pawn = bentley, dt = 1 / 320 }) end
local wantB = fix.lengthsFor({ X = 3 / 30, Y = 9 / 30, Z = 6 / 30, W = 3 / 30 }, 1 / 320, {})
check(math.abs(bentleyReader[1]().Y - wantB.Y) < 1e-6, "reused address: Bentley's phase 2 %.5f at 320, want %.5f (his own)", bentleyReader[1]().Y, wantB.Y)
for _ = 1, 3 do fix.update({ pawn = bentley, dt = 1 / 30 }) end
local b = bentleyReader[1]()
check(b.X == 0.1 and b.Y == 0.3 and b.Z == 0.2 and b.W == 0.1, "reused address: Bentley at 30 FPS has %.3f %.3f %.3f %.3f, not his 0.1 0.3 0.2 0.1", b.X, b.Y, b.Z, b.W)

-- A pawn without melee attacks (Spyro) is left alone.
fix.reset()
local spyro = {}
fix.update({ pawn = spyro, dt = 1 / 320 })

-- The braking frame at a walking kick's end. Engine model (Sheila, walking with the stick held): during the kick
-- MaxWalkSpeed is 0.65 x 315; the frame it ends puts 315 back (and accelerates), the next frame has no acceleration
-- (engine braking at friction 16, deceleration 150, in steps of at most 1/33 s), then she accelerates at 650 to 315.
-- Position moves by the frame's final velocity, as PhysWalking does. Measured 2026-12-14: 204.4 -> 105.6 at 30,
-- 206.8 -> 196.0 at 320. The fix must leave her within a unit of the 30 FPS distance over the next 0.5 s.
local movement = require("lib.movement")
local function kickEnd(dt, withFix, noDip, window)
    window = window or 0.5
    fix.reset()
    local cmc = { MaxWalkSpeed = 204.75, Velocity = { X = 204.75, Y = 0, Z = 0 }, GroundFriction = 8, BrakingFrictionFactor = 2,
                  BrakingDecelerationWalking = 150, bUseSeparateBrakingFriction = false, BrakingFriction = 0 }
    local accel = { X = 650, Y = 0, Z = 0 }
    function cmc:IsValid() return true end
    function cmc:GetCurrentAcceleration() return accel end
    local pawn = newPawn({ { 0.05, 0.2, 0.25, 0.15 } })
    -- the fix reads m_moveScalar through the attack entry; the fake's __index only serves m_timeMax, so add it there
    local base = getmetatable(pawn.SP3_Character.m_melee.m_attacks[1]).__index
    getmetatable(pawn.SP3_Character.m_melee.m_attacks[1]).__index = function(t, k) if k == "m_moveScalar" then return 0.65 end return base(t, k) end
    local ctx = { pawn = pawn, cmc = cmc, mode = 1 }
    local function frame(kind)
        local v = cmc.Velocity
        local x, y = v.X, v.Y
        if kind == "brake" then
            accel.X = 0
            x, y = movement.brake(cmc, x, y, dt)
        else
            accel.X = 650
            x = math.min(x + 650 * dt, cmc.MaxWalkSpeed)
        end
        cmc.Velocity = { X = x, Y = y, Z = 0 }
        ctx.dt, ctx.vel = dt, cmc.Velocity
        if withFix then fix.update(ctx) end
        return cmc.Velocity.X
    end
    for _ = 1, math.floor(0.2 / dt) do frame("walk") end -- in the kick
    frame("walk")                                    -- the kick's last frame: it moves at the kick's cap (204.75 at 30,
    cmc.MaxWalkSpeed = 315                           -- measured 204.37), then MaxWalkSpeed is back
    if withFix then fix.update(ctx) end
    local t, dist, after = 0, 0, nil
    local first = true
    while t < window - 1e-9 do
        local speed = frame((first and not noDip) and "brake" or "walk")
        if first then after = speed; first = false end
        dist = dist + cmc.Velocity.X * dt
        t = t + dt
    end
    return after, dist
end
-- What the braking frame costs over the next 0.5 s: the distance without it minus with it, at the same framerate. Comparing
-- plain distances across framerates would also count how walking acceleration covers ground (106.6 units in the first
-- 0.5 s from rest at 30, 94.2 at 320; docs/findings/char-sheila.md), which is not this fix's. Within 2 units: the rest
-- (up to 1.7 above 60 FPS) is that same effect over the longer ramp from ~106 instead of ~205 (0.15 s more of
-- acceleration, which a 30 FPS frame covers at its end-of-frame speed).
local after30, dist30 = kickEnd(1 / 30, false)
local _, free30 = kickEnd(1 / 30, false, true)
local loss30 = free30 - dist30
check(math.abs(after30 - 105.57) < 0.3, "30 FPS model: braking frame ends at %.2f (measured 105.57 from 204.37)", after30)
local endLine = { string.format("kick end: 30 FPS after %.1f, costs %.2f, 0.5 s %.2f |", after30, loss30, dist30) }
for _, fps in ipairs({ 40, 60, 120, 144, 240, 320, 500 }) do
    local dt = 1 / fps
    local rawAfter, rawDist = kickEnd(dt, false)
    local fixedAfter, fixedDist = kickEnd(dt, true)
    local _, free = kickEnd(dt, false, true)
    check(math.abs((free - fixedDist) - loss30) <= 2, "kick end at %d FPS: the braking frame costs %.2f fixed, %.2f at 30 (unfixed %.2f)",
        fps, free - fixedDist, loss30, free - rawDist)
    check(math.abs(fixedAfter - after30) < 0.05, "kick end at %d FPS: braking frame ends at %.2f, 30 FPS %.2f", fps, fixedAfter, after30)
    endLine[#endLine + 1] = string.format(" %d: %.1f costs %.2f, 0.5 s %.2f (unfixed %.1f, %.2f, %.2f)", fps, fixedAfter, free - fixedDist, fixedDist, rawAfter, free - rawDist, rawDist)
end
print(table.concat(endLine))

if failures > 0 then print(failures .. " failure(s)"); os.exit(1) end
print("submelee: all passed")
-- For the game check (char_sheila_measure.ps1 measures 0.2 s, six 30 FPS frames,, before a bump on Sheila's Alp): the model's distances.
local q = {}
for _, fps in ipairs({ 30, 120, 320 }) do
    local _, fixed = kickEnd(1 / fps, fps ~= 30, false, 0.2)
    local _, raw = kickEnd(1 / fps, false, false, 0.2)
    q[#q + 1] = string.format("%d: %.2f (unfixed %.2f)", fps, fixed, raw)
end
print("kick end, 0.2 s from the braking frame: " .. table.concat(q, ", "))
