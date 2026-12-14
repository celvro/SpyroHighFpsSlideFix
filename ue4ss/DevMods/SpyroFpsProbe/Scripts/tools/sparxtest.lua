-- Sparx's top-down shooter levels (Spyro 3: LS309 Crawdad Farm, LS318 Spider Town, LS327 Starfish Reef,
-- LS336 Bugbot Factory) at 30 FPS against a high cap: a fixed input script played on game time, with the
-- same moves at every cap, measured per frame. docs/findings/char-sparx.md.
--
-- Not loaded by main.lua (kept apart so the per-character test sessions don't collide in shared files):
-- `eval require("tools.sparxtest")` registers the `sparx` command, after which
--   sparx info              pawn class, input component, and a dump of SP3_SparxComponent (sparxdump_*.txt)
--   sparx home              remember where Sparx is now as the start of every run
--   sparx run [label=x]     teleport to the start, play the script, answer with the summary
-- tools/tests/game/char_sparx.ps1 drives it through tools/Invoke-Probe.ps1.
--
-- Movement and the shot are native (SP3_SparxComponent: m_moveSpeed 285, m_dashSpeed 428, default shot
-- m_cycleDelay 0.12 s, automatic; the projectile is an SP3_Projectile with m_lifetime 1.8), so nothing
-- here hooks Blueprint code: input goes in as real keys (below) and everything is measured from positions.
--
--   "sparx" log lines   the summary of each run, one line per measurement; per-frame rows go to
--                       sparx_<label>_<cap>_<stamp>.csv in the probe folder.
local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local cmd = require("lib.cmd")
local input = require("lib.input")
local paths = require("lib.paths")
local dump = require("lib.dump")

local sparx = {}

-- The script: { seconds, label, keys = {...} }, phases one after the other on game time. Sparx reads his
-- controls natively as input axes (DefaultInput.ini: SP3_Char_JoyL_X/Y = WASD, SP3_Char_FaceR = left mouse,
-- SP3_Char_FaceL = Left Shift, SP3_Char_FaceD = Space), not through lib/input.lua's component events, which
-- moved nothing (2026-12-13). So keys go out as real posted keys through tools/tests/game/sparx_keys.ps1, with
-- the window focused. Keyboard only: the stick is digital here, no half-stick moves.
local VK = { W = 0x57, A = 0x41, S = 0x53, D = 0x44, SHIFT = 0xA0, SPACE = 0x20, F = 0x46, E = 0x45, Q = 0x51, X = 0x58 }
local HOLD, COAST = 0.8, 0.6
local SCRIPT = {
    { 1.0, "idle" },
    { HOLD, "move_up", keys = { "W" } },        { COAST, "stop_up" },
    { HOLD, "move_down", keys = { "S" } },      { COAST, "stop_down" },
    { HOLD, "move_right", keys = { "D" } },     { COAST, "stop_right" },
    { HOLD, "move_left", keys = { "A" } },      { COAST, "stop_left" },
    { HOLD, "move_diag", keys = { "W", "D" } }, { COAST, "stop_diag" },
    { HOLD, "move_undiag", keys = { "S", "A" } }, { COAST, "stop_undiag" },
    { 0.6, "rev_right", keys = { "D" } },       { 0.6, "rev_left", keys = { "A" } }, { COAST, "stop_rev" },
    { 2.0, "fire_hold", keys = { "MOUSE" } },   { 1.0, "fire_off" },
}
-- Taps: press 0.05 s, release 0.45 s (slower than the 0.12 s cycle), then fast taps every 0.1 s.
for i = 1, 6 do
    SCRIPT[#SCRIPT + 1] = { 0.05, "tap_" .. i, keys = { "MOUSE" } }
    SCRIPT[#SCRIPT + 1] = { 0.45, "tapgap_" .. i }
end
for i = 1, 10 do
    SCRIPT[#SCRIPT + 1] = { 0.04, "fast_" .. i, keys = { "MOUSE" } }
    SCRIPT[#SCRIPT + 1] = { 0.06, "fastgap_" .. i }
end
SCRIPT[#SCRIPT + 1] = { 1.0, "fire_rest" }
-- Dash (Left Shift, SP3_Char_FaceL) while moving, then Space (FaceD) while moving.
SCRIPT[#SCRIPT + 1] = { 0.3, "dash_run", keys = { "D" } }
SCRIPT[#SCRIPT + 1] = { 0.1, "dash_shift", keys = { "D", "SHIFT" } }
SCRIPT[#SCRIPT + 1] = { 0.9, "dash_after", keys = { "D" } }
SCRIPT[#SCRIPT + 1] = { 1.0, "dash_stop" }
SCRIPT[#SCRIPT + 1] = { 0.3, "dash2_run", keys = { "A" } }
SCRIPT[#SCRIPT + 1] = { 0.1, "dash2_space", keys = { "A", "SPACE" } }
SCRIPT[#SCRIPT + 1] = { 0.9, "dash2_after", keys = { "A" } }
SCRIPT[#SCRIPT + 1] = { 1.5, "end" }

-- Only the shot, held (for a power-up's weapon: `sparx powerup <Name>` first). Long enough to empty a 9-shot weapon.
local FIRE_SCRIPT = {
    { 0.7, "pickup", keys = { "A" } }, -- walk into the power-up, spawned 120 to the left of the start (-Y, A): open ground
    { 0.8, "idle" },
    { 5.0, "fire_hold", keys = { "MOUSE" } }, { 1.0, "fire_off" },
    { 2.0, "fire2_hold", keys = { "MOUSE" } }, { 1.5, "end" },
}
-- Which button fires a power-up weapon: after the pickup, each Sparx button the main shot is not bound to
-- (DefaultInput.ini: Space FaceD, F FaceU, E Trig1R, Q Trig1L, X Trig2R), held 1.5 s in turn. The projectile
-- classes in the summary show which one launched it.
local SPECIAL_SCRIPT = {
    { 0.7, "pickup", keys = { "A" } }, { 0.8, "idle" },
    { 1.5, "try_space", keys = { "SPACE" } }, { 0.7, "gap1" },
    { 1.5, "try_f", keys = { "F" } }, { 0.7, "gap2" },
    { 1.5, "try_e", keys = { "E" } }, { 0.7, "gap3" },
    { 1.5, "try_q", keys = { "Q" } }, { 0.7, "gap4" },
    { 1.5, "try_x", keys = { "X" } }, { 1.5, "end" },
}
local SCRIPTS = { full = SCRIPT, fire = FIRE_SCRIPT, special = SPECIAL_SCRIPT }

-- The key helper (tools/tests/game/sparx_keys.ps1), started once per probe session.
local keyPipe, keyReady = nil, nil
local down = {} -- key name -> true while the game was told it is down

local function startKeys(helper)
    if keyPipe then return true end
    keyReady = paths.modDir .. "\\sparxkeys.ready"
    os.remove(keyReady)
    local command = string.format('powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%s" "%s" "%s"',
        helper, paths.modDir, keyReady)
    local ok, handle = pcall(io.popen, command, "w")
    if not ok or not handle then return false end
    keyPipe = handle
    return true
end

local function keyLine(text)
    if not keyPipe then return end
    keyPipe:write(text, "\n")
    keyPipe:flush()
end

-- "<pid> <window> <focused>" once the helper has found the window, else nil.
local function keyState()
    local file = keyReady and io.open(keyReady, "r")
    if not file then return nil end
    local text = file:read("a") or ""
    file:close()
    local focused = text:match("%S+%s+%S+%s+(%d)")
    if not focused then return nil end
    return focused == "1"
end

local function sendKey(name, isDown)
    if name == "MOUSE" then keyLine(isDown and "md" or "mu")
    else keyLine(string.format("%s %d", isDown and "d" or "u", VK[name])) end
end

local function setKeys(wanted)
    local want = {}
    for _, k in ipairs(wanted or {}) do want[k] = true end
    for k in pairs(down) do
        if not want[k] then sendKey(k, false); down[k] = nil end
    end
    for k in pairs(want) do
        if not down[k] then sendKey(k, true); down[k] = true end
    end
end

local home = nil      -- { loc, rot }
local run = nil       -- the run in progress
local projectiles = {} -- tracked Sparx projectiles (new objects), { obj, seen, ... }
local spawnedThisFrame = 0
local notifyRegistered = false
local loopStarted = false

local function name(obj)
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

local function registerNotify()
    if notifyRegistered then return end
    notifyRegistered = true
    NotifyOnNewObject("/Script/Falcon.SP3_Projectile", function(obj)
        if not run then return end
        local n = name(obj)
        if n:find("Sparx") and not n:find("Enemy") then
            spawnedThisFrame = spawnedThisFrame + 1
            projectiles[#projectiles + 1] = { obj = obj, class = n, step = run.stepLabel, bornT = run.t }
        end
    end)
end

local function pcPawn()
    local pc = UEHelpers.GetPlayerController()
    if not (pc and pc:IsValid()) then return nil end
    local pawn = pc.Pawn
    if not (pawn and pawn:IsValid()) then return nil end
    return pc, pawn
end

local function vec(v) return { X = v.X, Y = v.Y, Z = v.Z } end

local function speed2(v) return math.sqrt(v.X * v.X + v.Y * v.Y) end

local function setStep(r, index)
    r.step = index
    local s = r.script[index]
    if not s then return end
    r.stepLabel, r.stepEnd = s[2], r.stepEnd + s[1]
    setKeys(s.keys)
end

-- Projectiles: a position per frame until the object goes invalid or hidden.
local function trackProjectiles(r, sparxLoc)
    local alive = 0
    for _, p in ipairs(projectiles) do
        if not p.dead then
            local ok, valid = pcall(function() return p.obj:IsValid() end)
            if not (ok and valid) then
                p.dead, p.deadT, p.why = true, r.t, "invalid"
            else
                local okLoc, loc = pcall(function() return p.obj:K2_GetActorLocation() end)
                local okHidden, hidden = pcall(function() return p.obj.bHidden end)
                if not okLoc then
                    p.dead, p.deadT, p.why = true, r.t, "noloc"
                elseif okHidden and hidden and p.first then
                    p.dead, p.deadT, p.why = true, r.t, "hidden"
                else
                    loc = vec(loc)
                    -- A spent projectile is pooled: parked far away (the world origin) rather than destroyed.
                    if p.last and math.abs(loc.X - p.last.X) + math.abs(loc.Y - p.last.Y) > 2000 then
                        p.dead, p.deadT, p.why = true, p.lastT, "parked"
                        goto continue
                    end
                    if not p.first then
                        p.first, p.firstT = loc, r.t
                        p.offset = { X = loc.X - sparxLoc.X, Y = loc.Y - sparxLoc.Y }
                    end
                    if p.last then
                        local d = math.sqrt((loc.X - p.last.X) ^ 2 + (loc.Y - p.last.Y) ^ 2)
                        p.path = (p.path or 0) + d
                    end
                    p.last, p.lastT = loc, r.t
                    local reach = math.sqrt((loc.X - p.first.X) ^ 2 + (loc.Y - p.first.Y) ^ 2)
                    p.reach = math.max(p.reach or 0, reach)
                    if not p.at02 and r.t - p.firstT >= 0.2 then p.at02, p.at02T = loc, r.t end
                    alive = alive + 1
                end
            end
        end
        ::continue::
    end
    return alive
end

local function median(list)
    if #list == 0 then return nil end
    table.sort(list)
    local m = (#list + 1) // 2
    if #list % 2 == 1 then return list[m] end
    return (list[m] + list[m + 1]) / 2
end

local function f(v, fmt) return v and string.format(fmt or "%.1f", v) or "n/a" end

local function summarize(r)
    local lines = {}
    local function add(...) lines[#lines + 1] = string.format(...) end
    local rows = r.rows
    add("sparx run %s: window focused %s", r.label, tostring(r.focused))
    add("sparx run %s: cap %s, %d frames in %.2f s game time, avg %.0f FPS, dt min %.4f max %.4f",
        r.label, tostring(r.cap), #rows, r.t, #rows / math.max(r.realT, 1e-6), r.dtMin, r.dtMax)
    -- Moves: per move_* step and the stop_* step after it.
    local byStep = {}
    for _, row in ipairs(rows) do
        local list = byStep[row.step]
        if not list then list = {}; byStep[row.step] = list end
        list[#list + 1] = row
    end
    for _, s in ipairs(r.script) do
        local label = s[2]
        if label:match("^move_") or label:match("^rev_") or label:match("^dash") then
            local list = byStep[label] or {}
            if #list > 0 then
                local top = 0
                for _, row in ipairs(list) do top = math.max(top, row.speed) end
                local t0, t50, t90 = list[1].t - list[1].dt, nil, nil
                for _, row in ipairs(list) do
                    if not t50 and row.speed >= 0.5 * top then t50 = row.t - t0 end
                    if not t90 and row.speed >= 0.9 * top then t90 = row.t - t0 end
                end
                local a, b = list[1].prevLoc, list[#list].loc
                local d = math.sqrt((b.X - a.X) ^ 2 + (b.Y - a.Y) ^ 2)
                -- Facing is the mesh's (the actor keeps its yaw): when it is last more than 1 / 10 deg off its end value.
                local final, turn1, turn10 = list[#list].meshYaw, 0, 0
                for _, row in ipairs(list) do
                    local off = math.abs((row.meshYaw - final + 540) % 360 - 180)
                    if off > 1 then turn1 = row.t - t0 end
                    if off > 10 then turn10 = row.t - t0 end
                end
                local fast, fastT = 0, 0
                for _, row in ipairs(list) do
                    if row.speed > 300 then fast = fast + row.speed * row.dt; fastT = fastT + row.dt end
                end
                add("sparx %s: top %.1f u/s, t50 %s t90 %s s, moved %.1f (dx %.1f dy %.1f), facing %.1f (from %.1f), settled within 10 deg at %.3f s, 1 deg at %.3f s%s",
                    label, top, f(t50, "%.3f"), f(t90, "%.3f"), d, b.X - a.X, b.Y - a.Y, final, list[1].meshYaw, turn10, turn1,
                    fastT > 0 and string.format(", above 300 u/s for %.3f s covering %.1f", fastT, fast) or "")
            end
        elseif label:match("^stop_") then
            local list = byStep[label] or {}
            if #list > 0 then
                local t0, tStop = list[1].t - list[1].dt, nil
                for _, row in ipairs(list) do
                    if not tStop and row.speed < 5 then tStop = row.t - t0 end
                end
                local a, b = list[1].prevLoc, list[#list].loc
                local d = math.sqrt((b.X - a.X) ^ 2 + (b.Y - a.Y) ^ 2)
                add("sparx %s: speed at release %.1f, stopped (<5) after %s s, slid %.1f, yaw at end %.1f",
                    label, list[1].prevSpeed or 0, f(tStop, "%.3f"), d, list[#list].yaw)
            end
        end
    end
    -- Shots per step group.
    local groups = { fire_hold = 0, fire_off = 0, tap = 0, tapgap = 0, fast = 0, fastgap = 0, other = 0 }
    local perTap, perFast = {}, {}
    local holdTimes = {}
    for _, p in ipairs(projectiles) do
        local g = p.step:match("^(%a+)_%d+$") or p.step
        if groups[g] then groups[g] = groups[g] + 1 else groups.other = groups.other + 1 end
        local tapN = p.step:match("^tap_(%d+)$") or p.step:match("^tapgap_(%d+)$")
        if tapN then perTap[tonumber(tapN)] = (perTap[tonumber(tapN)] or 0) + 1 end
        local fastN = p.step:match("^fast_(%d+)$") or p.step:match("^fastgap_(%d+)$")
        if fastN then perFast[tonumber(fastN)] = (perFast[tonumber(fastN)] or 0) + 1 end
        if p.step == "fire_hold" or p.step == "fire_off" then holdTimes[#holdTimes + 1] = p.bornT end
    end
    table.sort(holdTimes)
    local gaps = {}
    for i = 2, #holdTimes do gaps[#gaps + 1] = holdTimes[i] - holdTimes[i - 1] end
    local mean = #holdTimes > 1 and (holdTimes[#holdTimes] - holdTimes[1]) / (#holdTimes - 1) or nil
    local gapsCopy = {}
    for i, g in ipairs(gaps) do gapsCopy[i] = g end
    add("sparx shots: held 2 s %d (+%d after release), mean interval %s s, median %s s; taps %d+%d over 6; fast taps %d+%d over 10; elsewhere %d",
        groups.fire_hold, groups.fire_off, f(mean, "%.4f"), f(median(gapsCopy), "%.4f"),
        groups.tap, groups.tapgap, groups.fast, groups.fastgap, groups.other)
    -- Per projectile class, the spacing of shots while the button is held (fire_hold and fire2_hold).
    local byClass = {}
    for _, p in ipairs(projectiles) do
        if p.step:match("hold$") or p.step:match("^fire_off") then
            local c = byClass[p.class]
            if not c then c = {}; byClass[p.class] = c end
            c[#c + 1] = p.bornT
        end
    end
    for class, times in pairs(byClass) do
        table.sort(times)
        local spacing, launches = {}, 1
        for i = 2, #times do
            local g = times[i] - times[i - 1]
            if g > 1e-4 then spacing[#spacing + 1] = g; launches = launches + 1 end
        end
        add("sparx held fire %s: %d projectiles in %d launches from %.3f to %.3f s, launch spacing median %s s",
            class, #times, launches, times[1], times[#times], f(median(spacing), "%.4f"))
    end
    -- The special script: what each tried button (try_<key>) launched, by class, with the launch spacing.
    local tries, tryOrder = {}, {}
    for _, p in ipairs(projectiles) do
        local key = p.step:match("^try_(%a+)$")
        if key then
            if not tries[key] then tries[key] = {}; tryOrder[#tryOrder + 1] = key end
            local c = tries[key][p.class]
            if not c then c = {}; tries[key][p.class] = c end
            c[#c + 1] = p.bornT
        end
    end
    for _, key in ipairs(tryOrder) do
        for class, times in pairs(tries[key]) do
            table.sort(times)
            local spacing = {}
            for i = 2, #times do
                if times[i] - times[i - 1] > 1e-4 then spacing[#spacing + 1] = times[i] - times[i - 1] end
            end
            add("sparx try %s: %s %d projectiles, %d launches, spacing median %s s", key, class, #times, #spacing + 1,
                f(median(spacing), "%.4f"))
        end
    end
    local tapText, fastText = {}, {}
    for i = 1, 6 do tapText[i] = tostring(perTap[i] or 0) end
    for i = 1, 10 do fastText[i] = tostring(perFast[i] or 0) end
    add("sparx shots per tap: slow [%s], fast [%s]", table.concat(tapText, " "), table.concat(fastText, " "))
    -- Projectile flight.
    local speeds, lives, reaches, paths, classes, whys = {}, {}, {}, {}, {}, {}
    for _, p in ipairs(projectiles) do
        classes[p.class] = (classes[p.class] or 0) + 1
        whys[p.why or "alive"] = (whys[p.why or "alive"] or 0) + 1
        if p.first and p.at02 then
            local d = math.sqrt((p.at02.X - p.first.X) ^ 2 + (p.at02.Y - p.first.Y) ^ 2)
            speeds[#speeds + 1] = d / (p.at02T - p.firstT)
        end
        if p.first and p.deadT then
            lives[#lives + 1] = p.deadT - p.firstT
            reaches[#reaches + 1] = p.reach or 0
            paths[#paths + 1] = p.path or 0
        end
    end
    local classText, whyText = {}, {}
    for k, v in pairs(classes) do classText[#classText + 1] = k .. "=" .. v end
    for k, v in pairs(whys) do whyText[#whyText + 1] = k .. "=" .. v end
    local minR, maxR = math.huge, 0
    for _, v in ipairs(reaches) do minR = math.min(minR, v); maxR = math.max(maxR, v) end
    add("sparx projectiles: %d (%s); speed median %s u/s; seen alive median %s s; reach median %s (min %s max %s); ended: %s",
        #projectiles, table.concat(classText, " "), f(median(speeds)), f(median(lives), "%.3f"),
        f(median(reaches)), f(#reaches > 0 and minR or nil), f(#reaches > 0 and maxR or nil), table.concat(whyText, " "))
    return lines
end

local function writeCsv(r)
    local path = string.format("%s\\sparx_%s_%s_%s.csv", paths.modDir, r.label, tostring(r.cap), os.date("%Y%m%d_%H%M%S"))
    local file = io.open(path, "w")
    if not file then return nil end
    file:write("t,dt,step,x,y,z,vx,vy,speed,yaw,meshyaw,alive,spawned\n")
    for _, row in ipairs(r.rows) do
        file:write(string.format("%.5f,%.5f,%s,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.2f,%.2f,%d,%d\n", row.t, row.dt, row.step,
            row.loc.X, row.loc.Y, row.loc.Z, row.vel.X, row.vel.Y, row.speed, row.yaw, row.meshYaw, row.alive, row.spawned))
    end
    file:write("# projectiles\n")
    for i, p in ipairs(projectiles) do
        file:write(string.format("# %d %s step=%s born=%.4f first=%s life=%s reach=%s path=%s why=%s offset=%s\n", i, p.class,
            p.step, p.bornT, f(p.firstT, "%.4f"), p.deadT and p.firstT and f(p.deadT - p.firstT, "%.4f") or "n/a",
            f(p.reach), f(p.path), p.why or "alive",
            p.offset and string.format("%.1f/%.1f", p.offset.X, p.offset.Y) or "n/a"))
    end
    file:close()
    return path
end

local function tick()
    local r = run
    if not r or r.done then return end
    local pc, pawn = pcPawn()
    if not pawn then
        r.done, r.error = true, "no pawn"
        return
    end
    local statics = UEHelpers.GetGameplayStatics()
    local dt = statics:GetWorldDeltaSeconds(pawn)
    if r.phase == "place" then
        -- Teleported last frame; wait for the frames to settle before the clock starts.
        -- Focus the window (posted keys need it), wait until the helper says so or 3 s have gone, then 3 frames.
        setKeys({})
        r.placeClock = r.placeClock or os.clock()
        local focused = keyState()
        if focused == nil or (not focused and os.clock() - r.placeClock < 3) then
            if not r.askedFocus or os.clock() - r.askedFocus > 0.5 then
                r.askedFocus = os.clock()
                keyLine("f")
            end
            return
        end
        r.focused = focused
        r.placeFrames = r.placeFrames + 1
        if r.placeFrames >= 3 then
            r.phase, r.t, r.stepEnd = "play", 0, 0
            r.realStart = os.clock()
            setStep(r, 1)
            local loc = pawn:K2_GetActorLocation()
            r.prevLoc, r.prevSpeed = vec(loc), 0
        end
        return
    end
    -- Inputs for this frame were set at the step change; send them every frame (axes are re-sent).
    r.t = r.t + dt
    local loc = vec(pawn:K2_GetActorLocation())
    local vel = { X = 0, Y = 0, Z = 0 }
    local okVel, v = pcall(function() return pawn.CharacterMovement.Velocity end)
    if okVel and v then vel = vec(v) end
    local yaw = pawn:K2_GetActorRotation().Yaw
    local okMesh, meshYaw = pcall(function() return pawn.Mesh:K2_GetComponentRotation().Yaw end)
    if not okMesh then meshYaw = 0 end
    local alive = trackProjectiles(r, loc)
    -- Speed from position (what the player sees), not the CMC's velocity.
    local sp = dt > 0 and math.sqrt((loc.X - r.prevLoc.X) ^ 2 + (loc.Y - r.prevLoc.Y) ^ 2) / dt or 0
    r.rows[#r.rows + 1] = { t = r.t, dt = dt, step = r.stepLabel, loc = loc, prevLoc = r.prevLoc, prevSpeed = r.prevSpeed,
        vel = vel, speed = sp, yaw = yaw, meshYaw = meshYaw, alive = alive, spawned = spawnedThisFrame }
    spawnedThisFrame = 0
    r.dtMin, r.dtMax = math.min(r.dtMin, dt), math.max(r.dtMax, dt)
    r.prevLoc, r.prevSpeed = loc, sp
    -- Next step once this one's time is up (half a frame early, so a step of n frames at 30 is n frames).
    while r.step <= #r.script and r.t >= r.stepEnd - dt / 2 do
        setStep(r, r.step + 1)
    end
    if r.step > #r.script then
        setKeys({})
        r.realT = os.clock() - r.realStart
        r.done = true
        return
    end
end

local function startLoop()
    if loopStarted then return end
    loopStarted = true
    LoopInGameThreadAfterFrames(1, function()
        if not run or run.done then return end
        local ok, err = pcall(tick)
        if not ok then
            run.done, run.error = true, tostring(err)
            pcall(function()
                setKeys({})
            end)
        end
    end)
end

local function info(ctx)
    local lines = {}
    local pawn, pc = ctx.pawn, ctx.pc
    lines[#lines + 1] = "pawn " .. (pawn and pawn:GetFullName() or "none")
    if pawn then
        local c = input.component(pawn, pc)
        lines[#lines + 1] = "input component " .. (c and c:GetFullName() or "none")
        if c then
            local fns = {}
            local class = c:GetClass()
            while class and class:IsValid() do
                local cname = class:GetFName():ToString()
                pcall(function()
                    class:ForEachFunction(function(fn)
                        local n = fn:GetFName():ToString()
                        if n:find("^Input") then fns[#fns + 1] = n .. "@" .. cname end
                    end)
                end)
                if cname == "FalconCharacterInputComponent" then break end
                class = class:GetSuperStruct()
            end
            lines[#lines + 1] = "input functions: " .. table.concat(fns, " ")
        end
        local okComp, comp = pcall(function() return pawn.SP3_Sparx end)
        if okComp and comp and comp:IsValid() then
            local file = dump.write("sparxcomp", dump.object(comp))
            lines[#lines + 1] = "SP3_Sparx dumped to " .. tostring(file)
        else
            lines[#lines + 1] = "no SP3_Sparx component on the pawn"
        end
        local cmc = pawn.CharacterMovement
        if cmc and cmc:IsValid() then
            local file = dump.write("sparxcmc", dump.object(cmc))
            lines[#lines + 1] = string.format("cmc mode %d, MaxFlySpeed %.1f MaxWalkSpeed %.1f MaxAcceleration %.1f; dumped to %s",
                cmc.MovementMode, cmc.MaxFlySpeed, cmc.MaxWalkSpeed, cmc.MaxAcceleration, tostring(file))
        end
    end
    for _, l in ipairs(lines) do log("sparx info: %s", l) end
    return "ok", table.concat(lines, "\n")
end

cmd.register("sparx", function(ctx, args)
    local verb = args[1] or "info"
    if verb == "info" then return info(ctx) end
    local pawn = ctx.pawn
    if not pawn then return "error", "no pawn" end
    if verb == "home" then
        home = { loc = vec(pawn:K2_GetActorLocation()), rot = pawn:K2_GetActorRotation() }
        return "ok", string.format("home %.1f %.1f %.1f yaw %.1f", home.loc.X, home.loc.Y, home.loc.Z, home.rot.Yaw)
    end
    if verb == "powerup" then
        -- Spawned 120 units left of the run start (-Y, the A key; the arena edge is to the right): he walks into it,
        -- as into one dropped by a crate.
        -- (Spawned on top of him it is never picked up: no overlap begins.)
        local name = args[2] or "Sweeper"
        local path = string.format("/CPS3344_Sparx/Blueprints/Powerups/BP_CPS3344_SparxPowerup%s.BP_CPS3344_SparxPowerup%s_C", name, name)
        local cls = StaticFindObject(path)
        if not (cls and cls:IsValid()) then
            pcall(LoadAsset, (path:gsub("%.[^.]*$", "")))
            cls = StaticFindObject(path)
        end
        if not (cls and cls:IsValid()) then return "error", "no class " .. path end
        local loc = home and home.loc or pawn:K2_GetActorLocation() -- runs start at home
        local transform = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = loc.X, Y = loc.Y - 120, Z = loc.Z },
            Scale3D = { X = 1, Y = 1, Z = 1 } }
        local statics = UEHelpers.GetGameplayStatics()
        local actor = statics:BeginDeferredActorSpawnFromClass(pawn, cls, transform, 2, nil)
        if not (actor and actor:IsValid()) then return "error", "spawn failed" end
        statics:FinishSpawningActor(actor, transform)
        return "ok", "spawned " .. name .. " 120 left of the run start"
    end
    if verb ~= "run" then return "error", "sparx info|home|powerup <Name>|run helper=<ps1> [script=full|fire] [label=x]" end
    if run and not run.done then return "error", "a run is going" end
    if not home then
        home = { loc = vec(pawn:K2_GetActorLocation()), rot = pawn:K2_GetActorRotation() }
    end
    if not args.helper then return "error", "helper=<path of tools/tests/game/sparx_keys.ps1>" end
    if not startKeys(args.helper) then return "error", "could not start the key helper" end
    registerNotify()
    startLoop()
    projectiles, spawnedThisFrame = {}, 0
    local hit = {}
    pawn:K2_SetActorLocation(home.loc, false, hit, true)
    pawn:K2_SetActorRotation({ Pitch = home.rot.Pitch, Yaw = home.rot.Yaw, Roll = home.rot.Roll }, false)
    pcall(function() pawn.CharacterMovement.Velocity = { X = 0, Y = 0, Z = 0 } end)
    local cap = require("lib.state").fpsCap
    local script = SCRIPTS[args.script or "full"]
    if not script then return "error", "script=full|fire" end
    run = { script = script, label = args.label or "run", cap = cap, phase = "place", placeFrames = 0, rows = {}, t = 0, stepEnd = 0,
        step = 0, dtMin = math.huge, dtMax = 0, realT = 0 }
    local started = run
    return "started", "sparx run " .. started.label, function()
        if not started.done then return nil end
        if started.error then return "error", started.error end
        local lines = summarize(started)
        local csv = writeCsv(started)
        for _, l in ipairs(lines) do log("%s", l) end
        lines[#lines + 1] = "csv " .. tostring(csv)
        return "done", table.concat(lines, "\n")
    end, 120
end, { pawn = true, help = "sparx info|home|run helper=<sparx_keys.ps1> [label=x] - Sparx shooter test (tools/sparxtest.lua)" })

log("sparxtest: loaded; `sparx info|home|run`")

return sparx
