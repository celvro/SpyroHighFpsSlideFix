-- Usage: lua tools\tests\game\walkoff_reverse_take.lua writes the take walkoff_reverse.ps1 replays: keyboard reversals of 180 deg.
--   A group: a side key, a key 90 deg from it (he settles on it exactly), its opposite, and back again.

local DT = 1 / 30
local START = "# v1|level=LS102|cap=30|origin=-300000.0,-300000.0|start=-1829.406,2043.250,330.815|rot=0.000,45.000,0.000|ctrl=-9.000,45.000"
local HEADER = "t,lx,ly,rx,ry,tl,tr,jump,charge,flame,shoulderL,shoulderR,triggerL,triggerR,rlx,rly,cpitch,cyaw"
local REST = 0.4
local W, A, S, D = { 0, 1 }, { -1, 0 }, { 0, -1 }, { 1, 0 }

-- { camera yaw, hold seconds, keys }
local GROUPS = {
    { 45, 0.6, D, W, S, W }, { 45, 0.6, A, S, W, S },
    { 12.3, 0.6, D, S, W, S }, { 12.3, 0.6, A, W, S, W },
    { -77.7, 0.7, W, D, A, D }, { -77.7, 0.7, S, A, D, A },
    { 130.1, 0.6, W, A, D, A }, { 130.1, 0.6, S, D, A, D },
    { 45, 0.9, D, W, S, W },
}

local rows, t = {}, 0
local function hold(key, seconds, camera)
    for _ = 1, math.floor(seconds / DT + 0.5) do
        rows[#rows + 1] = string.format("%.5f,%s,%s,0,0,0,0,0,0,0,0,0,0,0,%s,%s,-9.00000,%.5f", t, key[1], key[2], key[1], key[2], camera)
        t = t + DT
    end
end

hold({ 0, 0 }, 1, 45)
for _, g in ipairs(GROUPS) do
    for i = 3, #g do
        hold(g[i], g[2], g[1])
        hold({ 0, 0 }, REST, g[1])
    end
    hold({ 0, 0 }, 0.1, g[1])
end

local path = arg[1] or "tools/takes/replay_LS102_20261216_030000_inputs.csv"
local f = assert(io.open(path, "wb"))
f:write(START, "\r\n", HEADER, "\r\n", table.concat(rows, "\r\n"), "\r\n")
f:close()
print(string.format("%d rows, %.1f s", #rows, t))