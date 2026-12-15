-- Offline check of fixes/subjump.lua against a model of the sub-characters' native held jump
-- (docs/findings/char-bentley.md, "Held jump"), measured on Bentley at 30/60/144/240/320 FPS:
--   * the launch frame starts at v0 = sqrt(2 g heightMin) and moves at the mean of v0 and its end speed;
--   * while the button is held at a frame's start, frames ceil(holdRange.X/dt) + 1 ... + n - 1 after the launch frame
--     (n = ceil((holdRange.Y - holdRange.X)/dt)) each add 3 x holdForce / n at the frame's start;
--   * every frame then falls under gravity, moving at the mean of its start and end speeds (UE 4.19 PhysFalling).
-- For Bentley this model gives the measured held apexes (34.46 at 30, 36.23 at 60, 36.68 at 144, 37.39 at 320).
-- Prints the apex for full holds and releases at 30 FPS and at higher rates with the fix off and on, per character;
-- in brackets the fix reading the native boost alone (no button read). Exits non-zero when a fixed apex is more than 2% (or 0.5 units) from 30 FPS's.
-- Run: lua tools\tests\subjump_test.lua
local root = (arg[0]:gsub("[^/\\]+$", "")) .. "../../ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/"
package.path = root .. "?.lua;" .. package.path
package.preload["config"] = function() return { FIX_SUBCHAR_HELD_JUMP = true } end
package.preload["lib.log"] = function() return function() end end

FName = function(s) return s end -- UE4SS global
local fix = require("fixes.subjump")

local function vec(x, y, z) return { X = x, Y = y, Z = z } end
local function name(s) return { ToString = function() return s end } end

local CHARACTERS = {
    { "Bentley", { heightMin = 20, hold = 35, x = 0.1, y = 0.175, g = 735 } },
    { "Agent 9", { heightMin = 40, hold = 35, x = 0.1, y = 0.175, g = 735 } },
    { "Sheila", { heightMin = 53.5, hold = 62.25, x = 0.1, y = 0.175, g = 735, doubleVz = 286.9 } },
}

-- One jump: the button pressed at a frame boundary and held for `hold` seconds; returns the apex.
-- double: the native double jump at that time after the launch (vz set to doubleVz, no hold boost: docs/findings/char-sheila.md).
local function run(c, fps, hold, useFix, noButton, double)
    fix.reset()
    local dt = 1 / fps
    local abil = { Name = name("Jump"), Enabled = true }
    local sp3 = {
        IsValid = function() return true end,
        m_abilSet = { m_abils = { abil } },
        m_jump = { m_heightMin = c.heightMin, m_holdForce = c.hold, m_holdRange = { X = c.x, Y = c.y } },
    }
    local state = { mode = 1, vel = vec(0, 0, 0), z = 0 }
    local pawn = {
        SP3_Character = sp3,
        GetAddress = function() return 1 end,
        K2_GetActorLocation = function() return vec(0, 0, state.z) end,
        K2_SetActorLocation = function(_, at) state.z = at.Z end,
    }
    -- the jump key as the engine reads it at this tick: down until `hold` after the launch frame's start
    local pc = {
        IsInputKeyDown = function(_, key)
            if noButton == "error" then error("no key state") end
            if noButton == "rebound" then return false end -- jump moved to a key the fix does not read
            return key.KeyName == "SpaceBar" and (state.e or 0) < hold - 1e-9
        end,
    }
    local cmc = setmetatable({}, {
        __newindex = function(_, k, v) if k == "Velocity" then state.vel = vec(v.X, v.Y, v.Z) end end,
        __index = function(_, k)
            if k == "Velocity" then return state.vel end
            if k == "GetGravityZ" then return function() return -c.g end end
        end,
    })
    local first = math.ceil(c.x / dt - 1e-6) + 1
    local n = math.ceil((c.y - c.x) / dt - 1e-6)
    local boost = 3 * c.hold / n
    local frame, peak = nil, 0 -- frames since the launch frame
    local doubled = false
    for i = 1, math.floor(3 * fps) do
        local vz = state.vel.Z
        if i == 10 then
            frame = 0
            state.mode = 3
            local v0 = math.sqrt(2 * c.g * c.heightMin)
            vz = v0 - c.g * dt
            state.z = state.z + (v0 + vz) / 2 * dt
        elseif frame then
            frame = frame + 1
            local start = vz
            if frame >= first and frame < first + n and frame * dt < hold - 1e-9 and not doubled then start = start + boost end
            if double and not doubled and frame * dt >= double - 1e-9 then doubled = true start = c.doubleVz end
            vz = start - c.g * dt
            state.z = state.z + (start + vz) / 2 * dt
            if state.z <= 0 and vz < 0 then state.z, state.mode, vz, frame = 0, 1, 0, nil end
        end
        state.e = frame and (frame + 1) * dt or nil
        state.vel = vec(0, 0, vz)
        if useFix then fix.update({ pc = pc, pawn = pawn, cmc = cmc, dt = dt, mode = state.mode, vel = state.vel }) end
        if state.z > peak then peak = state.z end
        if i > 10 and not frame then break end
    end
    return peak
end

local failed = false
for _, entry in ipairs(CHARACTERS) do
    local who, c = entry[1], entry[2]
    print(who)
    for _, case in ipairs({ { "tap 0.05", 0.05 }, { "rel 0.12", 0.12 }, { "rel 0.15", 0.15 }, { "rel 0.19", 0.19 }, { "hold", 1.0 } }) do
        local ref = run(c, 30, case[2], true)
        local line = string.format("  %-9s 30: %6.2f", case[1], ref)
        for _, fps in ipairs({ 60, 100, 144, 240, 320 }) do
            local off, on = run(c, fps, case[2], false), run(c, fps, case[2], true)
            local native = run(c, fps, case[2], true, "error")
            local rebound = run(c, fps, case[2], true, "rebound")
            line = line .. string.format(" | %d: %6.2f -> %6.2f (%6.2f)", fps, off, on, native)
            -- a rebound key must fall back to the native boost exactly, never lose the kicks
            if math.abs(rebound - native) > 1e-6 then failed = true line = line .. string.format(" REBOUND %.2f", rebound) end
            if math.abs(on - ref) > math.max(0.02 * ref, 0.5) then failed = true line = line .. " FAIL" end
        end
        print(line)
    end
end
-- A double jump with the button held (Sheila): the native double jump has no hold boost, so the fix must add none.
for _, entry in ipairs(CHARACTERS) do
    local who, c = entry[1], entry[2]
    if c.doubleVz then
        for _, at in ipairs({ 0.3, 0.45, 0.6 }) do
            local ref = run(c, 30, 1.5, true, nil, at)
            local line = string.format("%s double at %.2f s, held  30: %6.2f", who, at, ref)
            for _, fps in ipairs({ 60, 144, 320 }) do
                local off, on = run(c, fps, 1.5, false, nil, at), run(c, fps, 1.5, true, nil, at)
                local native = run(c, fps, 1.5, true, "error", at)
                line = line .. string.format(" | %d: %6.2f -> %6.2f (%6.2f)", fps, off, on, native)
                if math.abs(on - ref) > math.max(0.02 * ref, 0.5) or math.abs(native - ref) > math.max(0.02 * ref, 0.5) then failed = true line = line .. " FAIL" end
            end
            print(line)
        end
    end
end
if failed then print("FAIL: a fixed apex is more than 2% (0.5 units) from 30 FPS") os.exit(1) end
print("ok")
