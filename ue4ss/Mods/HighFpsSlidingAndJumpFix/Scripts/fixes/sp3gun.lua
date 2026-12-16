-- Agent 9's blaster waits its delay in whole frames and one more: set for the 30 FPS gap (docs/findings/char-agent9.md).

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
        -- Not every frame: a pawn without a gun costs a property miss.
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
