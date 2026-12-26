-- Skateboard wipeouts and mid-air levelling on the probe's sky floor, recorded every frame. Loaded by skateboard.ps1:
-- SKATE.room(), SKATE.board(), SKATE.home(), SKATE.crash(), SKATE.tip(), SKATE.report(), SKATE.trace(file).
local UEHelpers = require("UEHelpers")
local controller = require("lib.controller")
local sp3char = require("tools.sp3char")
local gameplay = UEHelpers.GetGameplayStatics()
local LIFT, SHOVE = 60, 480        -- dropped sideways: a landing at 360 or more across the board is a wipeout
local SHOVE_AT = 0.1               -- once he is in the air: on the ground the board drops its sideways speed
local FROM, TO = 350, 50           -- the speeds a wipeout's slowing down is timed and measured between
local TIP_LIFT, TIP = 450, 40      -- dropped on its side, in degrees
local TILT_FROM, TILT_TO = 30, 6   -- the tilts its levelling is timed between
local NO_CRASH, TIMEOUT, TIP_TIME = 1.5, 5, 1.2
local NO_HARM = { "DamageSystem.CannotTakeDamage", "DamageSystem.CannotTakeWorldDamage" } -- either keeps a landing from being a wipeout

SKATE = {}
local run = nil

local function skating(cmc) return cmc.MovementMode == 6 and cmc.CustomMovementMode == 4 end

local function harmless(pawn)
    for _, name in ipairs(NO_HARM) do
        if pawn.AbilitySystem:HasMatchingGameplayTag({ TagName = FName(name) }) == true then return 1 end
    end
    return 0
end

-- Onto a flat floor above the level; the ride and the wipeouts stay on it.
function SKATE.room()
    local pc = controller.get()
    return sp3char.enterRoom(pc.Pawn, pc)
end

-- Spyro onto a skateboard where he stands, by the level's own trigger event.
function SKATE.board()
    local pawn = controller.get().Pawn
    if skating(pawn.CharacterMovement) then return "skating" end
    local volume = FindFirstOf("BP_SkateboardTriggerVolume_C")
    if not (volume and volume:IsValid()) then return "no skateboard here" end
    volume:ForceEnterTrigger(pawn)
    return "waiting"
end

-- Where every run starts: the spot he rests on, on the board.
function SKATE.home()
    local at = controller.get().Pawn:K2_GetActorLocation()
    SKATE.spot = { X = at.X, Y = at.Y, Z = at.Z }
    return string.format("home %.0f %.0f %.1f", at.X, at.Y, at.Z)
end

local function stop(why) run.done, run.why = true, why end

local function degrees(cos) return math.deg(math.acos(math.max(-1, math.min(1, cos)))) end

-- Where between two frames `key` passed `value`, if it did.
local function crossed(before, now, key, value)
    if not before or before[key] < value or now[key] > value or before[key] == now[key] then return end
    local share = (before[key] - value) / (before[key] - now[key])
    local at = {}
    for _, k in ipairs { "t", "x", "y" } do at[k] = before[k] + (now[k] - before[k]) * share end
    -- What decays does so exponentially: the time goes by the logarithm, the distance by the value.
    if now[key] > 0 then at.t = before.t + (now.t - before.t) * math.log(before[key] / value) / math.log(before[key] / now[key]) end
    return at
end

local function tick()
    local pawn = controller.get().Pawn
    local cmc = pawn.CharacterMovement
    local at, v = pawn:K2_GetActorLocation(), cmc.Velocity
    local speed = math.sqrt(v.X * v.X + v.Y * v.Y)
    run.t, run.frames = run.t + gameplay:GetWorldDeltaSeconds(pawn), run.frames + 1
    local now = { t = run.t, x = at.X, y = at.Y, z = at.Z, speed = speed }
    local before = run.before
    run.before = now
    local up = pawn:GetActorUpVector()
    run.rows[#run.rows + 1] = string.format("%.5f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%s,%.5f", run.t, at.X, at.Y, at.Z, v.X, v.Y, v.Z,
        degrees(up.Z), tostring(skating(cmc) and cmc:IsSkateboardCrashing() == true), cmc.SkateTuning.CrashFriction)
    if not skating(cmc) then return stop(run.crash and "ok" or "off the board") end
    if run.what == "tip" then
        if not run.tipped then
            if run.t < SHOVE_AT then return end
            run.tipped = true
            pawn:K2_SetActorLocationAndRotation(at, { Pitch = 0, Yaw = 0, Roll = TIP }, false, {}, true)
            cmc.Velocity = { X = 0, Y = 0, Z = v.Z }
            now.tilt = TIP
            return
        end
        now.tilt = degrees(pawn:GetActorUpVector().Z)
        run.share = cmc.SkateTuning.AirLevelInterp
        run.first = run.first or crossed(before, now, "tilt", TILT_FROM)
        run.last = run.last or crossed(before, now, "tilt", TILT_TO)
        run.lowest = math.min(run.lowest or 180, now.tilt)
        if run.last or run.t > TIP_TIME then stop("ok") end
        return
    end
    local crashing = cmc:IsSkateboardCrashing() == true
    if not run.crash then
        if not run.shoved and run.t >= SHOVE_AT then
            run.shoved = true
            cmc.Velocity = { X = 0, Y = SHOVE, Z = v.Z }
        end
        run.harmless = math.max(run.harmless or 0, harmless(pawn))
        if crashing then
            run.crash = now
        elseif run.t > NO_CRASH then
            stop("nocrash")
        end
        return
    end
    if not crashing then return stop("ok") end
    run.share = cmc.SkateTuning.CrashFriction
    run.first = run.first or crossed(before, now, "speed", FROM)
    run.last = run.last or crossed(before, now, "speed", TO)
    if run.t > TIMEOUT then stop("timeout") end
end

function SKATE.crashing()
    local cmc = controller.get().Pawn.CharacterMovement
    return skating(cmc) and cmc:IsSkateboardCrashing() == true
end

local function start(what, lift, roll, velocity)
    if run and not run.done then return "busy" end
    if SKATE.crashing() then return "wiped out" end
    local pawn, home = controller.get().Pawn, SKATE.spot
    pawn:K2_SetActorLocationAndRotation({ X = home.X, Y = home.Y, Z = home.Z + lift }, { Pitch = 0, Yaw = 0, Roll = roll }, false, {}, true)
    pawn.CharacterMovement.Velocity = velocity
    local this = { what = what, t = 0, frames = 0, rows = {}, done = false }
    run = this
    LoopInGameThreadAfterFrames(1, function()
        if this.done then return true end
        local ok, err = pcall(tick)
        if not ok then stop("error: " .. tostring(err)) end
        return this.done
    end)
    return "started"
end

function SKATE.crash() return start("crash", LIFT, 0, { X = 0, Y = 0, Z = -1 }) end

function SKATE.tip() return start("tip", TIP_LIFT, 0, { X = 0, Y = 0, Z = -1 }) end

-- decay: how fast the speed, or the tilt, is lost per second (ln). slide, stop: the distance and time between FROM and TO.
function SKATE.report()
    if not run then return "no run" end
    if not run.done then return "running" end
    local a, b, tip = run.first, run.last, run.what == "tip"
    local fps, share = run.frames / run.t, run.share or -1
    if tip then
        if not (a and b) then return string.format("%s nolevel lowest=%.1f share=%.5f fps=%.0f", run.why, run.lowest or -1, share, fps) end
        return string.format("ok decay=%.3f share=%.5f fps=%.0f", math.log(TILT_FROM / TILT_TO) / (b.t - a.t), share, fps)
    end
    if not (run.why == "ok" and a and b) then
        local at = run.before or { speed = -1, z = 0 }
        return string.format("%s from=%.0f speed=%.0f z=%+.1f harmless=%d t=%.2f share=%.5f fps=%.0f", run.why == "ok" and "short" or run.why,
            run.crash and run.crash.speed or 0, at.speed, at.z - SKATE.spot.Z, run.harmless or -1, run.t, share, fps)
    end
    return string.format("ok decay=%.3f slide=%.1f stop=%.3f lasted=%.2f from=%.0f share=%.5f fps=%.0f", math.log(FROM / TO) / (b.t - a.t),
        math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2), b.t - a.t, run.t - run.crash.t, run.crash.speed, share, fps)
end

function SKATE.trace(file)
    local f = assert(io.open(file, "w"))
    f:write("t,x,y,z,vx,vy,vz,tilt,crashing,friction\n", table.concat(run.rows, "\n"), "\n")
    f:close()
    return "written"
end

return "loaded"
