-- Stop distance from full walk speed at the current FPS cap, with real keys (docs/findings/braking.md).
--
-- Started from tools/tests/game/stop_distance.ps1 through `eval require("tools.stoptest").start(...)`.
-- Each stop: the player is put back at home (where they stood at the first start, plus dx/dy, kept for the
-- whole game run so a second cap starts from the same spot), with no velocity, left standing SETTLE
-- seconds, then W is held `hold` seconds (a posted key, lib/realkeys.lua) and released, and the run
-- records AFTER seconds more. One CSV row per frame: stop, time since W went down, dt, position relative
-- to home, velocity, movement mode and whether W is down. tools/tests/game/stop_distance_measure.ps1
-- turns it into the braking distance and time.
--
-- Its own LoopInGameThreadAfterFrames (registered once): that loop never stops in this UE4SS build
-- (docs/probe.md), so it returns at once when no run is going.
--
--   "stoptest" lines  the run starting, the end and the CSV path
local controller = require("lib.controller")
local log = require("lib.log")
local paths = require("lib.paths")
local realkeys = require("lib.realkeys")
local UEHelpers = require("UEHelpers")

local M = {}

local VK_W = 0x57
local SETTLE = 1.2 -- seconds standing still before each stop
local AFTER = 1.5  -- seconds recorded after the release

local run = nil
local last = nil

local function now(pawn)
    return UEHelpers.GetGameplayStatics():GetTimeSeconds(pawn)
end

local function finish(text)
    if run and run.down then realkeys.up(VK_W) end
    if run and run.file then run.file:close() end
    last = text
    log("stoptest: %s", text)
    run = nil
end

local function place(pawn, pc, cmc)
    pawn:K2_TeleportTo(run.home, { Pitch = 0, Yaw = run.yaw, Roll = 0 })
    cmc.Velocity = { X = 0, Y = 0, Z = 0 }
    if run.control then
        pcall(function() pc:SetControlRotation(run.control) end)
    end
end

local function tick()
    if not run then return end
    local pc = controller.get()
    if not (pc and pc:IsValid()) then return end
    local pawn = pc.Pawn
    if not (pawn and pawn:IsValid()) then return end
    if pawn:GetAddress() ~= run.pawn then finish("error: the player changed (died or swapped)") return end
    local cmc = pawn.CharacterMovement
    if not cmc:IsValid() then return end
    local t = now(pawn)
    if run.lastT == t then return end -- paused
    local dt = run.lastT and (t - run.lastT) or 0
    run.lastT = t

    if run.phase == "keys" then
        if not realkeys.ready() then
            if t - run.t0 > 10 then finish("error: key helper not ready") end
            return
        end
        run.phase, run.t0 = "settle", t
        place(pawn, pc, cmc)
        return
    end
    if run.phase == "settle" then
        if t - run.t0 < 0.1 then place(pawn, pc, cmc) end
        if t - run.t0 < SETTLE then return end
        run.phase, run.t0, run.down = "stop", t, true
        realkeys.down(VK_W)
    end

    local st = t - run.t0
    if run.down and st >= run.hold then
        realkeys.up(VK_W)
        run.down = false
    end
    local l = pawn:K2_GetActorLocation()
    local v = cmc.Velocity
    run.file:write(string.format("%d,%.5f,%.5f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%s\n",
        run.stop, st, dt, l.X - run.home.X, l.Y - run.home.Y, l.Z - run.home.Z,
        v.X, v.Y, v.Z, cmc.MovementMode, run.down and "W" or ""))
    if l.Z - run.home.Z < -300 then finish("error: fell off") return end
    if st >= run.hold + AFTER then
        run.stop = run.stop + 1
        if run.stop > run.stops then finish("done: " .. run.path) return end
        run.phase, run.t0 = "settle", t
    end
end

-- opts: cap (for the file name), stops (default 3), hold (seconds of W, default 1.0), dx, dy (home offset
-- on the first start of a game run), rehome (take home again).
function M.start(opts)
    opts = opts or {}
    if run then return "error: a run is going" end
    local pc = controller.get()
    local pawn = pc and pc:IsValid() and pc.Pawn
    if not (pawn and pawn:IsValid()) then return "error: no pawn" end
    local home = rawget(_G, "STOPTEST_HOME")
    if not home or opts.rehome then
        local p = pawn:K2_GetActorLocation()
        local r = pawn:K2_GetActorRotation()
        local c = nil
        pcall(function() local cr = pc:GetControlRotation(); c = { Pitch = cr.Pitch, Yaw = cr.Yaw, Roll = 0 } end)
        home = { at = { X = p.X + (tonumber(opts.dx) or 0), Y = p.Y + (tonumber(opts.dy) or 0), Z = p.Z },
                 yaw = r.Yaw, control = c }
        rawset(_G, "STOPTEST_HOME", home)
    end
    local path = string.format("%s\\stoptest_%s_cap%s.csv", paths.modDir, os.date("%Y%m%d_%H%M%S"),
        tostring(opts.cap or "x"))
    local file = io.open(path, "w")
    if not file then return "error: cannot write " .. path end
    file:write("stop,t,dt,x,y,z,vx,vy,vz,mode,keys\n")
    run = { home = home.at, yaw = home.yaw, control = home.control, pawn = pawn:GetAddress(),
            stops = tonumber(opts.stops) or 3, hold = tonumber(opts.hold) or 1.0, stop = 1,
            path = path, file = file, phase = "keys", t0 = now(pawn), down = false }
    realkeys.start()
    if not rawget(_G, "STOPTEST_LOOP") then
        rawset(_G, "STOPTEST_LOOP", true)
        LoopInGameThreadAfterFrames(1, function()
            local ok, err = pcall(tick)
            if not ok then finish("error: " .. tostring(err)) end
        end)
    end
    log("stoptest: started at %.1f %.1f %.1f, %d stop(s)", home.at.X, home.at.Y, home.at.Z, run.stops)
    return "started " .. path
end

function M.status()
    if run then return string.format("running %s stop %d/%d", run.phase, run.stop, run.stops) end
    return last or "idle"
end

function M.abort()
    if run then finish("aborted") end
    return "ok"
end

return M
