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
-- left, the original lengths are put back. Nothing else of the attack is touched.
local config = require("config")
local log = require("lib.log")
local util = require("lib.util")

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
local bases = {}    -- component address -> its attacks' original m_timeMax, read once (never a value we wrote)
local logged = false
local TIMES = { X = 0, Y = 0, Z = 0, W = 0 } -- reused for every m_timeMax write
local nextLook = 0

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
            saved[i] = { X = t.X, Y = t.Y, Z = t.Z, W = t.W }
        end
        bases[address] = saved
    end
    local attacks = {}
    for i, base in ipairs(saved) do
        local t30 = {}
        for _, k in ipairs(KEYS) do t30[k] = length30(base[k]) end
        attacks[i] = { base = base, t30 = t30 }
    end
    return { comp = comp, address = address, attacks = attacks, at = "base" }
end

local WANT = { X = 0, Y = 0, Z = 0, W = 0 }

function fix.update(ctx)
    if current and not current.comp:IsValid() then current = nil end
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
end

function fix.reset()
    restore()
    nextLook = 0
end

function fix.disable()
    restore()
end

return fix
