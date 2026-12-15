-- Spyro 3 sub-character melee (Sheila's kick, Bentley's club): the attack's phases end up to a frame early above 30 FPS.
-- docs/findings/char-sheila.md, "Kick" (measured 2026-12-14, LS306, 30 and 320).
--
-- Their melee is the native Melee ability of the SP3_CharacterComponent (pawn.SP3_Character, params m_melee.m_attacks:
-- one entry per attack, its m_timeMax a Vector4 of four phase lengths). Each phase ends on the first frame its
-- elapsed time reaches its length, so it lasts ceil(T / dt) frames. At 30 FPS that rounds every phase up to whole
-- 1/30 s frames: Sheila's kick (0.05, 0.2, 0.25, 0.15 s) is 2 + 6 + 8 + 5 = 21 frames, 0.700 s (measured 0.700),
-- while at 320 it is about 0.65 s and its hit phase starts at 0.05 s instead of 0.067. Bentley's club Spin runs
-- on the same code (0.633 s at 30, 0.604 at 320; docs/findings/char-bentley.md).
--
-- Fix, the way fixes/sp3gun.lua does the gun: while frames are shorter than 1/30 s, every phase length is set each
-- frame to the length that ends it within half a frame of its 30 FPS time at this frame time (lengthsFor). At 30 FPS or slower, and for a pawn that is
-- left, the original lengths are put back.
--
-- The braking frame at an attack's end (docs/findings/char-sheila.md, "Kick"): while a walking attack runs, MaxWalkSpeed is
-- m_moveScalar x her walk speed (Sheila 0.65 x 315 = 204.75); the frame it ends puts MaxWalkSpeed back, and the frame
-- after that has no acceleration, so the engine brakes for one frame. At 30 FPS that frame is 1/30 s of braking
-- (two 1/60 s steps: 204.4 -> 105.6), at 320 it is 1/320 s (206.8 -> 196.0), so she walks on from ~90 faster: over the next 0.5 s the braking frame costs ~30 units at 30 FPS and
-- 2.3 at 320 (tools\tests\submelee_test.lua's model).
-- Above 30 FPS, from that braking frame on, the velocity is the engine's 1/30 s braking of the velocity before it
-- (movement.brake), held for 1/30 s from the braking frame's start: each frame, after the engine accelerated, the
-- velocity is put back to it, then she accelerates from it as at 30 FPS. The frame's distance is not corrected: the
-- braking frame moves (v - v30) x dt too far, 0.28 units at 320 and 0.6 at 120.
local config = require("config")
local log = require("lib.log")
local util = require("lib.util")
local movement = require("lib.movement")

local fix = { name = "SP3 melee timing fix", enabled = config.FIX_SUBCHAR_MELEE, failed = false }

local REF = util.REFERENCE_FPS
local EPS = 1e-4
local KEYS = { "X", "Y", "Z", "W" }

-- The 30 FPS length of a phase of `t` seconds (whole 1/30 s frames, at least one).
local function length30(t)
    if t <= 0 then return t end
    return math.max(1, math.ceil(t * REF - EPS)) / REF
end
fix.length30 = length30

-- The four phase lengths (into `out`) that end each phase within half a frame of its 30 FPS end when frames are `dt`
-- long: phase i gets round(C_i / dt) - round(C_(i-1) / dt) frames (at least one), C_i being the 30 FPS end of phase i
-- counted from the attack's start, and the length (n - 0.5) * dt makes ceil(T / dt) = n. Rounding each phase on
-- its own instead would let four half-frame errors add up to two frames near 30 FPS.
local function lengthsFor(t30, dt, out)
    local c, before = 0, 0
    for _, k in ipairs(KEYS) do
        local t = t30[k]
        if t <= 0 then
            out[k] = t
        else
            c = c + t
            local n = math.max(1, math.floor(c / dt + 0.5) - before)
            before = before + n
            out[k] = (n - 0.5) * dt
        end
    end
    return out
end
fix.lengthsFor = lengthsFor

local current = nil -- { comp, address, attacks = { { base = {X,Y,Z,W}, t30 = {...} } }, at = "base"|dt }
local bases = {}    -- component address -> its attacks' original m_timeMax, read once (never a value we wrote); kept
                    -- only while that component is current: a later one can reuse a freed one's address (Bentley's
                    -- landing where Sheila's was would take her kick times), and a restored one holds its originals
local logged = false
local TIMES = { X = 0, Y = 0, Z = 0, W = 0 } -- reused for every m_timeMax write
local nextLook = 0
local MOVE_WALKING = 1
local VELOCITY = { X = 0, Y = 0, Z = 0 }
local eb = { maxWs = nil, vx = 0, vy = 0, armed = 0, hold = false, left = 0, x = 0, y = 0 } -- the end braking
fix.eb = eb

local function attacksOf(comp)
    local ok, list = pcall(function() return comp.m_melee.m_attacks end)
    return ok and list or nil
end

local function write(entry, values)
    for _, k in ipairs(KEYS) do TIMES[k] = values[k] end
    entry.m_timeMax = TIMES -- the whole struct, so the write goes through the property
end

local function restore()
    if current and current.comp:IsValid() then
        local list = attacksOf(current.comp)
        if list then
            for i, a in ipairs(current.attacks) do
                local entry = list[i]
                if entry then write(entry, a.base) end
            end
        end
    end
    if current then bases[current.address] = nil end
    current = nil
end

-- The pawn's SP3 component with at least one melee attack, wrapped; nil for a pawn without one (Spyro).
local function find(pawn)
    local ok, comp = pcall(function()
        local c = pawn.SP3_Character
        if c and c:IsValid() then return c end
        return nil
    end)
    if not (ok and comp) then return nil end
    local list = attacksOf(comp)
    if not list or #list == 0 then return nil end
    local address = comp:GetAddress()
    local saved = bases[address]
    if not saved then
        saved = {}
        for i = 1, #list do
            local t = list[i].m_timeMax
            saved[i] = { X = t.X, Y = t.Y, Z = t.Z, W = t.W, scalar = list[i].m_moveScalar }
        end
        bases[address] = saved
    end
    local attacks = {}
    for i, base in ipairs(saved) do
        local t30 = {}
        for _, k in ipairs(KEYS) do t30[k] = length30(base[k]) end
        attacks[i] = { base = base, t30 = t30, scalar = base.scalar or 0 }
    end
    return { comp = comp, address = address, attacks = attacks, at = "base" }
end

local WANT = { X = 0, Y = 0, Z = 0, W = 0 }

local function setVelocity(cmc, x, y, z)
    VELOCITY.X, VELOCITY.Y, VELOCITY.Z = x, y, z
    cmc.Velocity = VELOCITY
end

-- Whether MaxWalkSpeed going from `before` to `now` is one of the pawn's walking attacks ending (before = now x scalar).
local function attackEnded(before, now)
    if not (before and now > before + 0.5) then return false end
    for _, a in ipairs(current.attacks) do
        local s = a.scalar
        if type(s) == "number" and s > 0 and s < 1 and math.abs(before - now * s) < 0.5 then return true end
    end
    return false
end

local endLogged = false

-- The braking frame after a walking attack ends, as 1/30 s of braking held for 1/30 s (see the header).
local function endBraking(ctx, dt)
    local cmc = ctx.cmc
    local vel = ctx.vel
    if not (cmc and vel and cmc:IsValid()) then
        eb.maxWs, eb.armed, eb.hold = nil, 0, false
        return
    end
    local maxWs = cmc.MaxWalkSpeed
    local walking = ctx.mode == MOVE_WALKING
    local above = util.aboveReferenceFps(dt)
    local outX, outY = vel.X, vel.Y
    if eb.hold then
        -- after the braking frame: put back the 30 FPS frame's velocity until 1/30 s has passed since it began
        if not walking or not above or (eb.maxWs and maxWs < eb.maxWs - 0.5) or eb.left < dt / 2 then
            eb.hold = false
        else
            setVelocity(cmc, eb.x, eb.y, vel.Z)
            outX, outY = eb.x, eb.y
            eb.left = eb.left - dt
        end
    elseif eb.armed > 0 then
        eb.armed = eb.armed - 1
        if walking and above then
            local a = cmc:GetCurrentAcceleration()
            if a.X == 0 and a.Y == 0 then
                -- the braking frame: what a 1/30 s frame brakes the velocity before it to
                eb.armed = 0
                local x, y = movement.brake(cmc, eb.vx, eb.vy, util.REFERENCE_DT)
                eb.x, eb.y = x, y
                setVelocity(cmc, x, y, vel.Z)
                outX, outY = x, y
                eb.left = util.REFERENCE_DT - dt
                eb.hold = true
                if not endLogged then
                    endLogged = true
                    log("%s: braking frame after an attack as at 30 FPS (%.1f -> %.1f, engine %.1f)", fix.name,
                        math.sqrt(eb.vx * eb.vx + eb.vy * eb.vy), math.sqrt(x * x + y * y), math.sqrt(vel.X * vel.X + vel.Y * vel.Y))
                end
            end
        end
    end
    if walking and attackEnded(eb.maxWs, maxWs) then eb.armed = 2 end
    eb.maxWs, eb.vx, eb.vy = maxWs, outX, outY
end

function fix.update(ctx)
    if current and not current.comp:IsValid() then bases[current.address] = nil current = nil end
    if not current or nextLook <= 0 then
        -- every 60 frames: a new pawn (a level load, another character) has a new component; a pawn without
        -- one (Spyro) costs a property miss every 60 frames, not every frame
        nextLook = 60
        local found = find(ctx.pawn)
        if not found then
            if current then restore() end
            return
        end
        if not current or found.address ~= current.address then
            if current then restore() end
            current = found
        end
    end
    nextLook = nextLook - 1
    local dt = ctx.dt
    if util.aboveReferenceFps(dt) then
        local list = attacksOf(current.comp)
        if not list then return end
        for i, a in ipairs(current.attacks) do
            local entry = list[i]
            if entry then
                write(entry, lengthsFor(a.t30, dt, WANT))
            end
        end
        current.at = dt
        if not logged then
            logged = true
            log("%s: melee phases end at their 30 FPS times (first attack %.3f %.3f %.3f %.3f s)", fix.name,
                current.attacks[1].t30.X, current.attacks[1].t30.Y, current.attacks[1].t30.Z, current.attacks[1].t30.W)
        end
    elseif current.at ~= "base" then
        local list = attacksOf(current.comp)
        if list then
            for i, a in ipairs(current.attacks) do
                local entry = list[i]
                if entry then write(entry, a.base) end
            end
        end
        current.at = "base"
    end
    if config.FIX_SUBCHAR_MELEE then endBraking(ctx, dt) end
end

function fix.reset()
    restore()
    bases = {}
    eb.maxWs, eb.armed, eb.hold = nil, 0, false
    nextLook = 0
end

function fix.disable()
    restore()
end

return fix
