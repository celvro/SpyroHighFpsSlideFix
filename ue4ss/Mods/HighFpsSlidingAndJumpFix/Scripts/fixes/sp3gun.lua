-- Spyro 3 sub-character gun fire rate (Agent 9's blaster): about 10% faster held fire at high FPS
--
-- The player's gun is a child actor (BP_CPS3342_Agent9Gun_C on Agent 9's `Weapon` component) whose native
-- SP3_ProjLauncherComponent ("ProjLauncher") fires, then waits DelayTimes.Z (0.33 s) before the next shot of a
-- held trigger. The wait is counted in whole frames and the next shot comes a frame after it ends, so the gap
-- between shots is ceil(0.33 / dt) * dt + dt:
--   30 FPS   11 frames  0.367 s   (measured 0.367, 2026-12-13, docs/findings/char-agent9.md)
--   320 FPS            0.334 s   (measured 0.334-0.335)
--
-- Fix: while frames are shorter than 1/30 s, DelayTimes.Z is set every frame to the delay that gives the
-- 30 FPS gap at this frame time: gap30 - 1.5 * dt, so ceil(...) * dt + dt lands within half a frame of it.
-- gap30 comes from the launcher's own delay (ceil(D * 30) / 30 + 1/30), so a gun with another delay keeps
-- its own 30 FPS rhythm. At 30 FPS or slower the original delay is put back.

local config = require("config")
local engine = require("lib.engine")
local log = require("lib.log")
local util = require("lib.util")

local fix = { name = "SP3 gun fire rate fix", enabled = config.FIX_SP3_GUN_RATE, failed = false }

local REF = util.REFERENCE_FPS

local launcher = nil -- { obj, address, base } for the pawn's current gun
local logged = false
local delays = { X = 0, Y = 0, Z = 0 } -- reused for every DelayTimes write

-- The 30 FPS gap between held shots for a launcher delay of `base` seconds.
local function gap30(base)
    return math.ceil(base * REF - 1e-4) / REF + 1 / REF
end
fix.gap30 = gap30

-- The delay that gives `gap` at frame time `dt`: ceil(D / dt) * dt + dt ~= gap.
local function delayFor(gap, dt)
    return gap - 1.5 * dt
end
fix.delayFor = delayFor

local function setDelay(l, z)
    -- the whole struct, so the write goes through the property rather than a field of a copy
    delays.X, delays.Y, delays.Z = l.x, l.y, z
    l.obj.DelayTimes = delays
end

local function restore()
    if launcher and launcher.obj:IsValid() then
        setDelay(launcher, launcher.base)
    end
    launcher = nil
end

-- The pawn's gun launcher, or nil for a pawn without one (Spyro, Sheila ...). Only reflected properties are
-- read: Weapon (a ChildActorComponent), its ChildActor, the actor's ProjLauncher component.
local function find(pawn)
    local ok, l = pcall(function()
        local w = pawn.Weapon
        if not (w and w:IsValid()) then return nil end
        local g = w.ChildActor
        if not (g and g:IsValid()) then return nil end
        local c = g.ProjLauncher
        if not (c and c:IsValid()) then return nil end
        return c
    end)
    return ok and l or nil
end

local function wrap(l)
    local d = l.DelayTimes
    return { obj = l, address = l:GetAddress(), x = d.X, y = d.Y, base = d.Z }
end

local nextLook = 0

function fix.update(ctx)
    local current = launcher
    if current and not current.obj:IsValid() then current, launcher = nil, nil end
    if engine.frame >= nextLook then
        -- every 60 frames: a new pawn or gun (a level load, another character) is a new launcher;
        -- a pawn without one (Spyro) costs a property miss every 60 frames, not every frame
        nextLook = engine.frame + 60
        local l = find(ctx.pawn)
        if not l then
            if current then restore() end
            return
        end
        if not current or l:GetAddress() ~= current.address then
            if current then restore() end
            current = wrap(l)
            launcher = current
        end
    end
    if not current or current.base <= 0 then return end
    local dt = ctx.dt
    if util.aboveReferenceFps(dt) then
        setDelay(current, delayFor(gap30(current.base), dt))
        if not logged then
            logged = true
            log("%s: held fire every %.3f s as at 30 FPS (delay %.3f)", fix.name, gap30(current.base), current.base)
        end
    elseif not current.atBase then
        setDelay(current, current.base)
    end
    current.atBase = not util.aboveReferenceFps(dt)
end

function fix.reset()
    restore()
    nextLook = 0
end

function fix.disable()
    restore()
end

return fix
