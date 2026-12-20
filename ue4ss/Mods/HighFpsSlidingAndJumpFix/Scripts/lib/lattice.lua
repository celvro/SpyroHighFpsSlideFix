-- Far from the origin every move is cut to the float32 grid, the same way each frame, so ground covered drifts from
-- velocity times time by heading: carry what rounding lost and give it back in whole grid steps (docs/findings/jump-glide.md).
local movement = require("lib.movement")
local util = require("lib.util")

local lattice = {}

local OFFSET = { X = 0, Y = 0, Z = 0 }
local SWEEP_HIT = {}

-- A carry: the last location and the error carried on each axis.
function lattice.new() return { x = nil, y = nil, ex = 0, ey = 0 } end

function lattice.reset(s) s.x = nil end

-- Whole lattice steps of `err` once it reaches half a step, else 0.
local function wholeSteps(err, spacing)
    if math.abs(err) < spacing * 0.5 then return 0 end
    return math.floor(err / spacing + 0.5) * spacing
end

-- Once per frame while it applies, with the velocity this frame's move used and any ground to add (lx, ly);
-- grid false adds only that. True the frame it moved the pawn. A frame off by more than a step starts again.
function lattice.carry(s, pawn, vx, vy, dt, lx, ly, grid)
    lx, ly = lx or 0, ly or 0
    local loc = pawn:K2_GetActorLocation()
    local x, y = loc.X, loc.Y
    if s.x == nil then
        s.x, s.y, s.ex, s.ey = x, y, lx, ly
        return false
    end
    local sx, sy = movement.floatSpacing(x), movement.floatSpacing(y)
    local rx, ry = vx * dt - (x - s.x), vy * dt - (y - s.y)
    if math.abs(rx) > sx * 1.01 or math.abs(ry) > sy * 1.01 then
        s.x, s.y, s.ex, s.ey = x, y, lx, ly
        return false
    end
    if grid == false then rx, ry = 0, 0 end
    local ex, ey = s.ex + rx + lx, s.ey + ry + ly
    local ox, oy = wholeSteps(ex, sx), wholeSteps(ey, sy)
    if ox == 0 and oy == 0 then
        s.x, s.y, s.ex, s.ey = x, y, ex, ey
        return false
    end
    OFFSET.X, OFFSET.Y = ox, oy
    pawn:K2_AddActorWorldOffset(OFFSET, true, util.clearHit(SWEEP_HIT), false)
    local moved = pawn:K2_GetActorLocation()
    local mx, my = moved.X - x, moved.Y - y
    -- A blocked sweep moves less than asked: drop the carried error rather than push into the wall.
    if math.abs(mx - ox) > sx * 0.5 or math.abs(my - oy) > sy * 0.5 then
        s.x, s.y, s.ex, s.ey = moved.X, moved.Y, 0, 0
        return true
    end
    s.x, s.y, s.ex, s.ey = moved.X, moved.Y, ex - mx, ey - my
    return true
end

return lattice
