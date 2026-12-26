-- Closes a take's text boxes in its replay when the recording closed them, with a real Enter: the box takes the player's
-- press before the button hooks see it, so no take holds one (docs/probe.md, "Text boxes in a replay").
local log = require("lib.log")
local realkeys = require("lib.realkeys")

local replaytalk = {}

local ROUGH = 1.0       -- seconds by which a searched-for box's start and end may be late (lib/textbox.lua)
local NEAR = 1.5        -- seconds a run's box may open from the recording's and still be the same one
local STILL = 0.25      -- seconds the talk camera stands still before the closing press sets it moving
local EDGE = 0.1        -- seconds around the times a box may have closed in which the camera's start still counts
local PAGES_LEAD = 1.5  -- seconds before the closing press at which the text is skipped to its last page
local PAGE_EVERY = 0.3  -- seconds between presses that skip or turn a page: the last one's effect must show first
local CLOSE_EVERY = 0.5 -- seconds before a closing press that did nothing is repeated
local KEY_FRAMES = 1.5  -- a posted key acts between one and two frames later

-- When the talk camera last starts to move between from and to, or nil.
function replaytalk.cameraCue(rows, from, to)
    local cue, stillFrom = nil, nil
    for i = 2, #rows do
        local a, b = rows[i - 1], rows[i]
        if b.t > to + EDGE then break end
        if not (a.cyaw and b.cyaw) then return nil end
        if a.cyaw == b.cyaw and a.cpitch == b.cpitch then
            stillFrom = stillFrom or a.t
        else
            if stillFrom and b.t >= from - EDGE and a.t - stillFrom >= STILL then cue = b.t end
            stillFrom = nil
        end
    end
    return cue
end

-- One plan per recorded box: { from, to, closes = times of the closing presses, rough = they are estimates }.
function replaytalk.plans(recorded, rows)
    local plans = {}
    for _, talk in ipairs(recorded and recorded.talks or {}) do
        if talk.kind == "box" then
            local to = talk.t + talk.len
            local plan = { from = talk.t, to = to, closes = {}, done = 0, rough = not recorded.presses }
            for _, t in ipairs(recorded.presses or {}) do
                if t > talk.t - 0.01 and t < to + 0.01 then plan.closes[#plan.closes + 1] = t end
            end
            if plan.rough then
                plan.closes[1] = replaytalk.cameraCue(rows, to - ROUGH, to) or math.max(talk.t, to - ROUGH / 2)
            end
            plans[#plans + 1] = plan
        end
    end
    return plans
end

-- A box with a press left comes first; a closed rough one only when no other is near (it may have been several in a row).
local function planFor(plans, t)
    local used = nil
    for _, p in ipairs(plans) do
        if t >= p.from - NEAR and t <= p.to + NEAR then
            if p.done < #p.closes then return p end
            if p.rough then used = used or p end
        end
    end
    return used
end

-- Each played frame at take time t; box is lib/textbox.lua's. Returns true when it pressed.
function replaytalk.step(plans, t, dt, box)
    if plans.serial ~= box.serial then
        local before = plans.now
        plans.serial, plans.replied, plans.shown, plans.pressedAt = box.serial, false, false, nil
        -- An older take's box may have been several in a row, and the run may be behind it: the rest are still its own.
        local more = before and before.rough and plans.closedAt and t - plans.closedAt <= NEAR
        -- ...unless another box's recorded start has come.
        local pick = planFor(plans, t)
        local other = pick and pick ~= before and pick.done < #pick.closes and t >= pick.from - ROUGH
        plans.now = more and not other and before or pick
    end
    local p = plans.now
    if not p then return false end
    if box.replied then
        if not plans.replied then
            plans.replied, plans.closedAt, p.done = true, t, p.done + 1
            log("replay: text box closed at %.2f s (the recording: %s%.2f)", t, p.rough and "about " or "", p.closes[p.done] or p.to)
        end
        return false
    end
    if not box.up then return false end
    if box.shown and not plans.shown then plans.shown, plans.pressedAt = true, nil end
    -- Beyond the known closing presses: a further box of an older take, closed as it comes.
    local closeAt = p.closes[p.done + 1] or p.closes[#p.closes]
    local due, every = closeAt - KEY_FRAMES * dt, CLOSE_EVERY
    if not box.shown then due, every = closeAt - PAGES_LEAD, PAGE_EVERY end
    if t < due or plans.pressedAt and t - plans.pressedAt < every then return false end
    if not realkeys.ready() or not realkeys.tap(realkeys.ENTER) then return false end
    plans.pressedAt = t
    return true
end

return replaytalk
