-- Push blocks (Bentley's Outpost): a blocked step stops the player dead at high FPS, so the engine's push lands on one
-- frame in several; keep the player at the block's speed, and make each push carry the time since the last one.

local config = require("config")
local log = require("lib.log")
local lookup = require("lib.lookup")
local util = require("lib.util")

local fix = { name = "Push block fix", enabled = config.FIX_PUSH_BLOCKS, failed = false }

local CLASSES = { "BP_LS324_Pushblock_C", "BP_LS329_X_Pushblock_C", "BP_LS329_Y_Pushblock_C" }
local SEARCH_FRAMES = 60 -- frames between searches once a block class has loaded
local NEAR = 250         -- units: blocks further than this from the player are left alone
local CONTACT = 1        -- units past the closest the player has come to a block that still count as touching
local FORGET = 2         -- units per second the closest distance relaxes, so an old, closer reading doesn't stick
local MOVING = 1         -- the engine pushes with a force above this block speed and an impulse below it
local MAX_OWED = 2 * util.REFERENCE_DT -- longest stretch of push time one push may carry
local HIT = 0.5          -- block speed gained over its damped speed that shows a push landed (units/s)

local searches = {}
for _, class in ipairs(CLASSES) do searches[class] = { retryIn = 0, lookups = 0 } end
local blocks = {}   -- { actor, body, axis = "X"|"Y", closest } per block
local restore = nil -- { cmc, factor } while the push force is scaled

-- Push force that makes a block pushed every frame of length dt settle at the speed it settles at when pushed every
-- 30 FPS frame: a damped body integrates the force, then keeps (1 - damping * dt) of its speed.
function fix.scaledForce(force, damping, dt)
    local keep30, keep = 1 - damping * util.REFERENCE_DT, 1 - damping * dt
    if keep30 <= 0 or keep <= 0 then return force end
    return force * keep30 / keep
end

-- Push time owed after a frame of dt: a push that landed last frame (the block sped up) paid what was owed.
function fix.owed(owed, dt, pushedLastFrame)
    if pushedLastFrame then owed = 0 end
    return math.min(owed + dt, MAX_OWED)
end

-- Speed the player keeps along the push axis: a blocked step at high FPS leaves almost none, where a 30 FPS step
-- follows the block (it moved a whole frame's way first).
function fix.followSpeed(playerSpeed, blockSpeed)
    if blockSpeed > 0 and playerSpeed < blockSpeed then return blockSpeed end
    return playerSpeed
end

local function search()
    for class, state in pairs(searches) do
        if state.lookups > 0 then
            if state.retryIn > 0 then
                state.retryIn = state.retryIn - 1
            else
                state.retryIn = SEARCH_FRAMES
                state.lookups = state.lookups - 1
                local found = FindAllOf(class)
                if found and #found > 0 then
                    state.lookups, state.seen = 0, true
                    for _, actor in ipairs(found) do
                        local body = actor.Cube_Physics
                        local bi = body and body:IsValid() and body.BodyInstance
                        local axis = bi and (bi.bLockXTranslation and not bi.bLockYTranslation and "Y"
                            or bi.bLockYTranslation and not bi.bLockXTranslation and "X") or nil
                        if axis then blocks[#blocks + 1] = { actor = actor, body = body, axis = axis, closest = math.huge } end
                    end
                    log("%s: %d push blocks found (%s)", fix.name, #found, class)
                end
            end
        end
    end
end

local function unscale()
    if restore and restore.cmc:IsValid() then restore.cmc.PushForceFactor = restore.factor end
    restore = nil
end

-- The block the player is pushing this frame: touching it, walking at it along its free axis.
local function pushed(pawn, cmc, dt)
    local at = pawn:K2_GetActorLocation()
    local accel = cmc.Acceleration
    local best, bestSign, bestSpeed, bestDistance = nil, nil, nil, math.huge
    for i = #blocks, 1, -1 do
        local b = blocks[i]
        if not (b.actor:IsValid() and b.body:IsValid()) then
            table.remove(blocks, i)
        else
            local where = b.actor:K2_GetActorLocation()
            local other = b.axis == "Y" and "X" or "Y"
            local along, across = where[b.axis] - at[b.axis], math.abs(where[other] - at[other])
            local distance = math.abs(along)
            if distance < NEAR and across < distance then
                b.closest = math.min(distance, b.closest + FORGET * dt)
                local sign = along > 0 and 1 or -1
                local v = b.actor:GetVelocity()
                local blockSpeed = v[b.axis] * sign
                if distance < bestDistance and accel[b.axis] * sign > 0
                    and distance <= b.closest + CONTACT + math.max(blockSpeed, 0) * util.REFERENCE_DT then
                    best, bestSign, bestSpeed, bestDistance = b, sign, blockSpeed, distance
                end
            end
        end
    end
    for _, b in ipairs(blocks) do
        if b ~= best then b.owed, b.lastSpeed = 0, nil end
    end
    return best, bestSign, bestSpeed
end

function fix.update(ctx)
    search()
    if #blocks == 0 then return unscale() end
    local cmc = ctx.cmc
    if ctx.mode ~= 1 or not util.aboveReferenceFps(ctx.dt) or not cmc.bEnablePhysicsInteraction then return unscale() end
    local b, sign, blockSpeed = pushed(ctx.pawn, cmc, ctx.dt)
    if not b then return unscale() end

    local vel = ctx.vel
    local mine = vel[b.axis] * sign
    local keep = fix.followSpeed(mine, blockSpeed)
    if keep ~= mine then
        local v = { X = vel.X, Y = vel.Y, Z = vel.Z }
        v[b.axis] = keep * sign
        cmc.Velocity = v
    end

    local damping = b.body.BodyInstance.LinearDamping
    if blockSpeed >= MOVING and type(damping) == "number" and damping > 0 then
        local landed = b.lastSpeed and blockSpeed > b.lastSpeed * (1 - damping * b.lastDt) + HIT
        b.owed = fix.owed(b.owed or 0, ctx.dt, landed)
        b.lastSpeed, b.lastDt = blockSpeed, ctx.dt
        if not restore then restore = { cmc = cmc, factor = cmc.PushForceFactor } end
        cmc.PushForceFactor = fix.scaledForce(restore.factor, damping, ctx.dt) * b.owed / ctx.dt
    else
        b.owed, b.lastSpeed = 0, nil
        unscale()
    end
end

-- A new pawn (a level load or a character switch): find the blocks again.
function fix.reset()
    unscale()
    blocks = {}
    for _, state in pairs(searches) do
        if state.seen then state.lookups, state.retryIn = 1, SEARCH_FRAMES end
    end
end

function fix.disable()
    unscale()
    blocks = {}
end

if fix.enabled then
    for class, state in pairs(searches) do lookup.watch("/Script/Engine.BlueprintGeneratedClass", class, state) end
end

return fix
