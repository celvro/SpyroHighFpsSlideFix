-- Drives fixes/npcwalk.lua against a model of UE 4.19 walking on the 300,000 grid, so the general NPC walk
-- fix can be changed without a game restart to find out it broke.
--
-- The model: each frame the AI requests a move toward a far point (RequestedVelocity = distance / dt, so
-- it changes every frame), the movement component computes the velocity with lib/movement.lua's mirror of
-- CalcVelocity, moves by velocity * dt, the position is rounded to float32, and Velocity is reset to the
-- displacement / dt (PhysWalking). Then the mod's tick runs fixes/npcwalk.lua, as in the game.
--
-- Checks: a low-acceleration walker (the rams, 512 / 180) and a default one (2048 / 100) reach walking
-- speed at 320 FPS as at 30 (time to 90% within a 30 FPS frame), and stall without the fix; a walker below
-- its risk cap is not touched; an idle walker costs no UFunction calls and about two struct reads per
-- 1/30 s; a walker braking from a push stops as at 30 FPS; classes another module owns and the possessed pawn are left alone; a cruising default walker is
-- not looked at every frame.
--
--   lua tools\tests\npcwalk_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\Mods\\HighFpsSlidingAndJumpFix\\Scripts\\?.lua;" .. package.path

local logged = {}
package.preload["lib.log"] = function() return function(fmt, ...) logged[#logged + 1] = string.format(fmt, ...) end end
package.preload["config"] = function() return { FIX_NPC_WALK = true } end
local world = { dt = 1 / 30 }
package.preload["lib.engine"] = function()
    return { worldDeltaSeconds = function() return world.dt end }
end
local notify
NotifyOnNewObject = function(_, cb) notify = cb end

local movement = require("lib.movement")

local function f32(v) return (string.unpack("f", string.pack("f", v))) end

-- Counters of what the fix asks the fake objects (UFunction calls and struct reads cost the most).
local counts
local function resetCounts() counts = { calls = 0, structs = 0 } end
resetCounts()

local nextAddress = 0x1000
local function makeWalker(opts)
    nextAddress = nextAddress + 0x100
    local cmc = {
        MovementMode = 2, MaxAcceleration = opts.accel, MaxWalkSpeed = opts.speed, MinAnalogWalkSpeed = 0,
        GroundFriction = 8, BrakingDecelerationWalking = opts.braking or opts.speed * 4, BrakingFriction = 0,
        BrakingFrictionFactor = 2, bUseSeparateBrakingFriction = false,
        bRequestedMoveUseAcceleration = true, bRequestedMoveWithMaxSpeed = false,
        AnalogInputModifier = 0,
        vel = { X = 0, Y = 0, Z = 0 }, req = { X = 0, Y = 0, Z = 0 },
    }
    local cmcObj = setmetatable({}, {
        __index = function(_, k)
            if k == "Velocity" then counts.structs = counts.structs + 1; local v = cmc.vel; return { X = v.X, Y = v.Y, Z = v.Z } end
            if k == "RequestedVelocity" then counts.structs = counts.structs + 1; local v = cmc.req; return { X = v.X, Y = v.Y, Z = v.Z } end
            if k == "Acceleration" then counts.structs = counts.structs + 1; return { X = 0, Y = 0, Z = 0 } end
            if k == "IsValid" then return function() return true end end
            if k == "IsComponentTickEnabled" then return function() counts.calls = counts.calls + 1; return true end end
            if k == "GetCurrentAcceleration" then return function() counts.calls = counts.calls + 1; return { X = 0, Y = 0, Z = 0 } end end
            return cmc[k]
        end,
        __newindex = function(_, k, v)
            if k == "Velocity" then cmc.vel = { X = v.X, Y = v.Y, Z = v.Z or 0 } else cmc[k] = v end
        end,
    })
    local w = { cmc = cmc, x = opts.x, y = opts.y, address = nextAddress, dilation = 1, class = opts.class or "BP_Test_C",
        target = opts.target }
    w.actor = setmetatable({}, {
        __index = function(_, k)
            if k == "CustomTimeDilation" then return w.dilation end
            if k == "CharacterMovement" then return cmcObj end
            if k == "IsValid" then return function() return not w.freed end end
            if k == "GetAddress" then return function() return w.address end end
            if k == "GetClass" then
                return function() return { GetFName = function() return { ToString = function() return w.class end } end } end
            end
            if k == "IsPlayingRootMotion" then return function() counts.calls = counts.calls + 1; return false end end
            if k == "K2_GetActorLocation" then
                return function() counts.calls = counts.calls + 1; return { X = w.x, Y = w.y, Z = 100 } end
            end
        end,
        __newindex = function(_, k, v) if k == "CustomTimeDilation" then w.dilation = f32(v) end end,
    })
    w.cmcObj = cmcObj
    return w
end

-- One engine frame for a walker: AI request, CalcVelocity, the move, the rounding, the velocity reset.
local function engineTick(w, dt)
    local cmc = w.cmc
    local d = dt * w.dilation
    if w.walking and d > 0 then
        local tx, ty = w.target[1] - w.x, w.target[2] - w.y
        cmc.req = { X = tx / d, Y = ty / d, Z = 0 }
        local vx, vy = movement.calcRequestedWalkingVelocity(w.cmcObj, cmc.vel.X, cmc.vel.Y, cmc.req, d)
        local nx, ny = f32(w.x + vx * d), f32(w.y + vy * d)
        cmc.vel = { X = (nx - w.x) / d, Y = (ny - w.y) / d, Z = 0 }
        w.x, w.y = nx, ny
    elseif w.coasting and d > 0 then
        -- No request, no input: Walking braking from the velocity left over, then the same rounding.
        local vx, vy = movement.calcWalkingVelocity(w.cmcObj, cmc.vel.X, cmc.vel.Y, 0, 0, d)
        local nx, ny = f32(w.x + vx * d), f32(w.y + vy * d)
        cmc.vel = { X = (nx - w.x) / d, Y = (ny - w.y) / d, Z = 0 }
        w.x, w.y = nx, ny
    elseif not w.walking then
        cmc.vel = { X = 0, Y = 0, Z = 0 }
    end
end

local failures = 0
local function check(cond, fmt, ...)
    local msg = string.format(fmt, ...)
    if cond then print("ok   " .. msg) else print("FAIL " .. msg); failures = failures + 1 end
end

-- Fresh copy of the fix module for each scenario.
local function loadFix(enabled)
    package.loaded["fixes.npcwalk"] = nil
    package.preload["config"] = function() return { FIX_NPC_WALK = enabled } end
    package.loaded["config"] = nil
    local fix = require("fixes.npcwalk")
    return fix
end

local PC = setmetatable({}, { __index = function(_, k) if k == "IsValid" then return function() return true end end end })

-- Runs one walker: stands for `idle` seconds, then walks for `walk` seconds. Returns the time from the
-- start of the walk to 90% of the asked speed (nil if never), and the speed after 0.5 s.
local function run(opts)
    local fix = loadFix(opts.fixOn ~= false)
    local w = makeWalker(opts)
    world.dt = 1 / opts.fps
    if opts.fixOn ~= false then notify(w.actor) end
    local ctx = { pc = PC, pawn = opts.pawn and w.actor or nil }
    local t, t90, startedAt = 0, nil, nil
    local idle, walk = opts.idle or 1, opts.walk or 1.5
    local frames = math.floor((idle + walk) * opts.fps + 0.5)
    local idleCounts, walkCounts
    for i = 1, frames do
        if t >= idle and not w.walking then
            w.walking = true; startedAt = t
            idleCounts = { calls = counts.calls, structs = counts.structs }
        end
        if i == 1 then resetCounts() end
        -- Frame times jitter by a fraction of a percent, as in the game (even capped): the AI's request
        -- then changes every frame, which is how the fix tells a live request from a left-over one.
        world.dt = f32(1 / opts.fps * (1 + 0.004 * math.sin(i * 1.7)))
        engineTick(w, world.dt)
        if fix.enabled then fix.update(ctx) end
        t = t + world.dt
        if w.walking and not t90 then
            local v = w.cmc.vel
            if math.sqrt(v.X * v.X + v.Y * v.Y) >= 0.9 * opts.speed then t90 = t - startedAt end
        end
    end
    walkCounts = { calls = counts.calls - idleCounts.calls, structs = counts.structs - idleCounts.structs }
    return { t90 = t90, idle = idleCounts, walk = walkCounts, dilation = w.dilation, x = w.x, y = w.y }
end

local function fmt(v) return v and string.format("%.3f", v) or "never" end

-- A heading off both axes, on the 300,000 grid (1/32 steps on both axes).
local POS = { x = 300100.5, y = -299850.25 }
local FAR = { 300100.5 + 30000, -299850.25 + 17000 }

for _, c in ipairs({
    { name = "ram 512/180", accel = 512, speed = 180 },
    { name = "default 2048/100", accel = 2048, speed = 100 },
    { name = "sheep 1200/200", accel = 1200, speed = 200 },
}) do
    local base = { accel = c.accel, speed = c.speed, x = POS.x, y = POS.y, target = FAR }
    local function with(t) local r = {} for k, v in pairs(base) do r[k] = v end for k, v in pairs(t) do r[k] = v end return r end
    local ref = run(with({ fps = 30 }))
    local off = run(with({ fps = 320, fixOn = false }))
    local on = run(with({ fps = 320 }))
    print(string.format("%-18s t90: 30 FPS %s, 320 unfixed %s, 320 fixed %s", c.name, fmt(ref.t90), fmt(off.t90), fmt(on.t90)))
    check(ref.t90 ~= nil, "%s reaches speed at 30 FPS", c.name)
    check(off.t90 == nil or off.t90 > ref.t90 + 1 / 30, "%s is slow at 320 FPS without the fix (the model reproduces the bug)", c.name)
    check(on.t90 ~= nil and math.abs(on.t90 - ref.t90) <= 1 / 30, "%s at 320 FPS reaches speed within a 30 FPS frame of 30 FPS", c.name)
    check(on.dilation == 1, "%s: no 30 FPS portions on open ground (dilation %.3f)", c.name, on.dilation)
    local dist30 = math.sqrt((ref.x - POS.x) ^ 2 + (ref.y - POS.y) ^ 2)
    local dist320 = math.sqrt((on.x - POS.x) ^ 2 + (on.y - POS.y) ^ 2)
    -- Two 30 FPS frames of slack: the fix sees a start up to one 1/30 s look late, and this model starts
    -- 30 FPS exactly on a frame, where the game's 30 FPS starts on the frame after the AI decides.
    check(math.abs(dist320 - dist30) <= 0.02 * dist30 + 2 * c.speed / 30, "%s: distance walked %.1f at 320 against %.1f at 30", c.name, dist320, dist30)
    -- Idle: one second at 320 FPS standing still. The first look reads the location (one call);
    -- after that only property reads every 1/30 s.
    check(on.idle.calls <= 4, "%s idle: %d UFunction calls in 1 s at 320 FPS", c.name, on.idle.calls)
    check(on.idle.structs <= 70, "%s idle: %d struct reads in 1 s at 320 FPS (about two per 1/30 s)", c.name, on.idle.structs)
end

-- Cruising: a default walker at 320 FPS is at speed after a few frames; it must not be looked at every
-- frame for the rest of the walk.
do
    local r = run({ fps = 320, accel = 2048, speed = 100, x = POS.x, y = POS.y, target = FAR, walk = 3 })
    local perFrame = r.walk.calls / (3 * 320)
    check(perFrame < 0.5, "default walker cruising: %.2f UFunction calls a frame over a 3 s walk", perFrame)
end

-- Below its cap: a default walker at 144 FPS (cap 181) is not touched once it has been looked at.
do
    local r = run({ fps = 144, accel = 2048, speed = 100, x = POS.x, y = POS.y, target = FAR })
    check(r.walk.calls == 0 and r.walk.structs == 0, "default walker at 144 FPS: %d calls, %d struct reads while walking",
        r.walk.calls, r.walk.structs)
end

-- A class another module owns, and the possessed pawn, are left alone.
do
    local r = run({ fps = 320, accel = 512, speed = 180, x = POS.x, y = POS.y, target = FAR, class = "BP_LavaLizard_C" })
    check(r.walk.calls == 0 and r.idle.calls == 0, "lava lizard (lizard.lua's) never touched")
    local p = run({ fps = 320, accel = 512, speed = 180, x = POS.x, y = POS.y, target = FAR, pawn = true })
    check(p.walk.calls == 0, "possessed pawn not corrected (%d calls)", p.walk.calls)
end

-- Braking from a push with nothing asking it to move (Lost Fleet's Hunter: 650 / 400, braking 150, pushed to
-- (48, 36) by tools/tests/game/hunter_brake.ps1): 30 FPS comes to rest; 320 without the fix creeps on one
-- step a frame; with it, it stops within a 30 FPS frame's travel of 30 FPS.
local function push(fps, fixOn)
    local fix = loadFix(fixOn)
    local w = makeWalker({ accel = 650, speed = 400, braking = 150, x = POS.x, y = POS.y, class = "BP_CNS3707_HunterSkater_C" })
    if fixOn then notify(w.actor) end
    local ctx = { pc = PC }
    local frames, pushAt = math.floor(2.5 * fps + 0.5), math.floor(0.5 * fps + 0.5)
    local at05
    for i = 1, frames do
        world.dt = f32(1 / fps * (1 + 0.004 * math.sin(i * 1.7)))
        if i == pushAt then w.coasting = true; w.cmc.vel = { X = 48, Y = 36, Z = 0 }; w.x0, w.y0 = w.x, w.y end
        engineTick(w, world.dt)
        if fix.enabled then fix.update(ctx) end
        if i == pushAt + math.floor(0.5 * fps + 0.5) then at05 = math.sqrt(w.cmc.vel.X ^ 2 + w.cmc.vel.Y ^ 2) end
    end
    return math.sqrt((w.x - w.x0) ^ 2 + (w.y - w.y0) ^ 2), at05
end
do
    local d30, v30 = push(30, true)
    local doff, voff = push(320, false)
    local don, von = push(320, true)
    print(string.format("braking (Hunter) moved in 2 s: 30 FPS %.1f (speed at 0.5 s %.1f), 320 unfixed %.1f (%.1f), 320 fixed %.1f (%.1f)",
        d30, v30, doff, voff, don, von))
    check(v30 == 0, "braking at 30 FPS comes to rest within 0.5 s")
    check(voff > 0, "braking at 320 FPS without the fix still moves at 0.5 s (the model reproduces the creep)")
    -- The idle look notices the push up to 1/30 s late: one 30 FPS frame of the push (60 / 30 units), plus rounding.
    check(von == 0 and math.abs(don - d30) <= 1.25 * 60 / 30, "braking at 320 FPS with the fix: at rest by 0.5 s, %.1f units against %.1f", don, d30)
end

-- At 30 FPS nothing is touched after the first looks.
do
    local r = run({ fps = 30, accel = 512, speed = 180, x = POS.x, y = POS.y, target = FAR })
    check(r.walk.calls == 0, "30 FPS: %d calls while walking", r.walk.calls)
end

for _, line in ipairs(logged) do if os.getenv("NPCWALK_LOG") or line:match("error") then print("log: " .. line) end end
if failures > 0 then
    print(string.format("%d failure(s)", failures))
    os.exit(1)
end
print("all passed")
