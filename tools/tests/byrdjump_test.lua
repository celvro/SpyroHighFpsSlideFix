-- Offline check of fixes/byrdjump.lua against a model of Byrd's native flappy jump (docs/findings/char-byrd.md):
-- the launch frame sets vz to 120 less a frame of gravity at 743.4/s, each later frame with Space held adds 5
-- (no gravity) up to 120, above 30 FPS the first frame after the last thrust keeps its speed, and later frames lose 238.9/s. Moves as measured: the launch frame at the mean of
-- 120 and its end speed, a thrust frame at its new speed, a gravity frame at the mean of old and new. Prints the tap
-- and hold peaks at 30, 120 and 320 FPS with the fix off and on; exits non-zero when a fixed peak is more than
-- 2% from 30 FPS's. Run: lua tools\tests\byrdjump_test.lua
local root = (arg[0]:gsub("[^/\\]+$", "")) .. "../../ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/"
package.path = root .. "?.lua;" .. package.path
package.preload["config"] = function() return { FIX_BYRD_JUMP_RAMP = true } end

local fix = require("fixes.byrdjump")

local function vec(x, y, z) return { X = x, Y = y, Z = z } end

local function run(fps, hold, useFix)
    fix.reset()
    local dt = 1 / fps
    local state = { mode = 1, vel = vec(0, 0, 0), z = 0 }
    local pawn = {
        GetAddress = function() return 1 end,
        GetClass = function() return { GetFName = function() return { ToString = function() return "BP_CPS3341_SgtByrd_C" end } end } end,
        K2_GetActorLocation = function() return vec(0, 0, state.z) end,
        K2_SetActorLocation = function(_, at) state.z = at.Z end,
    }
    local cmc = setmetatable({}, {
        __newindex = function(_, k, v) if k == "Velocity" then state.vel = vec(v.X, v.Y, v.Z) end end,
        __index = function(_, k) if k == "Velocity" then return state.vel end end,
    })
    local t, peak, launched = 0, 0, false
    local pressAt = 0.2
    for _ = 1, math.floor(3 * fps) do
        t = t + dt
        local held = t > pressAt and t <= pressAt + hold + 1e-9
        local vz = state.vel.Z
        if state.mode == 1 then
            if held and not launched then
                launched = true
                state.mode, vz = 3, 120 - 743.4 * dt
                state.z = state.z + (120 + vz) / 2 * dt -- the launch frame moves at the mean of 120 and its end speed (measured)
                state.launchFrame = true
            end
        elseif held then
            state.thrustFrames = (state.thrustFrames or 0) + 1
            -- at ~300 FPS the ability skips a thrust frame now and then (measured 2026-12-14): every 9th here
            if not (fps >= 200 and state.thrustFrames % 9 == 0) then vz = math.min(vz + 5, 120) end
            state.z = state.z + vz * dt -- a thrust frame moves at its new speed (measured)
        elseif state.thrusted and dt < 1 / 30 - 1e-4 then
            -- above 30 FPS the first frame after the last thrust keeps its speed (measured at 120 and 293)
            state.z = state.z + vz * dt
        else
            local old = vz
            vz = vz - 238.9 * dt
            state.z = state.z + (old + vz) / 2 * dt -- gravity: the mean of old and new (UE 4.19 PhysFalling)
        end
        if state.mode == 3 then
            if state.z <= 0 and vz < 0 then state.z, state.mode, vz = 0, 1, 0 end
        end
        state.thrusted = state.mode == 3 and held
        state.launchFrame = nil
        state.vel = vec(0, 0, vz)
        if useFix then
            fix.update({ pawn = pawn, cmc = cmc, dt = dt, mode = state.mode, vel = state.vel })
        end
        if state.z > peak then peak = state.z end
    end
    return peak
end

local failed = false
for _, case in ipairs({ { "tap 0.1 s", 0.1 }, { "tap 0.2 s", 0.2 }, { "hold 1 s", 1.0 } }) do
    local ref = run(30, case[2], true)
    local line = string.format("%-10s 30: %.2f", case[1], ref)
    for _, fps in ipairs({ 120, 320 }) do
        local off, on = run(fps, case[2], false), run(fps, case[2], true)
        local err = (on - ref) / ref * 100
        line = line .. string.format(" | %d: off %.2f on %.2f (%+.1f%%)", fps, off, on, err)
        if math.abs(err) > 2 then failed = true end
    end
    print(line)
end
-- A harder launch off the ground (a jump pad or knockback, 400 up) is not the flappy jump: the fix leaves its speed alone.
for _, fps in ipairs({ 120, 320 }) do
    fix.reset()
    local vel = vec(0, 0, 0)
    local cmc = setmetatable({}, {
        __newindex = function(_, k, v) if k == "Velocity" then vel = vec(v.X, v.Y, v.Z) end end,
        __index = function(_, k) if k == "Velocity" then return vel end end,
    })
    local pawn = {
        GetAddress = function() return 1 end,
        GetClass = function() return { GetFName = function() return { ToString = function() return "BP_CPS3341_SgtByrd_C" end } end } end,
        K2_GetActorLocation = function() return vec(0, 0, 0) end,
        K2_SetActorLocation = function() end,
    }
    fix.update({ pawn = pawn, cmc = cmc, dt = 1 / fps, mode = 1, vel = vel })
    vel = vec(0, 0, 400 - 238.9 / fps)
    fix.update({ pawn = pawn, cmc = cmc, dt = 1 / fps, mode = 3, vel = vel })
    if math.abs(vel.Z - (400 - 238.9 / fps)) > 1e-6 then failed = true print(string.format("FAIL %d FPS: a 400 launch was cut to %.1f", fps, vel.Z)) end
end
if failed then print("FAIL: a fixed peak is more than 2% from 30 FPS") os.exit(1) end
print("ok")
