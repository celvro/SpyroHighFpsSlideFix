-- Moving the played character: placing him on a stop, finding its target, and the stick and buttons of each frame.
local ground = require("lib.ground")
local igc = require("lib.igc")
local input = require("lib.input")
local levels = require("lib.levels")
local log = require("lib.log")
local routes = require("tools.routes")

local drive = {}

local LOOK_AHEAD = 260     -- how far ahead the walk looks for ground before stepping there
local DROP_AHEAD = 180     -- a drop deeper than this ahead of him counts as an edge, not a step down
local ARRIVE = 100 -- distance to the stop target at which the walk stops
local TALK_ARRIVE = 40 -- the same for a conversation; NPCs' talking range varies, so he mostly walks until he touches them
local STEER_FROM = 60 -- steer at the character while further than this
local CHASE_FROM = 15      -- the same for a charge, which is steered at its target until it is on it
local BYSTANDER_RADIUS = 2500   -- enemies this near a stop, other than its target, are slowed while it plays
local BYSTANDER_DILATION = 0.05 -- to this fraction of their own speed
local LEVEL_WITH = 150     -- he and a target count as on the same level within this much height
local STAND_ABOVE = 100    -- how far above the traced ground he is put, to land on it
local BLOCKED_BY_TARGET = 300 -- standing still this close to the target is arriving too: its collision can hold him off
local BLOCKED_AFTER = 1.0  -- seconds of walking before that counts, so a standing start is not "blocked"
drive.LOCKED_SPEED = 5     -- below this while being told to walk, he is not walking at all

local NO_AXES = {}   -- sticks centred, reused so driving a frame allocates nothing
local STEER = { leftX = 0, leftY = 0 } -- the stick pointed at the target, reused the same way
local FORWARD = { leftY = 1 } -- the same, for the check at the start of a stop after a locked one

-- Puts him on the stop, still, camera behind him (walking follows the control rotation). Returns true, nil, where; or false, why.
function drive.place(pawn, pc, cmc, stop, yaw)
    local level, origin = levels.current(pawn)
    if level ~= stop.level or not origin then return false, "in " .. tostring(level) end
    local x, y, z = routes.place(stop, origin)
    yaw = yaw or stop.yaw
    pawn:K2_TeleportTo({ X = x, Y = y, Z = z }, { Pitch = 0, Yaw = yaw, Roll = 0 })
    cmc.Velocity = { X = 0, Y = 0, Z = 0 }
    pc:SetControlRotation({ Pitch = stop.ctrlPitch, Yaw = yaw, Roll = 0 })
    pcall(function() pawn.FollowCamera:ResetBehind(true) end)
    return true, nil, { x = x, y = y, z = z }
end

-- The yaw from (x, y) to the target as it stands now.
function drive.yawTo(target, x, y)
    if not (target and pcall(function() return target:IsValid() end) and target:IsValid()) then return nil end
    local ok, loc = pcall(function() return target:K2_GetActorLocation() end)
    if not ok then return nil end
    local dx, dy = loc.X - x, loc.Y - y
    if dx * dx + dy * dy < 1 then return nil end
    return math.deg(math.atan(dy, dx))
end

-- The nearest living character of the stop's class, and the hostile ones around it.
function drive.findTarget(pawn, stop, x, y)
    local best, bestDist
    local others = {}
    for _, actor in ipairs(FindAllOf("PhasmidCharacter") or {}) do
        local ok = pcall(function() return actor:IsValid() end) and actor:IsValid()
        if ok and actor:GetAddress() ~= pawn:GetAddress() then
            local okClass, class = pcall(function() return actor:GetClass():GetFName():ToString() end)
            if okClass then
                local loc = actor:K2_GetActorLocation()
                local dist = (loc.X - x) ^ 2 + (loc.Y - y) ^ 2
                if class == stop.note then
                    local okState, state = pcall(function()
                        return actor.FalconEnemy:BP_GetCurrentStateName():ToString():lower()
                    end)
                    local dead = okState and (state:find("death", 1, true) or state:find("dead", 1, true))
                    if not dead and (not bestDist or dist < bestDist) then best, bestDist = actor, dist end
                end
                if dist < BYSTANDER_RADIUS * BYSTANDER_RADIUS and (class:find("^BP_CES") or class:find("^BP_CBS")) then
                    others[#others + 1] = actor
                end
            end
        end
    end
    local bystanders = {}
    for _, actor in ipairs(others) do
        if not best or actor:GetAddress() ~= best:GetAddress() then bystanders[#bystanders + 1] = actor end
    end
    return best, bystanders
end

-- Slows them to a crawl, so their hits don't make passes differ. Never to 0: a zero time step can turn velocity into NaN.
function drive.freeze(bystanders)
    local frozen = {}
    for _, actor in ipairs(bystanders or {}) do
        if actor:IsValid() then
            local ok, was = pcall(function() return actor.CustomTimeDilation end)
            if ok and type(was) == "number" and pcall(function() actor.CustomTimeDilation = BYSTANDER_DILATION end) then
                frozen[#frozen + 1] = { actor = actor, was = was }
            end
        end
    end
    return frozen
end

function drive.thaw(frozen)
    for _, entry in ipairs(frozen or {}) do
        if entry.actor:IsValid() then pcall(function() entry.actor.CustomTimeDilation = entry.was end) end
    end
end

-- A place `reach` from the target at its height, facing it, the side he is on first; nil when there is none.
local AROUND = { 0, 45, -45, 90, -90, 135, -135, 180 }
function drive.spotBeside(pawn, target, r, reach)
    local ok, loc = pcall(function() return target:K2_GetActorLocation() end)
    if not ok then return nil end
    local base = math.atan(r.y - loc.Y, r.x - loc.X)
    for _, turn in ipairs(AROUND) do
        local angle = base + math.rad(turn)
        local cx, cy = math.cos(angle), math.sin(angle)
        local x, y = loc.X + cx * reach, loc.Y + cy * reach
        local z = ground.zAt(pawn, x, y, loc.Z, LEVEL_WITH, LEVEL_WITH)
        local mid = z and ground.zAt(pawn, loc.X + cx * reach / 2, loc.Y + cy * reach / 2, loc.Z, LEVEL_WITH, LEVEL_WITH)
        if z and mid then
            return { x = x, y = y, z = z + STAND_ABOVE, yaw = math.deg(math.atan(-cy, -cx)) }
        end
    end
    return nil
end

function drive.levelWith(target, r)
    local ok, loc = pcall(function() return target:K2_GetActorLocation() end)
    return ok and math.abs(loc.Z - r.z) <= LEVEL_WITH
end

function drive.targetDistance(run, r)
    local target = run.target
    if not (target and pcall(function() return target:IsValid() end) and target:IsValid()) then return nil end
    local ok, loc = pcall(function() return target:K2_GetActorLocation() end)
    if not ok then return nil end
    return math.sqrt((loc.X - r.x) ^ 2 + (loc.Y - r.y) ^ 2)
end

local function atEdge(pawn, r)
    if r.mode ~= 1 and r.mode ~= 2 then return false end -- only while walking
    local rad = math.rad(r.yaw)
    local x, y = r.x + math.cos(rad) * LOOK_AHEAD, r.y + math.sin(rad) * LOOK_AHEAD
    return ground.zAt(pawn, x, y, r.z, 50, DROP_AHEAD) == nil
end

-- The stick that walks at the target from where the camera faces; nil when the phase's own stick should be used.
local function steerAt(run, pc, phase, r, distance, chase)
    local axes = phase.axes
    if not (axes and (axes.leftY or 0) > 0 and (axes.leftX or 0) == 0) then return nil end
    if not (distance and distance > (chase and CHASE_FROM or STEER_FROM)) then return nil end
    local ok, loc = pcall(function() return run.target:K2_GetActorLocation() end)
    if not ok then return nil end
    local okYaw, yaw = pcall(function() return pc:GetControlRotation().Yaw end)
    if not okYaw then return nil end
    local d = math.rad(math.deg(math.atan(loc.Y - r.y, loc.X - r.x)) - yaw)
    STEER.leftY, STEER.leftX = math.cos(d) * axes.leftY, math.sin(d) * axes.leftY
    return STEER
end

-- Sends the phase's input for this frame.
function drive.frame(run, pawn, pc, phase, into, r)
    local stop = run.step.entry.stop
    local distance = drive.targetDistance(run, r)
    local blocked = not run.arrived and distance and distance <= BLOCKED_BY_TARGET
        and (r.speed or 0) < drive.LOCKED_SPEED and run.elapsed > BLOCKED_AFTER
    local chase = distance and stop.script:find("^charge") ~= nil
    if chase then blocked = false end
    local edgeAhead = (chase or not run.arrived) and atEdge(pawn, r)
    local edge = edgeAhead and not chase
    local pause = edgeAhead and chase and distance > LOOK_AHEAD
    local talks = stop.script == "enterPlay"
    local reached = not chase and distance and distance <= (talks and TALK_ARRIVE or ARRIVE)
    local talking = talks and igc.active(stop.level)
    local arrived = run.arrived or edge or blocked or reached or talking
    if arrived and not run.arrived then
        run.arrived = run.elapsed
        log("autotest: %s after %.1f s, no more walking for the rest of the stop",
            edge and "stopped at the edge of a drop" or
            talking and not (blocked or reached) and ("in conversation with " .. stop.note) or
            ((blocked and "up against " or "reached ") .. stop.note), run.elapsed)
    end
    input.hold((arrived or pause) and NO_AXES or steerAt(run, pc, phase, r, distance, chase) or phase.axes)
    -- lockedFor: how long he has been told to walk without moving.
    local walking = not arrived and phase.axes and (phase.axes.leftY or phase.axes.leftX)
    if walking and (r.speed or 0) < drive.LOCKED_SPEED then
        run.lockedFor = (run.lockedFor or 0) + r.dt
    elseif walking then
        run.lockedFor = 0
        run.everMoved = true
    end
    local wanted = {}
    for _, button in ipairs(phase.hold or {}) do wanted[button] = true end
    local tap = phase.tap
    if tap then
        wanted[tap.button] = (into % tap.period) < (tap.width or tap.period / 2)
    end
    for button in pairs(input.BUTTONS) do
        if wanted[button] then input.press(button) else input.release(button) end
    end
    input.apply(pawn, pc)
end

-- Walks at the target with every button up. False at a drop or without a target.
local WALK = { axes = { leftY = 1 } }
function drive.walkAt(run, pawn, pc, r)
    local distance = drive.targetDistance(run, r)
    if not distance or atEdge(pawn, r) then return false end
    input.hold(steerAt(run, pc, WALK, r, distance) or WALK.axes)
    for name in pairs(input.BUTTONS) do input.release(name) end
    input.apply(pawn, pc)
    return true
end

function drive.forward(pawn, pc)
    input.hold(FORWARD)
    for name in pairs(input.BUTTONS) do input.release(name) end
    input.apply(pawn, pc)
end

return drive
