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

-- Once a frame, from main.lua's loop: nothing to do unless components were created.
function akmute.update()
    frame = frame + 1
    if #pending == 0 then return end
    local keep = {}
    for _, p in ipairs(pending) do
        if frame - p[2] >= DELAY_FRAMES then pcall(mute, p[1]) else keep[#keep + 1] = p end
    end
    pending = keep
end

function akmute.on() return on end

-- A level reset (a replay's sublevel reload) switches the ticks of the components it keeps back on (measured
-- 2026-12-14: 153 of 235 ticking again after one LS213 replay). tools/replay.lua calls this once when the
-- reload is done, before the take starts; freed components are dropped. Returns how many it switched off again.
function akmute.reapply()
    if not on then return 0 end
    local keep, n = {}, 0
    for _, c in ipairs(muted) do
        if c:IsValid() then
            keep[#keep + 1] = c
            if try(function() return c:IsComponentTickEnabled() end) then
                pcall(function() c:SetComponentTickEnabled(false) end)
                n = n + 1
            end
        end
    end
    muted = keep
    return n
end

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
    end
    return n
end

return akmute
