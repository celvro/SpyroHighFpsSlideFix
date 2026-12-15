-- Sheila's basic moves at the current FPS cap, with real keys (docs/findings/char-sheila.md).
--
-- Started from tools/tests/game/char_sheila.ps1 through `eval require("tools.chartest_sheila").start(...)`.
-- Each move starts from the same spot: Sheila is put back where she stood when the run started, with the
-- same yaw and control rotation and no velocity, left standing SETTLE seconds, and then the move's keys go
-- out as posted key events (lib/realkeys.lua: W/A/S/D are her stick, Space jump, F stomp, Left Shift kick;
-- DefaultInput.ini's SP3_Char_* axes). Every frame of a move is one CSV row: time since the move started,
-- frame dt, position relative to the start, velocity, movement mode, yaw and which keys are down.
-- tools/tests/game/char_sheila_measure.ps1 turns the CSV into heights, distances, speeds and times.
--
-- Its own LoopInGameThreadAfterFrames (registered once): that loop never stops in this UE4SS build
-- (docs/probe.md), so it returns at once when no run is going.
--
--   "chartest" lines  the run starting, each move, the end and the CSV path
local controller = require("lib.controller")
local log = require("lib.log")
local paths = require("lib.paths")
local realkeys = require("lib.realkeys")
local dump = require("lib.dump")
local UEHelpers = require("UEHelpers")

local M = {}

local VK = { W = 0x57, A = 0x41, S = 0x53, D = 0x44, SPACE = 0x20, F = 0x46, SHIFT = 0xA0 } -- 0xA0 Left Shift: the generic 0x10 did nothing (Sparx's dash takes 0xA0)
local SETTLE = 1.2 -- seconds standing still before each move
local SETTLE_AFTER_DEATH = 7 -- a respawn takes her input away for a few seconds

-- { name, length, { time, "d"|"u", key }... [, { dx, dy } start offset from home] }.
local MOVES = {
    -- Sheila's Alp's start: flat ground about X -300..+500, Y -200..+400 around the spawn (M.map), and a
    -- trigger at about X -340..-150, Y +40..+110 that hands the player back to Spyro. Home is the spawn
    -- + (0, -150) (char_sheila.ps1's -Dx/-Dy); the 4th field moves a move's start from there so its path
    -- stays clear of both. A fall costs a respawn that blocks her input for 20 s or more.
    { "walk",      3.0, { { 0, "d", "W" }, { 1.4, "u", "W" } }, { -250, 0 } },
    { "turn",      3.0, { { 0, "d", "W" }, { 0.6, "u", "W" }, { 0.6, "d", "D" }, { 1.4, "u", "D" } }, { 100, 0 } },
    { "sidestart", 2.5, { { 0, "d", "D" }, { 1.0, "u", "D" } }, { 100, 0 } },
    { "jumptap",   2.0, { { 0, "d", "SPACE" }, { 0.05, "u", "SPACE" } } },
    { "jumphold",  2.5, { { 0, "d", "SPACE" }, { 1.0, "u", "SPACE" } } },
    { "double",    3.0, { { 0, "d", "SPACE" }, { 0.15, "u", "SPACE" }, { 0.45, "d", "SPACE" }, { 1.2, "u", "SPACE" } } },
    -- The bounce jump (SP3CharAbilParamsBounceJump: jump again right after landing, much higher than a double jump):
    -- a tap jump lands at ~0.87 s at 30 FPS and ~0.78 at 320 (from the key, input latency included), so a press at
    -- 0.78-0.88 s reaches the game just after landing at both. Held 1 s, and tapped.
    { "bounce78",  3.5, { { 0, "d", "SPACE" }, { 0.05, "u", "SPACE" }, { 0.78, "d", "SPACE" }, { 1.8, "u", "SPACE" } } },
    { "bounce82",  3.5, { { 0, "d", "SPACE" }, { 0.05, "u", "SPACE" }, { 0.82, "d", "SPACE" }, { 1.8, "u", "SPACE" } } },
    { "bounce88",  3.5, { { 0, "d", "SPACE" }, { 0.05, "u", "SPACE" }, { 0.88, "d", "SPACE" }, { 1.8, "u", "SPACE" } } },
    { "bouncetap", 3.5, { { 0, "d", "SPACE" }, { 0.05, "u", "SPACE" }, { 0.82, "d", "SPACE" }, { 0.87, "u", "SPACE" } } },
    { "stomp",     2.5, { { 0, "d", "SPACE" }, { 0.6, "u", "SPACE" }, { 0.8, "d", "F" }, { 0.9, "u", "F" } } },
    { "kick",      1.5, { { 0, "d", "SHIFT" }, { 0.1, "u", "SHIFT" } } },
    -- Melee is FaceR, the left mouse button (DefaultInput.ini FireAttack; Shift is FaceL, ChargeAttack), sent
    -- through Sparx's helper (tools/tests/game/sparx_keys.ps1), since lib/realkeys.lua has no mouse.
    { "kicklmb",   1.5, { { 0, "d", "LMB" }, { 0.1, "u", "LMB" } } },
    -- Standing, the kick shows in nothing this tool reads; walking, m_melee's m_moveScalar 0.65 slows her to ~205 while it lasts.
    { "walkkick",  3.0, { { 0, "d", "W" }, { 0.8, "d", "SHIFT" }, { 0.9, "u", "SHIFT" }, { 2.0, "u", "W" } }, { -300, 0 } },
    { "walkkicklmb", 3.0, { { 0, "d", "W" }, { 0.8, "d", "LMB" }, { 0.9, "u", "LMB" }, { 2.0, "u", "W" } }, { -300, 0 } },
    -- Kicked at 0.5 s so the kick ends before whatever stops her near home x = 0 (about 1.35 s in).
    { "walkkick2", 3.0, { { 0, "d", "W" }, { 0.5, "d", "SHIFT" }, { 0.6, "u", "SHIFT" }, { 2.0, "u", "W" } }, { -300, 0 } },
    { "walkkicklmb2", 3.0, { { 0, "d", "W" }, { 0.5, "d", "LMB" }, { 0.6, "u", "LMB" }, { 2.0, "u", "W" } }, { -300, 0 } },
    -- Kicked at 0.4 s: even the 30 FPS kick (0.700 s) ends before the stop near x = 0 (FIX_SUBCHAR_MELEE checks).
    { "walkkick3", 3.0, { { 0, "d", "W" }, { 0.4, "d", "SHIFT" }, { 0.5, "u", "SHIFT" }, { 2.0, "u", "W" } }, { -300, 0 } },
    { "walkkicklmb3", 3.0, { { 0, "d", "W" }, { 0.4, "d", "LMB" }, { 0.5, "u", "LMB" }, { 2.0, "u", "W" } }, { -300, 0 } },
    { "kickdump", 3.0, { { 0, "d", "W" }, { 0.4, "d", "SHIFT" }, { 0.5, "u", "SHIFT" }, { 2.0, "u", "W" } }, { -300, 0 } },
    { "runjump",   3.5, { { 0, "d", "W" }, { 0.6, "d", "SPACE" }, { 1.1, "u", "SPACE" }, { 2.0, "u", "W" } }, { -300, 0 } },
}

-- The mouse helper (start{ mouse = <sparx_keys.ps1> }), started once per probe session.
local mousePipe, mouseReady = nil, nil

local function startMouse(helper)
    if mousePipe or not helper then return true end
    mouseReady = paths.modDir .. "\\sheilamouse.ready"
    os.remove(mouseReady)
    local command = string.format('powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%s" "%s" "%s"',
        helper, paths.modDir, mouseReady)
    local ok, handle = pcall(io.popen, command, "w")
    if not ok or not handle then return false end
    mousePipe = handle
    return true
end

local function mouseIsReady()
    if not mousePipe then return true end
    local f = io.open(mouseReady, "r")
    if not f then return false end
    f:close()
    return true
end

-- One key down or up: the mouse through the helper, the rest through lib/realkeys.lua.
local function press(key, isDown)
    if key == "LMB" then
        if mousePipe then mousePipe:write(isDown and "md\n" or "mu\n"); mousePipe:flush() end
    elseif isDown then realkeys.down(VK[key]) else realkeys.up(VK[key]) end
end

local run = nil -- the run in progress
local last = nil -- the last run's outcome text

local function now(pawn)
    return UEHelpers.GetGameplayStatics():GetTimeSeconds(pawn)
end

local function releaseAll()
    if not run then return end
    for key, down in pairs(run.down) do
        if down then press(key, false) end
        run.down[key] = false
    end
end

local function finish(text)
    releaseAll()
    if run and run.file then run.file:close() end
    last = text
    log("chartest: %s", text)
    run = nil
end

local function place(pawn, pc, cmc)
    local move = MOVES[run.order[run.index] ] or {}
    local yaw = run.yaw
    local off = move[4] or { 0, 0 }
    local at = { X = run.home.X + off[1], Y = run.home.Y + off[2], Z = run.home.Z }
    pawn:K2_TeleportTo(at, { Pitch = 0, Yaw = run.rot.Yaw + yaw, Roll = 0 })
    cmc.Velocity = { X = 0, Y = 0, Z = 0 }
    if run.control then
        pcall(function() pc:SetControlRotation({ Pitch = run.control.Pitch, Yaw = run.control.Yaw + yaw, Roll = 0 }) end)
    end
    pcall(function() pawn.FollowCamera:ResetBehind(true) end)
end

local function keymask()
    local s = {}
    for _, k in ipairs({ "W", "A", "S", "D", "SPACE", "F", "SHIFT", "LMB" }) do
        if run.down[k] then s[#s + 1] = k end
    end
    return table.concat(s, "+")
end

-- The names of her active abilities (SP3_CharacterComponent's m_abilSet), joined with '+'.
local function abilities(pawn)
    if not (run.sp3 and run.sp3:IsValid()) then
        run.sp3 = nil
        pcall(function() run.sp3 = pawn.SP3_Character end)
        if not (run.sp3 and run.sp3:IsValid()) then run.sp3 = nil return "?" end
    end
    local out = {}
    local ok = pcall(function()
        local list = run.sp3.m_abilSet.m_abils
        for i = 1, #list do
            local a = list[i]
            if a.Active then out[#out + 1] = a.Name:ToString() end
        end
    end)
    if not ok then return "?" end
    return table.concat(out, "+")
end

-- The anim montage playing on her mesh (the kick is a montage that does not move her), or "".
local function montage(pawn)
    if not (run.anim and run.anim:IsValid()) then
        run.anim = nil
        pcall(function() run.anim = pawn.Mesh:GetAnimInstance() end)
        if not (run.anim and run.anim:IsValid()) then run.anim = nil return "?" end
    end
    local name = ""
    pcall(function()
        local m = run.anim:GetCurrentActiveMontage()
        if m and m:IsValid() then name = m:GetFName():ToString() end
    end)
    return name
end

local function tick()
    if not run then return end
    local pc = controller.get()
    if not (pc and pc:IsValid()) then return end
    local pawn = pc.Pawn
    if not pawn:IsValid() then return end
    -- The trigger beside the start hands the player back to Spyro; nothing after that is hers.
    if run.pawnAddr ~= pawn:GetAddress() then
        run.pawnAddr = pawn:GetAddress()
        local cls = pawn:GetClass():GetFName():ToString()
        if not cls:find("Sheila", 1, true) then finish("error: the player is " .. cls .. ", not Sheila") return end
    end
    local cmc = pawn.CharacterMovement
    if not cmc:IsValid() then return end
    local t = now(pawn)
    if run.lastT == t then return end -- paused
    local dt = run.lastT and (t - run.lastT) or 0
    run.lastT = t

    if run.phase == "keys" then
        if not (realkeys.ready() and mouseIsReady()) then
            if t - run.t0 > 10 then finish("error: key helper not ready") end
            return
        end
        run.phase, run.index = "settle", 1
        place(pawn, pc, cmc)
        run.t0 = t
        return
    end

    local move = MOVES[run.order[run.index]]
    if run.phase == "settle" then
        if t - run.t0 < (run.died and SETTLE_AFTER_DEATH or SETTLE) then
            if t - run.t0 < 0.1 then place(pawn, pc, cmc) end
            return
        end
        run.phase, run.t0, run.next, run.died = "move", t, 1, false
        log("chartest: %s (pass %d, cap %s)", move[1], run.pass, tostring(run.cap))
    end

    local mt = t - run.t0
    local events = move[3]
    while run.next <= #events and mt >= events[run.next][1] do
        local e = events[run.next]
        press(e[3], e[2] == "d")
        run.down[e[3]] = e[2] == "d"
        run.next = run.next + 1
    end
    local l = pawn:K2_GetActorLocation()
    local v = cmc.Velocity
    local rot = pawn:K2_GetActorRotation()
    local a = cmc:GetCurrentAcceleration()
    -- kickdump: the SP3 component's reflected properties before the kick and in it, diffed into UE4SS.log
    if move[1] == "kickdump" and run.pass == 1 and run.sp3 and run.sp3:IsValid() then
        if mt >= 0.3 and not run.dumpBefore then run.dumpBefore = dump.object(run.sp3) end
        if mt >= 0.7 and run.dumpBefore and not run.dumpDone then
            run.dumpDone = true
            local during = dump.object(run.sp3)
            dump.write("sheila_sp3_before", run.dumpBefore)
            dump.write("sheila_sp3_kick", during)
            dump.logDiff(run.dumpBefore, during, "sheila kick")
        end
    end
    run.file:write(string.format("%s,%d,%.5f,%.5f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%.2f,%s,%s,%s,%.2f,%.2f\n",
        move[1], run.pass, mt, dt, l.X - run.home.X, l.Y - run.home.Y, l.Z - run.home.Z,
        v.X, v.Y, v.Z, cmc.MovementMode, rot.Yaw, keymask(), abilities(pawn), montage(pawn),
        math.sqrt(a.X * a.X + a.Y * a.Y), cmc.MaxWalkSpeed))
    if cmc.MovementMode == 0 or l.Z - run.home.Z < -500 then run.died = true end
    if mt >= move[2] then
        releaseAll()
        run.index = run.index + 1
        if run.index > #run.order then
            run.pass = run.pass + 1
            run.index = 1
            if run.pass > run.passes then
                finish("done: " .. run.path)
                return
            end
        end
        run.phase, run.t0 = "settle", t
        place(pawn, pc, cmc)
    end
end

-- start{ cap = n, passes = n, only = "walk,jumptap", yaw = degrees added to every move's facing,
--        dx/dy/dz = where to start, relative to where she stands } -> text
function M.start(opts)
    opts = opts or {}
    if run then return "error: a run is going" end
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    if not (pawn and pawn:IsValid()) then return "error: no pawn" end
    local order = {}
    for i, m in ipairs(MOVES) do
        local picked = opts.only and (("," .. opts.only .. ","):find("," .. m[1] .. ",", 1, true))
        if picked or (not opts.only and not m[1]:match("^ex")) then order[#order + 1] = i end
    end
    if #order == 0 then return "error: no moves picked" end
    -- Home is fixed on the first start of a game run: a later start (the next cap) would otherwise
    -- add the offset to wherever the last move left her, which put the cap-320 run over the void.
    local saved = rawget(_G, "CHARTEST_SHEILA_HOME")
    local l, r
    if saved and not opts.rehome then
        l, r = saved.l, saved.r
    else
        local p = pawn:K2_GetActorLocation()
        l = { X = p.X + (tonumber(opts.dx) or 0), Y = p.Y + (tonumber(opts.dy) or 0), Z = p.Z + (tonumber(opts.dz) or 0) }
        local pr = pawn:K2_GetActorRotation()
        r = { Yaw = pr.Yaw }
        rawset(_G, "CHARTEST_SHEILA_HOME", { l = l, r = r })
    end
    local c = nil
    pcall(function() local cr = pc:GetControlRotation(); c = { Pitch = cr.Pitch, Yaw = cr.Yaw, Roll = 0 } end)
    local path = string.format("%s\\chartest_sheila_%s_cap%s.csv", paths.modDir, os.date("%Y%m%d_%H%M%S"),
        tostring(opts.cap or "x"))
    local file = io.open(path, "w")
    if not file then return "error: cannot write " .. path end
    file:write("move,pass,t,dt,x,y,z,vx,vy,vz,mode,yaw,keys,abil,anim,acc,maxws\n")
    run = { home = { X = l.X, Y = l.Y, Z = l.Z }, rot = { Pitch = 0, Yaw = r.Yaw, Roll = 0 }, control = c,
            order = order, index = 1, yaw = tonumber(opts.yaw) or 0, pass = 1, passes = opts.passes or 1, cap = opts.cap, path = path,
            file = file, down = {}, phase = "keys", t0 = now(pawn) }
    realkeys.start()
    if not startMouse(opts.mouse) then return "error: could not start the mouse helper" end
    if not rawget(_G, "CHARTEST_SHEILA_LOOP") then
        rawset(_G, "CHARTEST_SHEILA_LOOP", true)
        LoopInGameThreadAfterFrames(1, function()
            local ok, err = pcall(tick)
            if not ok then finish("error: " .. tostring(err)) end
        end)
    end
    log("chartest: started at %.1f %.1f %.1f yaw %.1f, %d move(s) x %d", l.X, l.Y, l.Z, r.Yaw, #order, run.passes)
    return string.format("started %s", path)
end

-- A floor map around Sheila: downward traces on a grid (`step` apart, `radius` each way), one character a
-- point, rows from +Y down to -Y and columns from -X to +X (W walks her +X from the level start): '.' floor
-- within 20 units of hers, '+'/'-' higher/lower by up to 100, '^'/'v' more than that, ' ' nothing within
-- 1500 below, 'S' her spot.
function M.map(step, radius)
    step, radius = step or 100, radius or 1200
    local ground = require("lib.ground")
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    if not (pawn and pawn:IsValid()) then return "error: no pawn" end
    local l = pawn:K2_GetActorLocation()
    local base = ground.zAt(pawn, l.X, l.Y, l.Z, 50, 300)
    if not base then return "error: no floor under her" end
    local lines = { string.format("floor %.1f at %.1f %.1f, step %d", base, l.X, l.Y, step) }
    for dy = radius, -radius, -step do
        local row = {}
        for dx = -radius, radius, step do
            local c
            if dx == 0 and dy == 0 then c = "S" else
                local z = ground.zAt(pawn, l.X + dx, l.Y + dy, base, 400, 1500)
                if not z then c = " " else
                    local d = z - base
                    c = (math.abs(d) <= 20 and ".") or (d > 100 and "^") or (d < -100 and "v") or (d > 0 and "+") or "-"
                end
            end
            row[#row + 1] = c
        end
        lines[#lines + 1] = "|" .. table.concat(row) .. "|"
    end
    return table.concat(lines, "\n")
end

function M.status()
    if run then return string.format("running %s pass %d move %d/%d", run.phase, run.pass, run.index, #run.order) end
    return last or "idle"
end

function M.abort()
    if run then finish("aborted") end
    return "ok"
end

return M
