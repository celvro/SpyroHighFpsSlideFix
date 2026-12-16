-- Usage: lua tools\tests\game\npcwalk_speeds.lua <label>=<actors.csv> [<label>=<actors.csv> ...]
--   Per class and run, over walking frames (modes 1 and 2): starts from rest with the median time to 90% of the move's top
--   speed and the distance in its first 0.5 s, the time spent walking, distance / time, and the 99th percentile speed.
local STILL, MOVING = 1, 5
local function load(path)
    local actors = {}
    for line in io.lines(path) do
        local name, class = line:match("^# actor,([^,]*),([^,]*)")
        if name then
            actors[name] = { class = class, rows = {} }
        elseif line:sub(1, 2) ~= "t," and line:sub(1, 1) ~= "#" then
            local t, n, x, y, _, vx, vy, _, mode = line:match("^([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*)")
            local a = actors[n]
            if a then
                vx, vy = tonumber(vx) or 0, tonumber(vy) or 0
                a.rows[#a.rows + 1] = { t = tonumber(t), x = tonumber(x), y = tonumber(y), s = math.sqrt(vx * vx + vy * vy),
                    walking = mode == "1" or mode == "2" }
            end
        end
    end
    return actors
end

local function rank(list, share)
    if #list == 0 then return nil end
    table.sort(list)
    return list[math.max(1, math.ceil(#list * share))]
end

local function startOf(rows, i, out)
    local from, top, stop = rows[i - 1], 0, i
    for k = i, #rows do
        if rows[k].t > from.t + 2 or not rows[k].walking then break end
        top, stop = math.max(top, rows[k].s), k
    end
    if top < 20 then return end
    for k = i, stop do
        if rows[k].s >= 0.9 * top then out.t90[#out.t90 + 1] = rows[k].t - from.t break end
    end
    for k = i, stop do
        if rows[k].t >= from.t + 0.5 then
            out.d05[#out.d05 + 1] = math.sqrt((rows[k].x - from.x) ^ 2 + (rows[k].y - from.y) ^ 2)
            break
        end
    end
end

local function measure(actors)
    local classes, frames, length = {}, 0, 1
    for _, a in pairs(actors) do
        local c = classes[a.class] or { t90 = {}, d05 = {}, speeds = {}, time = 0, dist = 0 }
        classes[a.class] = c
        local rows, stillFrom = a.rows, nil
        if #rows > frames then frames, length = #rows, rows[#rows].t - rows[1].t end
        for i = 2, #rows do
            local p, r = rows[i - 1], rows[i]
            if p.s < STILL then stillFrom = stillFrom or p.t else stillFrom = nil end
            if r.walking and p.walking then
                if r.s >= STILL and stillFrom and p.t - stillFrom >= 0.1 then startOf(rows, i, c) end
                if r.s > MOVING then
                    c.time = c.time + r.t - p.t
                    c.dist = c.dist + math.sqrt((r.x - p.x) ^ 2 + (r.y - p.y) ^ 2)
                    c.speeds[#c.speeds + 1] = r.s
                end
            end
        end
    end
    return classes, frames / length
end

local runs, names = {}, {}
for _, a in ipairs(arg) do
    local label, path = a:match("^([^=]+)=(.+)$")
    local classes, fps = measure(load(path))
    runs[#runs + 1] = { label = label, classes = classes, fps = fps }
    for class, c in pairs(classes) do if c.time > 0.3 then names[class] = true end end
end
local order = {}
for class in pairs(names) do order[#order + 1] = class end
table.sort(order)
local function num(v, f) return v and string.format(f, v) or "-" end
print(string.format("%-34s %-12s %5s %6s %7s %6s %8s %8s %7s", "class", "run", "fps", "starts", "t90", "d0.5", "walked s", "units/s", "p99"))
for _, class in ipairs(order) do
    for _, r in ipairs(runs) do
        local c = r.classes[class]
        if c then
            print(string.format("%-34s %-12s %5.0f %6d %7s %6s %8.1f %8s %7s", class, r.label, r.fps, #c.t90, num(rank(c.t90, 0.5), "%.3f"),
                num(rank(c.d05, 0.5), "%.1f"), c.time, num(c.time > 0 and c.dist / c.time or nil, "%.1f"), num(rank(c.speeds, 0.99), "%.1f")))
        end
    end
end
