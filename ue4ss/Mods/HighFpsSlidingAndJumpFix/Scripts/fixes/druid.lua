-- Moves the green druid's Energize notify ahead of the cast's blend-out (docs/findings/druid-energize.md).

local config = require("config")
local log = require("lib.log")
local lookup = require("lib.lookup")

local DRUID_MONTAGE = "/CES1035_GreenDruid/Animations/Montages/AM_CES1035_GreenDruid_Casting_Up.AM_CES1035_GreenDruid_Casting_Up"
local DRUID_NOTIFY_TIME = 0.25089103       -- the montage's Energize notify time (skip the fix if the asset differs)
local DRUID_FIXED_NOTIFY_TIME = 0.24986279 -- AM_CES1035_GreenDruid_Casting_Out's Energize notify time

local fix = {
    name = "druid Energize fix",
    enabled = config.FIX_DRUID_ENERGIZE,
    retryIn = 0, lookups = 1, -- lookup bookkeeping (see lib/lookup.lua)
}

-- The engine reads the time as LinkValue + TriggerTimeOffset. Returns nil when already moved.
local function patchDruidMontage(montage)
    local notifies = montage.Notifies
    for i = 1, notifies:GetArrayNum() do
        local notify = notifies[i]
        if notify.NotifyName:ToString() == "Energize" then
            local time = notify.LinkValue
            if math.abs(time - DRUID_NOTIFY_TIME) > 1e-4 then
                error(string.format("unexpected Energize notify time %.5f", time))
            end
            local offset = DRUID_FIXED_NOTIFY_TIME - time
            if math.abs(notify.TriggerTimeOffset - offset) < 1e-6 then return nil end
            notify.TriggerTimeOffset = offset
            local triggerTime = time + notify.TriggerTimeOffset -- read back
            if math.abs(triggerTime - DRUID_FIXED_NOTIFY_TIME) > 1e-6 then
                error(string.format("TriggerTimeOffset write didn't stick (trigger time %.5f)", triggerTime))
            end
            return triggerTime
        end
    end
    error("no Energize notify")
end

function fix.update()
    local montage = lookup.find(fix, DRUID_MONTAGE)
    if not montage then return end
    -- Created but not loaded yet: try again later (found lookups don't hitch).
    if montage.Notifies:GetArrayNum() == 0 then fix.lookups = math.max(fix.lookups, 1) return end
    fix.lookups = 0
    local triggerTime = patchDruidMontage(montage)
    if triggerTime then log("druid Energize notify moved to %.5f s", triggerTime) end
end

if fix.enabled then
    lookup.watch("/Script/Engine.AnimMontage", "AM_CES1035_GreenDruid_Casting_Up", fix)
end

return fix
