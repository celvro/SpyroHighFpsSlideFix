-- Bentley's push blocks: docs/findings/bentley-push.md
local H = require("harness")
local M = require("engine_model")
local PUSH = "mod:fixes/pushblock.lua"

local MASS, FORCE = 584, 750000

-- A damped block pushed for `seconds`; push(frame) says whether the player's push lands that frame. Mean speed over the
-- last half, with the fix's force (or the engine's own, unfixed).
local function pushedBlock(fix, fps, damping, seconds, push, fixed)
    local dt, v, owed, landed, sum, n = 1 / fps, 2, 0, false, 0, 0
    local frames = math.floor(seconds * fps)
    for frame = 1, frames do
        local force = FORCE
        if fixed then
            owed = fix.owed(owed, dt, landed)
            force = fix.scaledForce(FORCE, damping, dt) * owed / dt
        end
        landed = push(frame)
        if landed then v = v + force * dt / MASS end
        v = v * (1 - damping * dt)
        if frame > frames / 2 then sum, n = sum + v, n + 1 end
    end
    return sum / n
end

H.property {
    name = "a push block moves as fast as at 30 FPS when the player reaches it only every few frames",
    world = "mod",
    gen = function(r) return { fps = r:int(60, 500), every = r:int(1, 10), damping = r:float(3, 12) } end,
    check = function(w, c)
        if c.every / c.fps > 2 / 30 then return end -- one push carries at most two 30 FPS frames
        M.mod(w)
        local fix = w.require("fixes.pushblock")
        local reference = pushedBlock(fix, 30, c.damping, 4, function() return true end, false)
        local fixed = pushedBlock(fix, c.fps, c.damping, 4, function(frame) return frame % c.every == 0 end, true)
        H.near(fixed, reference, 0.04 * reference, "block speed")
    end,
    breaks = {
        { file = PUSH, old = "if pushedLastFrame then owed = 0 end", new = "" },
        { file = PUSH, old = "return force * keep30 / keep", new = "return force" },
        { file = PUSH, old = "return math.min(owed + dt, MAX_OWED)", new = "return dt" },
    },
}

H.property {
    name = "a player pushing a block keeps at least the block's speed, and is never slowed by it",
    world = "mod",
    gen = function(r) return { mine = r:float(-50, 200), block = r:float(-50, 200) } end,
    check = function(w, c)
        M.mod(w)
        local fix = w.require("fixes.pushblock")
        local kept = fix.followSpeed(c.mine, c.block)
        assert(kept >= c.mine, "slowed the player down")
        if c.block > 0 then assert(kept >= c.block, "fell behind the block") end
        if c.block <= 0 or c.mine >= c.block then assert(kept == c.mine, "changed a player who wasn't behind") end
    end,
    breaks = {
        { file = PUSH, old = "if blockSpeed > 0 and playerSpeed < blockSpeed then return blockSpeed end", new = "" },
    },
}
