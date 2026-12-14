-- Sparx's shot in Spyro 3's top-down shooter levels (LS309 Crawdad Farm, LS318 Spider Town, LS327 Starfish
-- Reef, LS336 Bugbot Factory) fires faster at high FPS.
--
-- The shot is native: SP3_SparxComponent's m_attack.m_level[i] holds each weapon's m_cycleDelay (default
-- shot 0.12 s, sweeper 0, rocket / sea mine / ricochet 0.5), and the weapon fires again one frame after the
-- delay has run out in whole frames, so the spacing is (ceil(m_cycleDelay / dt) + 1) frames. Measured
-- 2026-12-13 in LS309 with the fire button held (tools/tests/game/char_sparx.ps1, docs/findings/char-sparx.md):
-- 30 FPS 0.1667 s (5 frames, 6 shots/s), ~230 FPS 0.127 s (7.9 shots/s), 31% more shots; fast taps fire on
-- 5 of 10 presses at 30 and 7 of 10 at 320.
--
-- The fix keeps the 30 FPS spacing, T30 = (ceil(d / (1/30)) + 1) / 30, by writing a shorter delay while a
-- frame is shorter than 1/30 s: d' = T30 - 1.5 * dt, so (ceil(d' / dt) + 1) * dt lands on T30 give or take
-- half a frame. dt is smoothed over a few frames (a shot spans dozens of them) so the delay is not rewritten
-- every frame. At 30 FPS and below the original delays are put back.
--
-- The originals are read from the component the first time it is seen. A component whose delays no longer
-- hold what this fix wrote last is a new one (a level load, or the address reused), and its delays are read
-- again.

local config = require("config")
local log = require("lib.log")
local util = require("lib.util")

local fix = { name = "Sparx shot rate fix", enabled = config.FIX_SPARX_SHOT_RATE, failed = false }

local SMOOTH = 0.1        -- weight of this frame's dt in the running average
local REWRITE = 0.0005    -- seconds a delay must move by before it is written again
local SPARX_CLASS = "CPS3344_Sparx"

local pawnAddress, pawnClass, comp = nil, nil, nil -- the pawn last looked at and its SP3_SparxComponent (or false)
local state = nil   -- { compAddress, originals = {d...}, t30 = {T...}, written = {d'...} }
local avgDt = nil

local function className(obj)
    local ok, name = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and name or ""
end

-- The pawn's SP3_SparxComponent when the pawn is Sparx, else nil. Looked up once per pawn.
local function sparxComponent(pawn)
    local address = pawn:GetAddress()
    local class = pawn:GetClass():GetAddress()
    if address ~= pawnAddress or class ~= pawnClass then
        pawnAddress, pawnClass, comp, avgDt = address, class, false, nil
        if className(pawn):find(SPARX_CLASS, 1, true) then
            local ok, c = pcall(function() return pawn.SP3_Sparx end)
            if ok and c and c:IsValid() then comp = c end
        end
    end
    if comp and not comp:IsValid() then comp = false end
    return comp or nil
end

local function readOriginals(c)
    local s = { compAddress = c:GetAddress(), originals = {}, t30 = {}, written = {} }
    local levels = c.m_attack.m_level
    for i = 1, levels:GetArrayNum() do
        local d = levels[i].m_cycleDelay
        s.originals[i] = d
        -- The 30 FPS spacing: whole frames of delay (rounded as the engine does, so 0.12 is 4) plus one.
        s.t30[i] = (math.ceil(d / util.REFERENCE_DT - 1e-4) + 1) * util.REFERENCE_DT
    end
    return s
end

local function write(c, s, values)
    local levels = c.m_attack.m_level
    for i, d in ipairs(values) do
        if not s.written[i] or math.abs(s.written[i] - d) > REWRITE then
            levels[i].m_cycleDelay = d
            s.written[i] = d
        end
    end
end

-- True when the component still holds what was last written (so the originals in `s` are its own).
local function stillOurs(c, s)
    if c:GetAddress() ~= s.compAddress then return false end
    local levels = c.m_attack.m_level
    for i, d in pairs(s.written) do
        if math.abs(levels[i].m_cycleDelay - d) > 1e-6 then return false end
    end
    return true
end

local function restore(c, s)
    if next(s.written) == nil then return end
    local levels = c.m_attack.m_level
    for i, d in ipairs(s.originals) do levels[i].m_cycleDelay = d end
    s.written = {}
end

local wanted = {}

function fix.update(ctx)
    local c = sparxComponent(ctx.pawn)
    if not c then return end
    if not state or not stillOurs(c, state) then state = readOriginals(c) end
    local dt = ctx.dt
    if not util.aboveReferenceFps(dt) then
        avgDt = nil
        restore(c, state)
        return
    end
    avgDt = avgDt and (avgDt + SMOOTH * (dt - avgDt)) or dt
    for i, t30 in ipairs(state.t30) do
        wanted[i] = math.max(0, t30 - 1.5 * avgDt)
    end
    write(c, state, wanted)
end

-- `state` is kept: it is what tells a component this fix has written to from a fresh one.
function fix.reset()
    pawnAddress, pawnClass, comp, avgDt = nil, nil, nil, nil
end

-- Put the delays back on an error, so the shot is left as the game has it.
function fix.disable(ctx)
    if comp and comp:IsValid() and state then pcall(restore, comp, state) end
    fix.reset()
    state = nil
end

return fix
