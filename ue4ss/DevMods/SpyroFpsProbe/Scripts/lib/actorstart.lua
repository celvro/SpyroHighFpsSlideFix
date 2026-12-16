-- Puts a level's characters back where a take's recording had them: docs/probe.md ("What a reload resets").
-- The trace's "# actor" list says who was there and who was dead; each one's first row says where it stood.
local log = require("lib.log")
local paths = require("lib.paths")

local actorstart = {}

local function alive(object)
    if object == nil then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    return ok and valid == true
end

-- { names, dead, first (rows by name), count, dt }, or nil without a trace. `at`: rows from that second on (replay from=).
function actorstart.read(takeId, at)
    local path = string.format("%s\\replay_%s_ref_actors.csv", paths.modDir, takeId)
    local file = io.open(path, "r")
    if not file then return nil end
    local names, dead, count, first, found = {}, {}, 0, {}, 0
    local t0, dt = nil, nil
    for line in file:lines() do
        if line:sub(1, 8) == "# actor," then
            local name, class, state = line:match("^# actor,([^,]*),([^,]*),?([^,]*)")
            if name then
                names[name], count = class, count + 1
                if state == "dead" then dead[name] = true end
            end
        elseif line:sub(1, 2) ~= "t," then
            local t, name, x, y, z, vx, vy, vz, mode, yaw =
                line:match("^([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),([^,]*),?([^,]*)")
            t = tonumber(t)
            if at and t and t < at - 1e-6 then name = nil; t = nil end -- a frame before the trimmed start
            if t then
                t0 = t0 or t
                if t ~= t0 and not dt then dt = t - t0 end
            end
            if name and names[name] and not first[name] then
                first[name] = { x = tonumber(x), y = tonumber(y), z = tonumber(z), vx = tonumber(vx), vy = tonumber(vy),
                                vz = tonumber(vz), mode = tonumber(mode), yaw = tonumber(yaw) }
                found = found + 1
            end
            if found >= count and dt then break end
        end
    end
    file:close()
    if count == 0 then return nil end
    return { names = names, dead = dead, first = first, count = count, dt = dt or 0 }
end

local function characters(pawn)
    local skip = nil
    pcall(function() skip = pawn:GetAddress() end)
    local list = {}
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        local ok, name = pcall(function()
            if not actor:IsValid() or actor:GetAddress() == skip then return nil end
            local n = actor:GetFName():ToString()
            if n:match("^Default__") then return nil end
            return n
        end)
        if ok and name then list[#list + 1] = { actor = actor, name = name } end
    end
    return list
end

-- Destroys every character the recording did not have, or had dead. Returns the names.
function actorstart.removeAbsent(start, pawn)
    local removed = {}
    for _, c in ipairs(characters(pawn)) do
        if (not start.names[c.name] or (start.dead and start.dead[c.name])) and alive(c.actor) then
            if pcall(function() c.actor:K2_DestroyActor() end) then removed[#removed + 1] = c.name end
        end
    end
    return removed
end

-- Teleports every character the recording had to its first row. `origin` is the level origin ({ x, y }).
-- Returns placed (count), missing (names the recording had and the level does not).
function actorstart.place(start, origin, pawn)
    local placed, seen = 0, {}
    for _, c in ipairs(characters(pawn)) do
        local row = not (start.dead and start.dead[c.name]) and start.first[c.name] or nil
        if row and alive(c.actor) then
            seen[c.name] = true
            local ok = pcall(function()
                local actor = c.actor
                local rot = actor:K2_GetActorRotation()
                local yaw = row.yaw or rot.Yaw
                -- The first row is where it was at the END of the recording's first frame: one recorded frame back.
                local back = start.dt or 0
                local x = row.x - (row.vx or 0) * back
                local y = row.y - (row.vy or 0) * back
                local z = row.z - (row.vz or 0) * back
                actor:K2_SetActorLocationAndRotation({ X = x + origin.x, Y = y + origin.y, Z = z },
                    { Pitch = rot.Pitch, Yaw = yaw, Roll = rot.Roll }, false, {}, true)
                local cmc = actor.CharacterMovement
                if cmc and cmc:IsValid() then cmc.Velocity = { X = row.vx or 0, Y = row.vy or 0, Z = row.vz or 0 } end
            end)
            if ok then placed = placed + 1 end
        end
    end
    local missing = {}
    for name in pairs(start.first) do
        if not seen[name] and not (start.dead and start.dead[name]) then missing[#missing + 1] = name end
    end
    table.sort(missing)
    return placed, missing
end

function actorstart.removeAndLog(start, pawn, level)
    if not start then return end
    local ok, removed = pcall(actorstart.removeAbsent, start, pawn)
    if not ok then
        log("replay: start state: removing the characters dead at the take's start failed: %s", tostring(removed))
        return
    end
    log("replay: start state: %d character(s) dead or absent at the take's start removed in %s%s", #removed, tostring(level),
        #removed > 0 and (": " .. table.concat(removed, ", ")) or "")
end

function actorstart.placeAndLog(start, origin, pawn)
    if not start then return end
    local ok, placed, missing = pcall(actorstart.place, start, origin, pawn)
    if not ok then
        log("replay: start state: placing the characters failed: %s", tostring(placed))
        return
    end
    log("replay: start state: %d of %d character(s) put where the recording started them%s", placed, start.count,
        #missing > 0 and ("; not in the level: " .. table.concat(missing, ", ")) or "")
end

return actorstart
