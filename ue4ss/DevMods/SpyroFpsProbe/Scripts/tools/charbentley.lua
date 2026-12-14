-- Scripted real-key sequences for Spyro 3's sub-characters (written for Bentley, docs/findings/char-bentley.md),
-- with a per-frame CSV of the pawn's movement, so the same inputs can be played at 30 and at a high cap.
--
-- The sub-characters read their buttons natively as input axes (SP3_Char_*: WASD, Space, LeftShift, F, X, ...;
-- docs/probe.md "Playing as another character"), so lib/input.lua cannot move them; this posts real keys through
-- lib/realkeys.lua instead, timed by game time measured here (the sum of world delta seconds), not by the pipe.
--
-- Registered as a command when required, so a test script does:
--   Invoke-Probe "eval require('tools.charbentley') and 'loaded'"
--   Invoke-Probe "charseq name=walk keys=0:dW,2:uW,3.5:end" -Timeout 60
-- keys: comma-separated <seconds>:<d|u><KEY> (down/up), and <seconds>:end. KEY is one of the names in VK.
-- Optional: wait=<s> standing still before t=0 (default 0.5), yaw=<deg> turns the pawn and the camera to that
-- yaw first, sample=anim appends the SP3_AnimInstance BaseState/BaseSubState, sample=abil the abilities flagged Active, and
-- sample=<lua expression> any value (pawn and cmc in scope; no spaces or quotes: the command line splits on spaces).
-- Writes charseq_<name>_cap<cap>.csv in the probe folder and answers with its path and a one-line summary.
--
--   "charseq" lines  a sequence starting and ending
local cmd = require("lib.cmd")
local log = require("lib.log")
local paths = require("lib.paths")
local realkeys = require("lib.realkeys")
local state = require("lib.state")
local UEHelpers = require("UEHelpers")

local charseq = {}

local VK = {
    W = 0x57, A = 0x41, S = 0x53, D = 0x44, SPACE = 32, SHIFT = 16, F = 0x46, X = 0x58, Q = 0x51, E = 0x45,
    UP = 0x26, DOWN = 0x28, LEFT = 0x25, RIGHT = 0x27, TWO = 0x32, ENTER = 13,
}

local function parseKeys(spec)
    local events = {}
    for item in tostring(spec or ""):gmatch("[^,]+") do
        local at, what = item:match("^%s*([%d%.]+):(%S+)%s*$")
        at = tonumber(at)
        if not at then return nil, "bad event '" .. item .. "'" end
        if what == "end" then
            events[#events + 1] = { t = at, kind = "end" }
        else
            local dir, key = what:match("^([du])(%w+)$")
            if not dir or not VK[key:upper()] then return nil, "bad key '" .. what .. "'" end
            events[#events + 1] = { t = at, kind = dir, key = key:upper(), vk = VK[key:upper()] }
        end
    end
    table.sort(events, function(a, b) return a.t < b.t end)
    if #events == 0 or events[#events].kind ~= "end" then return nil, "keys must finish with <s>:end" end
    return events
end

local statics = nil
local function worldDt(pawn)
    if not (statics and statics:IsValid()) then statics = UEHelpers.GetGameplayStatics() end
    return statics:GetWorldDeltaSeconds(pawn)
end

cmd.register("charseq", function(ctx, args)
    local events, err = parseKeys(args.keys)
    if not events then return "error", err end
    if not realkeys.start() then return "error", "key helper did not start" end
    local name = args.name or "seq"
    local waitFor = tonumber(args.wait) or 0.5
    local extra = nil
    if args.sample == "abil" then
        -- the SP3 character's active abilities by first letter (J jump, M melee, ...; SP3CharAbilityInfo.Active)
        extra = function(pawn)
            local abils = pawn.SP3_Character.m_abilSet.m_abils
            local out = ""
            for i = 1, #abils do
                local a = abils[i]
                if a.Active then out = out .. tostring(a.Name:ToString()):sub(1, 1) end
            end
            return out
        end
    elseif args.sample == "anim" then
        -- the native SP3_AnimInstance's state names (BaseState/BaseSubState: what the character is doing)
        local anim = nil
        extra = function(pawn)
            if not (anim and anim:IsValid()) then anim = pawn.Mesh:GetAnimInstance() end
            return anim.BaseState:ToString() .. "/" .. anim.BaseSubState:ToString()
        end
    elseif args.sample == "input" then
        -- what the jump button reads as through the engine: the pawn's SP3_Char_FaceD axis and Space's key state
        local axis, key = FName("SP3_Char_FaceD"), { KeyName = FName("SpaceBar") }
        extra = function(pawn)
            local okA, a = pcall(function() return pawn:GetInputAxisValue(axis) end)
            local okK, k = pcall(function() return pawn.Controller:IsInputKeyDown(key) end)
            return string.format("axis=%s key=%s", okA and tostring(a) or "e", okK and tostring(k) or "e")
        end
    elseif args.sample then
        local chunk, e = load("local pawn, cmc = ...; return " .. args.sample, "=sample", "t", _G)
        if not chunk then return "error", "sample: " .. tostring(e) end
        extra = chunk
    end
    if args.yaw and ctx.pawn then
        local yaw = tonumber(args.yaw)
        ctx.pawn:K2_SetActorRotation({ Pitch = 0, Yaw = yaw, Roll = 0 }, true)
        if ctx.pc then ctx.pc:SetControlRotation({ Pitch = -10, Yaw = yaw, Roll = 0 }) end
    end
    local file = string.format("%s\\charseq_%s_cap%s.csv", paths.modDir, name, tostring(state.fpsCap))
    local rows = { "t,dt,x,y,z,vx,vy,vz,yaw,mode,keys,extra" }
    local held = {}
    local nextEvent, t, phase, waited = 1, -waitFor, "wait", 0
    local firstMove, startPos, maxSpeed, frames, dtSum = nil, nil, 0, 0, 0
    local pawnAddress = ctx.pawn and ctx.pawn:GetAddress()
    log("charseq %s: %d events, cap %s", name, #events, tostring(state.fpsCap))

    local function releaseAll()
        for key, vk in pairs(held) do realkeys.up(vk); held[key] = nil end
    end

    return "started", "running " .. name, function(now)
        local pawn, cmc = now.pawn, now.cmc
        if not (pawn and pawn:IsValid() and cmc) or pawn:GetAddress() ~= pawnAddress then
            releaseAll()
            return "error", "the pawn changed or went away"
        end
        if phase == "wait" and not realkeys.ready() then return nil end
        local dt = worldDt(pawn)
        t = t + dt
        if t >= 0 then
            phase = "run"
            while events[nextEvent] and events[nextEvent].t <= t do
                local ev = events[nextEvent]
                nextEvent = nextEvent + 1
                if ev.kind == "end" then
                    releaseAll()
                    local f = io.open(file, "w")
                    if f then f:write(table.concat(rows, "\n"), "\n"); f:close() end
                    local l = pawn:K2_GetActorLocation()
                    local moved = startPos and math.sqrt((l.X - startPos.X) ^ 2 + (l.Y - startPos.Y) ^ 2) or 0
                    local text = string.format("%s fps=%.0f moved=%.1f maxSpeed=%.1f firstMove=%s -> %s", name,
                        frames > 0 and frames / dtSum or 0, moved, maxSpeed,
                        firstMove and string.format("%.3f", firstMove) or "none", file)
                    log("charseq %s", text)
                    return "done", text
                elseif ev.kind == "d" then
                    realkeys.down(ev.vk); held[ev.key] = ev.vk
                else
                    realkeys.up(ev.vk); held[ev.key] = nil
                end
            end
        end
        local l = pawn:K2_GetActorLocation()
        local v = cmc.Velocity
        local rot = pawn:K2_GetActorRotation()
        if t >= 0 then
            frames, dtSum = frames + 1, dtSum + dt
            if not startPos then startPos = { X = l.X, Y = l.Y } end
            local speed = math.sqrt(v.X * v.X + v.Y * v.Y)
            if speed > maxSpeed then maxSpeed = speed end
            if not firstMove and (math.abs(l.X - startPos.X) + math.abs(l.Y - startPos.Y)) > 0.01 then firstMove = t end
        end
        local keys = {}
        for key in pairs(held) do keys[#keys + 1] = key end
        table.sort(keys)
        local x = ""
        if extra then
            local ok, value = pcall(extra, pawn, cmc)
            x = ok and tostring(value) or "err"
            x = x:gsub(",", ";")
        end
        rows[#rows + 1] = string.format("%.5f,%.5f,%.4f,%.4f,%.4f,%.3f,%.3f,%.3f,%.3f,%d,%s,%s", t, dt, l.X, l.Y, l.Z,
            v.X, v.Y, v.Z, rot.Yaw, cmc.MovementMode, table.concat(keys, "+"), x)
        return nil
    end, 120
end, { pawn = true, help = "charseq name=<n> keys=<s>:<d|u><KEY>,...,<s>:end [wait=<s>] [yaw=<deg>] [sample=anim|abil|<lua>] - real-key sequence with a per-frame CSV (tools/charbentley.lua)" })

return charseq
