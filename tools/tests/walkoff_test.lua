-- Drives fixes/walkoff.lua (the walk-off turn fix) against a model of what it corrects, without the game:
--   * CharacterInputComponent_Spyro.RequestGroundMovement (Ubergraph 29530-32320): per stick event, the fast
--     branch (moving forward at >= 0.75 x MaxWalkSpeed with the stick within ~105 deg of his facing:
--     MoveAlongActorForwardVector, his yaw RInterpTo'd toward the stick at speed 5) or the slow one (the stick
--     snapped to 8 ways by the signs of its axes). X then Y event per frame, each adding one vector.
--   * UE 4.19 walking: CalcVelocity with MaxAcceleration 1000, GroundFriction 8, MaxWalkSpeed 268.5 x the
--     analog modifier, and bOrientRotationToMovement at 750 deg/s (25 deg a 30 FPS frame in the game's traces).
-- Spyro walks off from a standstill with several sticks at 30, 144 and 320 FPS, fix off and on, and his yaw
-- over the first 0.5 s is compared with 30 FPS. The fixed runs must stay within LIMIT degrees; the unfixed
-- ones show the size of the bug in the model.
--
--   lua tools\tests\walkoff_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\Mods\\HighFpsSlidingAndJumpFix\\Scripts\\?.lua;" .. package.path

local LIMIT = 2.0 -- degrees: at 144 FPS a window opens up to half a 7 ms frame off 30 FPS's, 2.6 deg of turning
local MAX_WALK, ACCEL, FRICTION, ROT_RATE = 268.5, 1000, 8, 750

local engine = { frame = 0, dt = 1 / 60 }
local hooks = {}
package.preload["config"] = function() return { FIX_WALK_OFF_TURN = true } end
package.preload["lib.engine"] = function() return engine end
package.preload["lib.log"] = function() return function(...) print(string.format(...)) end end
package.preload["lib.lookup"] = function()
    return {
        watch = function() end,
        registerBlueprintHook = function(state, path, pre) hooks[path:match(":(%w+)$")] = pre; state.registered = true end,
    }
end

local function wrap(a) a = a % 360; if a > 180 then a = a - 360 end; return a end
local function sign(v) return v > 0 and 1 or (v < 0 and -1 or 0) end
local function param(v) return { get = function() return v end } end

-- One character: position does not matter, only velocity, yaw and the pending input.
local function newWorld(ctrlYaw, startYaw)
    local w = { vx = 0, vy = 0, yaw = startYaw, ix = 0, iy = 0, ctrlYaw = ctrlYaw }
    w.pawn = {
        IsValid = function() return true end,
        K2_GetActorRotation = function() return { Pitch = 0, Yaw = w.yaw, Roll = 0 } end,
        AddMovementInput = function(_, v, scale) w.ix = w.ix + v.X * scale; w.iy = w.iy + v.Y * scale end,
        INotifyForwardVectorMovement = function() end,
        GetVelocity = function() return { X = w.vx, Y = w.vy, Z = 0 } end,
        CharacterMovement = { MaxWalkSpeed = MAX_WALK },
    }
    w.pc = { IsValid = function() return true end, GetControlRotation = function() return { Pitch = -9, Yaw = w.ctrlYaw, Roll = 0 } end }
    w.component = { InputAxisLeftStickX = 0, InputAxisLeftStickY = 0, ControlledPawn = w.pawn, PlayerController = w.pc, DeltaSeconds = 0 }
    return w
end

-- RequestGroundMovement and the hooks UE4SS would call after the bodies.
local function requestGroundMovement(w, fixOn)
    local c = w.component
    local x, y = c.InputAxisLeftStickX, c.InputAxisLeftStickY
    local fy, fyaw = math.rad(w.yaw), w.yaw
    local fwdX, fwdY = math.cos(fy), math.sin(fy)
    local speed = math.sqrt(w.vx * w.vx + w.vy * w.vy)
    local forwardMoving = w.vx * fwdX + w.vy * fwdY >= 0.9
    local stickYaw = math.rad(w.ctrlYaw + math.deg(math.atan(x, y)))
    local dirOk = math.cos(math.rad(-9)) * (math.cos(stickYaw) * fwdX + math.sin(stickYaw) * fwdY) >= -0.25
    if speed >= 0.75 * MAX_WALK and forwardMoving and dirOk then
        local target = w.ctrlYaw + math.deg(math.atan(x, y))
        local d = wrap(target - fyaw)
        local yaw = math.abs(d) > 1e-4 and fyaw + d * math.min(5 * c.DeltaSeconds, 1) or target
        local len = math.sqrt(x * x + y * y)
        w.ix, w.iy = w.ix + math.cos(math.rad(yaw)) * len, w.iy + math.sin(math.rad(yaw)) * len
        if fixOn then hooks.MoveAlongActorForwardVector(param(c), param(x), param(y), param(0), param(5), param({}), param(false)) end
    elseif math.abs(x) > 0.1 or math.abs(y) > 0.1 then
        local r = math.rad(w.ctrlYaw)
        local vx, vy = math.cos(r) * sign(y) - math.sin(r) * sign(x), math.sin(r) * sign(y) + math.cos(r) * sign(x)
        local n, len = math.sqrt(vx * vx + vy * vy), math.sqrt(x * x + y * y)
        w.ix, w.iy = w.ix + vx / n * len, w.iy + vy / n * len
    end
    if fixOn then hooks.RequestGroundMovement(param(c)) end
end

-- One engine frame: the fix's tick, the stick events, then the movement component.
local function frame(w, fix, fixOn, x, y, dt)
    engine.frame = engine.frame + 1
    engine.dt = dt
    if fixOn then fix.update({ dt = dt }) end
    local c = w.component
    c.DeltaSeconds = dt
    c.InputAxisLeftStickX = x; requestGroundMovement(w, fixOn)
    c.InputAxisLeftStickY = y; requestGroundMovement(w, fixOn)
    -- ConsumeInputVector, ScaleInputAcceleration (clamped to 1), CalcVelocity.
    local ix, iy = w.ix, w.iy
    w.ix, w.iy = 0, 0
    local n = math.sqrt(ix * ix + iy * iy)
    if n > 1 then ix, iy, n = ix / n, iy / n, 1 end
    local ax, ay = ix * ACCEL, iy * ACCEL
    local maxSpeed = MAX_WALK * n
    if n > 0 then
        local speed = math.sqrt(w.vx * w.vx + w.vy * w.vy)
        local k = math.min(dt * FRICTION, 1)
        w.vx = w.vx - (w.vx - ix / n * speed) * k
        w.vy = w.vy - (w.vy - iy / n * speed) * k
        w.vx, w.vy = w.vx + ax * dt, w.vy + ay * dt
        local s = math.sqrt(w.vx * w.vx + w.vy * w.vy)
        if s > maxSpeed then w.vx, w.vy = w.vx / s * maxSpeed, w.vy / s * maxSpeed end
        -- bOrientRotationToMovement: turn toward the acceleration at RotationRate.
        local want = math.deg(math.atan(ay, ax))
        local d = wrap(want - w.yaw)
        local step = ROT_RATE * dt
        w.yaw = wrap(w.yaw + math.max(-step, math.min(step, d)))
    end
end

-- Yaw at each 1/30 s over 0.5 s after the stick leaves the dead zone.
local function walkOff(fps, fixOn, x, y, startYaw)
    package.loaded["fixes.walkoff"] = nil
    hooks = {}
    local fix = require("fixes.walkoff")
    local w = newWorld(0, startYaw)
    local dt = 1 / fps
    for _ = 1, 5 do frame(w, fix, fixOn, 0, 0, dt) end -- standing still
    local samples, t, nextSample, prevYaw = {}, 0, 1 / 30, w.yaw
    while t < 0.5 + 1e-9 do
        frame(w, fix, fixOn, x, y, dt)
        t = t + dt
        -- Interpolated to the 30 FPS frame ends, so a sample is never up to a frame late.
        while nextSample <= t + 1e-9 do
            local f = 1 - (t - nextSample) / dt
            samples[#samples + 1] = prevYaw + wrap(w.yaw - prevYaw) * f
            nextSample = nextSample + 1 / 30
        end
        prevYaw = w.yaw
    end
    return samples
end

local cases = {
    { "analog -0.048,0.895 facing 0", -0.048, 0.895, 0 },
    { "analog 0.5,0.75 facing 0", 0.5, 0.75, 0 },
    { "analog 0.9,0.3 facing 0", 0.9, 0.3, 0 },
    { "analog -0.2,0.95 facing 30", -0.2, 0.95, 30 },
    { "key S facing 0 (reversal)", 0, -1, 0 },
    { "key W facing 180 (reversal)", 0, 1, 180 },
    { "key D facing 0", 1, 0, 0 },
    { "analog -0.5,0.75 facing 180", -0.5, 0.75, 180 },
    { "key W+D facing -90", 1, 1, -90 },
    { "analog 0.3,-0.9 facing 0", 0.3, -0.9, 0 },
}
local failures = 0
for _, case in ipairs(cases) do
    local ref = walkOff(30, false, case[2], case[3], case[4])
    local line = string.format("%-30s", case[1])
    for _, fps in ipairs({ 144, 320 }) do
        for _, fixOn in ipairs({ false, true }) do
            local run = walkOff(fps, fixOn, case[2], case[3], case[4])
            local worst = 0
            for i = 1, math.min(#ref, #run) do worst = math.max(worst, math.abs(wrap(run[i] - ref[i]))) end
            line = line .. string.format("  %d %s %5.1f", fps, fixOn and "on " or "off", worst)
            if fixOn and worst > LIMIT then failures = failures + 1; line = line .. " FAIL" end
        end
    end
    print(line)
end
if failures > 0 then
    print(string.format("%d failure(s)", failures))
    os.exit(1)
end
print("all passed")
