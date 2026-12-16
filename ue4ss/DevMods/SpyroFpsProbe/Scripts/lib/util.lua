local log = require("lib.log")

local util = {}

util.MOVE_MODE_NAMES = { [0] = "None", "Walking", "NavWalking", "Falling", "Swimming", "Flying", "Custom" }

-- FindAllOf walks the object array: look only this often after a class loads or the pawn changes.
util.NEW_OBJECT_LOOKUPS = 15
util.LOOKUP_INTERVAL = 1.0

function util.isGrounded(mode)
    return mode == 1 or mode == 2 or mode == 4
end

-- PowerShell 5.1 writes a byte order mark; every trigger-file reader needs this.
function util.stripBom(text)
    if not text then return text end
    return (text:gsub("^\239\187\191", ""))
end

function util.num(v)
    return type(v) == "number" and v or 0 / 0
end

function util.csvValue(v)
    return v == nil and "" or tostring(v)
end

-- a - b in degrees, wrapped to [-180, 180).
function util.angleDiff(a, b)
    return (a - b + 180) % 360 - 180
end

function util.sign(v)
    return v < 0 and -1 or 1
end

function util.vecDist(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz), math.sqrt(dx * dx + dy * dy)
end

-- UE4SS returns FString and FName as objects, not Lua strings; tostring() gives "FString: <address>".
function util.asString(v)
    if type(v) == "string" then return v end
    if v == nil then return nil end
    local ok, s = pcall(function() return v:ToString() end)
    return (ok and type(s) == "string") and s or nil
end

function util.describeOut(t)
    local parts = {}
    for k, v in pairs(t) do
        local x = type(v) ~= "number" and (pcall(function() return v.X end) and v.X) or nil
        table.insert(parts, string.format("%s=%s%s", tostring(k), tostring(v), x and string.format(" (X %s)", tostring(x)) or ""))
    end
    return "{" .. table.concat(parts, ", ") .. "}"
end

-- UE4SS may put it under the parameter name in any of the passed tables, or X/Y/Z straight into its own.
function util.outVector(tables, own, key)
    for _, t in ipairs(tables) do
        local v = t[key]
        if v ~= nil and type(v.X) == "number" then return v end
    end
    if type(own.X) == "number" then return own end
    return nil
end

local optional = {} -- per call name: true once it has worked, false if its first call failed

-- Returns nil on failure; a call that has never worked is logged once and not tried again.
function util.tryCall(name, fn)
    local known = optional[name]
    if known == false then return nil end
    local ok, value = pcall(fn)
    if ok then
        optional[name] = true
        return value
    end
    if known == nil then
        optional[name] = false
        log("%s unavailable: %s", name, tostring(value))
    end
    return nil
end

-- True when a FindAllOf lookup for `s` (a table with lookups/nextLookup) should run now.
function util.lookupDue(s, time)
    if s.lookups <= 0 or time < s.nextLookup then return false end
    s.lookups, s.nextLookup = s.lookups - 1, time + util.LOOKUP_INTERVAL
    return true
end

function util.newStats(r)
    return { startTime = r.time, startX = r.x, startY = r.y, startZ = r.z, frames = 0, dtSum = 0, dtMin = math.huge, dtMax = 0 }
end

function util.addFrame(s, r)
    s.frames = s.frames + 1
    s.dtSum = s.dtSum + r.dt
    s.dtMin = math.min(s.dtMin, r.dt)
    s.dtMax = math.max(s.dtMax, r.dt)
end

function util.avgFps(s)
    return s.dtSum > 0 and s.frames / s.dtSum or 0 / 0
end

-- Every reused struct out-param goes through this before each call, or UE4SS logs an error per weak pointer in it.
function util.clearHit(hit)
    for k in next, hit do hit[k] = nil end
    return hit
end

return util
