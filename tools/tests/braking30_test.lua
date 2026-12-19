-- fixes/walking.lua's FIX_BRAKING_30FPS: a stop covers the 30 FPS distance (docs/findings/braking.md).
-- The engine stand-in is lib/movement.lua's braking mirror plus PhysWalking's float32 position rounding far from the origin.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\Mods\\HighFpsSlidingAndJumpFix\\Scripts\\?.lua;" .. package.path

package.preload["lib.log"] = function() return function() end end
package.preload["lib.lookup"] = function() return { registerBlueprintHook = function() end } end
local config = require("config")
local movement = require("lib.movement")

local function f32(x)
    return string.unpack("f", string.pack("f", x))
end

local failures = 0
local function check(ok, text)
    print((ok and "ok    " or "FAIL  ") .. text)
    if not ok then failures = failures + 1 end
end

-- One stop from a run of `hold` seconds. Returns the distance from the last frame at top speed to standstill.
local function stop(fps, params, fixOn, origin)
    package.loaded["fixes.walking"] = nil
    config.FIX_BRAKING_30FPS = fixOn
    local fix = require("fixes.walking")
    local dt = 1 / fps
    local pos = { X = origin, Y = origin, Z = 0 }
    local cmc = {
        MaxAcceleration = params.accel, MaxWalkSpeed = params.speed, MinAnalogWalkSpeed = 0,
        GroundFriction = 8, BrakingFrictionFactor = 2, bUseSeparateBrakingFriction = false, BrakingFriction = 0,
        BrakingDecelerationWalking = params.decel, WalkableFloorZ = 0.71,
        RequestedVelocity = { X = 0, Y = 0, Z = 0 },
        Velocity = { X = 0, Y = 0, Z = 0 },
    }
    local accel = { X = 0, Y = 0, Z = 0 }
    function cmc:GetCurrentAcceleration() return accel end
    local pawn = {}
    function pawn:GetAddress() return 1 end
    function pawn:IsPlayingRootMotion() return false end
    function pawn:K2_GetActorLocation() return pos end
    function pawn:K2_AddActorWorldOffset(o)
        pos = { X = f32(pos.X + o.X), Y = f32(pos.Y + o.Y), Z = pos.Z }
    end
    local top, lastTopX, t = 0, nil, 0
    for frame = 1, fps * 4 do
        t = frame * dt
        accel.X = t <= params.hold and params.accel or 0
        local v = cmc.Velocity
        local vx, vy = movement.calcWalkingVelocity(cmc, v.X, v.Y, accel.X, 0, dt)
        local nx, ny = pos.X + vx * dt, pos.Y + vy * dt
        if origin ~= 0 then nx, ny = f32(nx), f32(ny) end
        local mx, my = (nx - pos.X) / dt, (ny - pos.Y) / dt
        pos = { X = nx, Y = ny, Z = 0 }
        cmc.Velocity = { X = mx, Y = my, Z = 0 }
        fix.update({ pawn = pawn, cmc = cmc, pc = {}, dt = dt, mode = 1, vel = cmc.Velocity })
        local speed = math.sqrt(cmc.Velocity.X ^ 2 + cmc.Velocity.Y ^ 2)
        if accel.X ~= 0 then
            top = math.max(top, math.sqrt(vx * vx + vy * vy))
        elseif math.sqrt(vx * vx + vy * vy) >= 0.995 * top then
            lastTopX = pos.X
        elseif lastTopX == nil then
            lastTopX = pos.X - vx * dt -- braking began this frame: from where it started
        end
        if accel.X == 0 and speed == 0 and vx == 0 then return pos.X - lastTopX end
    end
    return math.huge
end

local cases = {
    { name = "Sheila", speed = 315, accel = 650, decel = 150, hold = 1.4 },
    { name = "Spyro", speed = 268.5, accel = 1000, decel = 100, hold = 0.8 },
}
for _, c in ipairs(cases) do
    for _, origin in ipairs({ 0, 300000 }) do
        local ref = stop(30, c, true, origin)
        local where = origin == 0 and "at the origin" or "300000 out"
        for _, fps in ipairs({ 31, 32, 33, 34, 60, 144, 240, 320, 500 }) do
            local off = stop(fps, c, false, origin)
            local on = stop(fps, c, true, origin)
            -- 31-34 FPS frames are too coarse for 0.3 units: there it only has to come out nearer 30 FPS than the engine alone.
            local close = math.abs(on - ref) <= 0.3 or (fps < 60 and math.abs(on - ref) <= math.abs(off - ref))
            check(close, string.format("%s %s, %d FPS: %.2f with the fix (30 FPS %.2f, without %.2f)",
                c.name, where, fps, on, ref, off))
        end
    end
end
config.FIX_BRAKING_30FPS = true
if failures > 0 then
    print(failures .. " failure(s)")
    os.exit(1)
end
print("all passed")
