-- Writes the synthetic walk-off take tools\takes\replay_LS102_20261213_130000_inputs.csv
-- (lua tools\tests\game\walkoff_take.lua). Camera held at pitch -9, yaw 45 throughout.
--
-- Each segment first walks 1 s on a plain key (W or S, alternating so he ends near where he started):
-- a single key's walk ends facing exactly along it (yaw 45 or -135), so every walk-off starts from a
-- known facing whatever the earlier ones did. Then a 1 s rest, the walk-off itself for 0.6 s, and a
-- 1 s rest. Printed: the walk-off start times, for tools\tests\game\walkoff_turn.ps1 and the
-- regression entry.

local DT = 1 / 30
local START = "# v1|level=LS102|cap=30|origin=-300000.0,-300000.0|start=-1829.406,2043.250,330.815|rot=0.000,45.000,0.000|ctrl=-9.000,45.000"
local HEADER = "t,lx,ly,rx,ry,tl,tr,jump,charge,flame,shoulderL,shoulderR,triggerL,triggerR,rlx,rly,cpitch,cyaw"

-- { reset key Y, walk-off X, walk-off Y, label }
local SEGMENTS = {
    { 1, -0.048, 0.895, "analog -0.048,0.895" },  -- small turn left
    { -1, 0, 1, "key W (reversal)" },             -- 180 deg
    { 1, 0.5, 0.75, "analog 0.5,0.75" },
    { -1, -0.5, 0.75, "analog -0.5,0.75" },       -- 146 deg
    { 1, 1, 1, "key W+D" },                       -- 45 deg
    { -1, -1, -1, "key S+A" },                    -- 45 deg
    { 1, 0.9, 0.3, "analog 0.9,0.3" },            -- 72 deg
    { -1, -0.9, -0.3, "analog -0.9,-0.3" },       -- 72 deg
    { 1, 0, -1, "key S (reversal)" },             -- 180 deg
    { -1, 1, 0, "key D" },                        -- 90 deg
}

local rows = {}
local t = 0
local function hold(x, y, seconds)
    local n = math.floor(seconds / DT + 0.5)
    for _ = 1, n do
        rows[#rows + 1] = string.format("%.5f,%s,%s,0,0,0,0,0,0,0,0,0,0,0,0,0,-9.00000,45.00000", t, x, y)
        t = t + DT
    end
end

local starts = {}
hold(0, 0, 1.0)
for _, seg in ipairs(SEGMENTS) do
    hold(0, seg[1], 1.0)
    hold(0, 0, 1.0)
    starts[#starts + 1] = string.format("%.1f", t)
    hold(seg[2], seg[3], 0.6)
    hold(0, 0, 1.0)
end

local path = arg[1] or "tools/takes/replay_LS102_20261213_130000_inputs.csv"
local f = assert(io.open(path, "wb"))
f:write(START, "\r\n", HEADER, "\r\n", table.concat(rows, "\r\n"), "\r\n")
f:close()
print(#rows .. " rows, " .. string.format("%.1f", t) .. " s")
print("starts: " .. table.concat(starts, ", "))
local labels = {}
for i, seg in ipairs(SEGMENTS) do labels[i] = "'" .. seg[4] .. "'" end
print("labels: " .. table.concat(labels, ", "))
