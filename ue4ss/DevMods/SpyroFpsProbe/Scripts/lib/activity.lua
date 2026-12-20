-- Whether anything happens in the game, for the coordinator's idle check (docs/gametest.md): the player moving or
-- turning the camera, a level loading, or a tool calling busy(); activity.txt holds "<now> <last> <wait until> <what>".
local activity = {}

local MOVE = 2      -- units the player must move between checks
local TURN = 2      -- degrees the camera must turn
local CHECK = 0.1   -- seconds between reads of the player
local WRITE = 1     -- seconds between writes of the file

local now = os.time
local s = { last = now(), what = "probe loaded", waitUntil = 0, why = "", nextCheck = 0, nextWrite = 0 }
activity.state = s

local function angle(a, b)
    local d = (a - b) % 360
    return d > 180 and 360 - d or d
end

function activity.busy(what) s.last, s.what = now(), what end

-- What a tool is doing counts while it runs: a level loading, or a replay (whose take may stand still a long time).
function activity.sources(loading, replaying)
    if loading then activity.busy("loading a level") elseif replaying then activity.busy("a replay playing") end
end

function activity.wait(seconds, why)
    s.waitUntil = math.max(s.waitUntil, now() + seconds)
    s.why = why or "a test asked to wait"
end

-- loc and yaw: the player's position and camera heading this frame (nil while there is none).
function activity.observe(loc, yaw, clock)
    if clock < s.nextCheck then return end
    s.nextCheck = clock + CHECK
    if not loc then return end
    local p = s.at
    if not p then s.at, s.yaw = { x = loc.x, y = loc.y, z = loc.z }, yaw return end
    local dx, dy, dz = loc.x - p.x, loc.y - p.y, loc.z - p.z
    if dx * dx + dy * dy + dz * dz >= MOVE * MOVE then
        p.x, p.y, p.z = loc.x, loc.y, loc.z
        activity.busy("player moved")
    end
    if yaw and s.yaw and angle(yaw, s.yaw) >= TURN then activity.busy("camera turned") end
    if yaw then s.yaw = yaw end
end

function activity.line(t)
    local what = s.what
    if s.waitUntil > t then what = what .. "; waiting: " .. s.why end
    return string.format("%d %d %d %s\n", t, s.last, s.waitUntil, (what:gsub("[\r\n]", " ")))
end

function activity.write(path, clock)
    if clock < s.nextWrite then return end
    s.nextWrite = clock + WRITE
    local f = io.open(path .. ".tmp", "wb")
    if not f then return end
    f:write(activity.line(now()))
    f:close()
    os.remove(path)
    os.rename(path .. ".tmp", path)
end

return activity
