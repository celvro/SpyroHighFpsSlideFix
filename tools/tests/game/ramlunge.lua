-- Gives a charging Stone Hill ram its Attack state's walk speed (300) while Spyro is still far off, and records it
-- every frame: the lunge's acceleration with nothing in its way. Loaded by ramlunge.ps1.
local UEHelpers = require("UEHelpers")
local controller = require("lib.controller")
local gameplay = UEHelpers.GetGameplayStatics()
local NAME, CHARGE, LUNGE_SPEED = "BP_CES1015_Ram_681", 1, 300
local WALKING, BOOST_AT, BOOST_GAP, SECONDS, TIMEOUT = 165, 0.3, 250, 0.8, 15

RAMLUNGE = nil   -- a failed load must not leave the last run to be reported again
local ram
for _, a in pairs(FindAllOf("BP_CES1015_Ram_C") or {}) do
    if a:IsValid() and a:GetFName():ToString() == NAME then ram = a end
end
if not ram then return "no ram " .. NAME end

local run = { rows = {}, t = 0, walking = 0, done = false }
RAMLUNGE = run

local function stop(why) run.done, run.why = true, why end

local function tick()
    if not ram:IsValid() then return stop("ram gone") end
    local pawn = controller.get().Pawn
    local dt = gameplay:GetWorldDeltaSeconds(ram)
    run.t = run.t + dt
    local cmc = ram.CharacterMovement
    local loc, at, v = ram:K2_GetActorLocation(), pawn:K2_GetActorLocation(), cmc.Velocity
    local speed, gap = math.sqrt(v.X * v.X + v.Y * v.Y), math.sqrt((at.X - loc.X) ^ 2 + (at.Y - loc.Y) ^ 2)
    if not run.boost then
        run.walking = (ram.StateEnum == CHARGE and speed >= WALKING) and run.walking + dt or 0
        run.best = math.max(run.best or 0, speed)
        if run.walking >= BOOST_AT then
            if gap < BOOST_GAP then return stop("too close to boost: " .. math.floor(gap)) end
            run.boost, run.from = run.t, { x = loc.X, y = loc.Y, speed = speed, gap = gap }
            cmc.MaxWalkSpeed = LUNGE_SPEED
        elseif run.t > TIMEOUT then
            return stop(string.format("never walked: state %d speed %.0f best %.0f gap %.0f", ram.StateEnum, speed, run.best, gap))
        end
        return
    end
    local since = run.t - run.boost
    run.state, run.max = ram.StateEnum, cmc.MaxWalkSpeed
    run.rows[#run.rows + 1] = { t = since, speed = speed, dt = dt,
        d = math.sqrt((loc.X - run.from.x) ^ 2 + (loc.Y - run.from.y) ^ 2) }
    if since >= SECONDS then stop("ok") end
end

LoopInGameThreadAfterFrames(1, function()
    if not run.done then
        local ok, err = pcall(tick)
        if not ok then stop("error: " .. tostring(err)) end
    end
    return run.done
end)

function run.report()
    local function at(time, field)
        for _, row in ipairs(run.rows) do
            if row.t >= time then return row[field] end
        end
        return -1
    end
    local t90, top, frames, sum = -1, 0, #run.rows, 0
    for _, row in ipairs(run.rows) do
        if t90 < 0 and row.speed >= 0.9 * LUNGE_SPEED then t90 = row.t end
        top, sum = math.max(top, row.speed), sum + row.dt
    end
    return string.format("%s boost gap=%.0f from=%.0f t90=%.3f v0.2=%.0f v0.4=%.0f top=%.0f d0.5=%.1f d0.8=%.1f fps=%.0f state=%d max=%.0f",
        run.why, run.from and run.from.gap or -1, run.from and run.from.speed or -1, t90, at(0.2, "speed"),
        at(0.4, "speed"), top, at(0.5, "d"), at(SECONDS, "d"), frames > 0 and frames / sum or 0,
        run.state or -1, run.max or -1)
end

return "watching " .. NAME
