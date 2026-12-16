-- A probe sandbox with its own clock, files, object array and log. Objects can be freed; touching one afterwards is noted.
local P = {}

local hidden = setmetatable({}, { __mode = "k" })
local nextAddress = 5000

local function text(s) return { ToString = function() return s end } end

function P.free(o) hidden[o].alive = false end
function P.fields(o) return hidden[o].fields end

function P.setup(w)
    w.now, w.logs, w.files, w.actors, w.walks, w.touched = 100, {}, {}, {}, 0, {}
    w.classes, w.supers, w.classAddress = {}, {}, {}
    w.env.print = function(s) w.logs[#w.logs + 1] = s end
    w.env.os = setmetatable({
        clock = function() return w.now end,
        time = function() return math.floor(w.now) end,
        remove = function(path) w.files[path] = nil return true end,
        rename = function(from, to) w.files[from], w.files[to] = nil, w.files[from] return w.files[to] ~= nil end,
    }, { __index = os })
    w.env.io = { open = function(path, how) return P.open(w, path, how) end }
    w.env.FName = function(s) return s end
    w.env.FindAllOf = function(class)
        w.walks = w.walks + 1
        return w.actors[class]
    end
    w.statics = {}
    w.stubs.UEHelpers = {
        GetGameplayStatics = function() return w.statics end,
        GetPlayerController = function() return w.pc end,
    }
    return w
end

function P.open(w, path, how)
    local reading = (how or "r"):sub(1, 1) == "r"
    if reading and not w.files[path] then return nil, "no such file" end
    if not reading then w.files[path] = "" end
    local at, file = 1, {}
    function file:write(...)
        for _, s in ipairs({ ... }) do w.files[path] = w.files[path] .. s end
        return self
    end
    function file:read(what)
        local all = w.files[path]
        if what == "a" then return all end
        if at > #all then return nil end
        local line, stop = all:match("([^\n]*)()", at)
        at = stop + 1
        return line
    end
    function file:lines() return function() return self:read("l") end end
    function file:close() return true end
    function file:flush() return true end
    return file
end

function P.class(w, name)
    if not w.classes[name] then
        nextAddress = nextAddress + 1
        w.classes[name] = P.object(w, "BlueprintGeneratedClass", {
            GetAddress = function() return w.classAddress[name] or nextAddress end,
            GetFName = function() return text(name) end,
            GetSuperStruct = function() return w.supers[name] and P.class(w, w.supers[name]) or nil end,
        })
        local address = nextAddress
        P.fields(w.classes[name]).GetAddress = function() return w.classAddress[name] or address end
    end
    return w.classes[name]
end

-- A live object of `class`, reading `fields`; a write goes into them (a vector is copied). It is not in the object array until P.add.
function P.object(w, class, fields, name)
    nextAddress = nextAddress + 1
    local o, address = {}, nextAddress
    local self = { alive = true, fields = fields or {} }
    local base = {
        GetAddress = function() return address end,
        GetFName = function() return text(name or class) end,
        GetFullName = function() return class .. " /Game/" .. (name or class) end,
        GetClass = function() return P.class(w, class) end,
    }
    hidden[o] = self
    return setmetatable(o, {
        __index = function(_, k)
            if k == "IsValid" then return function() return self.alive end end
            if not self.alive then w.touched[#w.touched + 1] = (name or class) .. "." .. tostring(k) end
            local v = self.fields[k]
            if v == nil then v = base[k] end
            return v
        end,
        __newindex = function(_, k, v)
            if not self.alive then w.touched[#w.touched + 1] = (name or class) .. "." .. tostring(k) end
            local struct = type(v) == "table" and rawget(v, "X")
            self.fields[k] = struct and { X = v.X, Y = v.Y, Z = v.Z, W = v.W } or v
        end,
    })
end

function P.add(w, key, o)
    w.actors[key] = w.actors[key] or {}
    table.insert(w.actors[key], o)
    return o
end

function P.untouched(w) assert(#w.touched == 0, "touched a freed object: " .. table.concat(w.touched, ", ")) end

function P.logged(w, pattern)
    for _, line in ipairs(w.logs) do if line:find(pattern) then return line end end
    return nil
end

P.HIGH = function(r) return r:int(30, 500) end
return P
