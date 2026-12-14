-- Test-only: Wwise components stop ticking (`mode <name> ak=off`, tools/Invoke-Probe.ps1). Measured 2026-12-14
-- at 0.21-0.33 ms of game thread a frame in LS212, LS322 and LS305 (docs/findings/frame-rate-ceiling.md), which
-- a high-cap test can use, since tests don't listen to the game. Never in the fix mod: a moving sound would stop
-- following its source. Off by default; `mode full` and `ak=on` put every tick back.
-- Components created while it is on are switched off two frames later (main.lua's NotifyOnNewObject feeds
-- onNew); an object kept from one frame to the next is IsValid-checked before every touch.
local akmute = {}

local CLASS = "/Script/AkAudio.AkComponent"
local DELAY_FRAMES = 2
local on = false
local muted = {}     -- components whose tick we switched off
local pending = {}   -- { object, frame } from NotifyOnNewObject
local frame = 0
local RECHECK_PER_FRAME = 8   -- muted components checked again each frame, round robin
local cursor = 1              -- round robin position in muted

akmute.CLASS = CLASS

local function try(f)
    local ok, v = pcall(f)
    if ok then return v end
    return nil
end

local function mute(c)
    if c and c:IsValid() and try(function() return c:IsComponentTickEnabled() end) then
        c:SetComponentTickEnabled(false)
        muted[#muted + 1] = c
    end
end

function akmute.onNew(object)
    if on then pending[#pending + 1] = { object, frame } end
end

-- Once a frame, from main.lua's loop. A level reset (a replay starting) switches back on the ticks of the
-- components it keeps, so while muted a few of them are checked again each frame (~250 within ~30 frames);
-- freed ones are dropped. New components come through pending.
function akmute.update()
    frame = frame + 1
    if on and #muted > 0 then
        for _ = 1, math.min(RECHECK_PER_FRAME, #muted) do
            if cursor > #muted then cursor = 1 end
            local c = muted[cursor]
            if not c:IsValid() then
                table.remove(muted, cursor)
            else
                if try(function() return c:IsComponentTickEnabled() end) then
                    pcall(function() c:SetComponentTickEnabled(false) end)
                end
                cursor = cursor + 1
            end
        end
    end
    if #pending == 0 then return end
    local keep = {}
    for _, p in ipairs(pending) do
        if frame - p[2] >= DELAY_FRAMES then pcall(mute, p[1]) else keep[#keep + 1] = p end
    end
    pending = keep
end

function akmute.on() return on end

-- Returns how many components it changed.
function akmute.set(wantOff)
    if wantOff == on then return 0 end
    local n = 0
    if wantOff then
        on = true
        for _, c in ipairs(FindAllOf("AkComponent") or {}) do
            local before = #muted
            pcall(mute, c)
            if #muted > before then n = n + 1 end
        end
    else
        on = false
        pending = {}
        for _, c in ipairs(muted) do
            if c:IsValid() and pcall(function() c:SetComponentTickEnabled(true) end) then n = n + 1 end
        end
        muted = {}
        cursor = 1
    end
    return n
end

return akmute
