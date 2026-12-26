-- One charge of `hold` seconds, `after` seconds into a tap jump (below 0: on the ground); repeats: pressed every frame, as a pad does.
-- For charge_release.ps1: CHARGETAP.start(after, hold, repeats), CHARGETAP.report(), CHARGETAP.trace(file).
local UEHelpers = require("UEHelpers")
local controller = require("lib.controller")
local input = require("lib.input")
local gameplay = UEHelpers.GetGameplayStatics()
local JUMP_HOLD, TIMEOUT = 0.1, 6

CHARGETAP = {}
local run = nil

local function stop(why)
    run.done, run.why = true, why
    local pc = controller.get()
    input.clear(pc.Pawn, pc)
end

local function tick()
    local pc = controller.get()
    local pawn = pc.Pawn
    local dt = gameplay:GetWorldDeltaSeconds(pawn)
    local cmc = pawn.CharacterMovement
    local at, v = pawn:K2_GetActorLocation(), cmc.Velocity
    local speed = math.sqrt(v.X * v.X + v.Y * v.Y)
    run.t, run.frames = run.t + dt, run.frames + 1
    -- Times count from the end of the first tick, which sends the jump: at 30 FPS that tick alone is 1/30 s.
    run.begin = run.begin or run.t
    run.rows[#run.rows + 1] = string.format("%.5f,%.5f,%.2f,%.2f,%.2f,%.2f,%.2f,%d,%s,%s", run.t - run.begin, dt, at.X, at.Y, at.Z,
        speed, v.Z, cmc.MovementMode, tostring(run.pressed ~= nil), tostring(pawn.bIsChargePressed))
    if not run.from and run.pressed then
        -- the first frame that saw the button
        run.from, run.mode, run.fromTime = run.before, cmc.MovementMode, run.t - dt
    end
    run.before = { X = at.X, Y = at.Y }
    if run.from then
        if speed > run.peak + 0.5 then run.peak, run.peakTime = speed, run.t - run.fromTime end
        run.distance = math.sqrt((at.X - run.from.X) ^ 2 + (at.Y - run.from.Y) ^ 2)
        if run.mode == 3 and not run.landed and cmc.MovementMode == 1 then run.landed = run.t - run.fromTime end
        if speed == 0 and run.peak > 0 and cmc.MovementMode == 1 then return stop("ok") end
    end
    if run.t > TIMEOUT then return stop("timeout") end
    -- What is sent now is read by the next frame; the nearest frame edge counts.
    local function due(time) return run.t - run.begin >= time - 0.5 * dt end
    if run.after >= 0 and not due(JUMP_HOLD) then input.press("jump") else input.release("jump") end
    if due(math.max(run.after, 0)) and not run.pressed then
        run.pressed = run.t - run.begin
        input.press("charge")
    elseif run.pressed and due(run.pressed + run.hold) then
        input.release("charge")
    end
    input.apply(pawn, pc)
    if run.repeats and input.held("charge") then input.component(pawn, pc):InputAction_FaceLeft(true) end
end

function CHARGETAP.start(after, hold, repeats)
    if run and not run.done then return "busy" end
    local this = { after = after, hold = hold, repeats = repeats, t = 0, frames = 0, peak = 0, peakTime = 0, distance = 0, rows = {}, done = false }
    run = this
    LoopInGameThreadAfterFrames(1, function()
        if not this.done then
            local ok, err = pcall(tick)
            if not ok then stop("error: " .. tostring(err)) end
        end
        return this.done
    end)
    return "started"
end

function CHARGETAP.report()
    if not run.done then return "running" end
    return string.format("%s mode=%d peak=%.1f climb=%.4f distance=%.2f fps=%.0f landed=%.4f",
        run.why, run.mode or -1, run.peak, run.peakTime, run.distance, run.frames / run.t, run.landed or 0)
end

function CHARGETAP.trace(file)
    local f = assert(io.open(file, "w"))
    f:write("t,dt,x,y,z,speed,vz,mode,sent,pressed\n", table.concat(run.rows, "\n"), "\n")
    f:close()
    return "written"
end

return "loaded"
