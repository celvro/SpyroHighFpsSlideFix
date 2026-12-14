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
    aboveReferenceFps = function(dt) return dt < 1 / 30 - 1e-4 end,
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

-- A pawn without melee attacks (Spyro) is left alone.
fix.reset()
local spyro = {}
fix.update({ pawn = spyro, dt = 1 / 320 })

if failures > 0 then print(failures .. " failure(s)"); os.exit(1) end
print("submelee: all passed")
