-- Finds and hooks Blueprints and assets that load with a level. A search that finds nothing hitches (~10 ms), so none polls.
local log = require("lib.log")
local profiler = require("profiler")

local lookup = {}

local RETRY_FRAMES = 60         -- frames between looks for a (not yet loaded) Blueprint or asset
local NEW_OBJECT_LOOKUPS = 10   -- lookups granted when the object we want is created
lookup.MAX_FAILURES = 200       -- failed RegisterHook calls before giving up on a level Blueprint

-- Spends one of state.lookups, at most every RETRY_FRAMES frames.
function lookup.find(state, path)
    if state.lookups <= 0 then return nil end
    if state.retryIn > 0 then
        state.retryIn = state.retryIn - 1
        return nil
    end
    state.retryIn = RETRY_FRAMES
    state.lookups = state.lookups - 1
    local object = StaticFindObject(path)
    if object and object:IsValid() then return object end
    return nil
end

-- For a Blueprint that stays loaded. `name` goes in the log.
function lookup.registerBlueprintHook(state, path, pre, post, name)
    if state.registered or state.failed then return end
    if not lookup.find(state, path) then return end
    local timed = profiler.wrapHook(name, pre)
    local ok, err = pcall(RegisterHook, path, timed, post == pre and timed or post)
    if ok then
        state.registered = true
        log("%s hook registered", name)
    else
        state.failed = true
        log("%s fix disabled: RegisterHook failed: %s", name, tostring(err))
    end
end

local registered = {} -- function path -> { [callback] = true }

-- UE4SS keeps a Blueprint hook by the function's path, so it outlives a level load; registering it again adds a second
-- callback. Throws when RegisterHook fails. Returns "registered", or "kept" when it already was.
function lookup.registerOnce(path, callback, post)
    local callbacks = registered[path] or {}
    if callbacks[callback] then return "kept" end
    RegisterHook(path, callback, post)
    callbacks[callback] = true
    registered[path] = callbacks
    return "registered"
end

-- For a Blueprint that loads with a level, whose function object changes each time. Returns "hooked" once per load, "failed" or nil.
function lookup.hookLevelFunction(target, callback, name)
    local fn = lookup.find(target, target.path)
    if not fn then return nil end
    local address = fn:GetAddress()
    if address == target.hooked then target.lookups = 0 return nil end
    target.lookups = math.max(target.lookups, 1)
    local ok, result = pcall(lookup.registerOnce, target.path, callback, callback)
    if ok then
        target.hooked, target.lookups, target.failures = address, 0, 0
        log("%s hook %s (%s)", name, result, target.class)
        return "hooked"
    end
    target.failures = (target.failures or 0) + 1
    if target.failures < lookup.MAX_FAILURES then return nil end
    log("%s disabled: RegisterHook failed: %s", name, tostring(result))
    return "failed"
end

local watched = {} -- class path -> { object name -> list of lookup states }

-- Grants `state` fresh lookups whenever an object called `name` of that class is created; several may watch one.
-- FindAllOf for a class lookup.watch saw created: one search every `every` frames while state.lookups lasts.
function lookup.findAll(state, class, every)
    if state.lookups <= 0 then return nil end
    if state.retryIn > 0 then
        state.retryIn = state.retryIn - 1
        return nil
    end
    state.retryIn, state.lookups = every, state.lookups - 1
    local found = FindAllOf(class)
    if found and #found > 0 then
        state.lookups = 0
        return found
    end
end

function lookup.watch(classPath, name, state)
    local names = watched[classPath]
    if not names then
        names = {}
        watched[classPath] = names
    end
    local states = names[name]
    if not states then
        states = {}
        names[name] = states
    end
    states[#states + 1] = state
end

local function objectName(object)
    return object:GetFName():ToString()
end

local function startLookups(states)
    if not states then return end
    for i = 1, #states do
        states[i].lookups = NEW_OBJECT_LOOKUPS
        states[i].retryIn = 0
    end
end

-- The callback only grants lookups: the object is still being built.
function lookup.start()
    for classPath, names in pairs(watched) do
        NotifyOnNewObject(classPath, function(object)
            -- A named function, not a closure: this runs for every object of a watched class.
            local ok, name = pcall(objectName, object)
            if ok then startLookups(names[name]) end
        end)
    end
end

return lookup
