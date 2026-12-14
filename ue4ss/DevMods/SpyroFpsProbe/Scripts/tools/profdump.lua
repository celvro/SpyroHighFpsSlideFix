-- Dumps for tools\tests\game\func_profile.ps1 (the game's own code, function by function), called through the
-- command channel: `eval return require('tools.profdump').names(path)` and `.census(path)`. One-shot, with the
-- game standing still: each walks every object or every actor, which takes a second or more.
--
--   names(path)   one line per UFunction ("F <address> <full name>") and per UClass ("C <address> <cdo address>
--                 <super class address> <full name>"), so the script can read each function's native thunk
--                 (UFunction::Func, 0xB0 in 4.19) and each class default object's vtable from the game's memory
--                 and name the code it samples. ForEachUObject, since FindAllOf skips classes and functions.
--   census(path)  what ticks in the level: one line per actor and per actor component, tab-separated:
--                 kind, class, owner's class, tick enabled, tick interval, then for skeletal meshes the
--                 update flag (MeshComponentUpdateFlag: 0 always tick pose and refresh bones, 1 always tick
--                 pose, 2 only montages when not rendered, 3 only when rendered), update rate optimizations (URO) and whether the owner was
--                 rendered in the last 0.2 s; for particle systems, active, rendered and the template.
--                 Returns counts as text.
local profdump = {}

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function fullName(obj) return try(function() return obj:GetFullName() end) or "?" end
local function className(obj) return try(function() return obj:GetClass():GetFName():ToString() end) or "?" end
local function addr(obj) return try(function() return obj:GetAddress() end) or 0 end
local function flag(v) if v == nil then return "?" elseif v == true then return "1" elseif v == false then return "0" else return tostring(v) end end

function profdump.names(path)
    local f = io.open(path, "w")
    if not f then return "could not write " .. tostring(path) end
    local functions, classes = 0, 0
    ForEachUObject(function(obj)
        local t = try(function() return obj:type() end)
        if t == "UFunction" then
            f:write(string.format("F\t%x\t%s\n", addr(obj), fullName(obj)))
            functions = functions + 1
        elseif t == "UClass" then
            local cdo = try(function() return obj:GetCDO() end)
            local super = try(function() return obj:GetSuperStruct() end)
            f:write(string.format("C\t%x\t%x\t%x\t%s\n", addr(obj), cdo and addr(cdo) or 0,
                (super and try(function() return super:IsValid() end)) and addr(super) or 0, fullName(obj)))
            classes = classes + 1
        end
    end)
    f:close()
    return string.format("%d functions, %d classes", functions, classes)
end

-- Tick state of an actor or a component: enabled (a UFunction both have) and the interval (a property of
-- their tick function struct).
local function tickState(obj, isActor)
    local enabled = try(function()
        if isActor then return obj:IsActorTickEnabled() end
        return obj:IsComponentTickEnabled()
    end)
    local interval = try(function()
        local tick = isActor and obj.PrimaryActorTick or obj.PrimaryComponentTick
        return tick.TickInterval
    end)
    return flag(enabled), interval and string.format("%.3f", interval) or "?"
end

function profdump.census(path)
    local f = io.open(path, "w")
    if not f then return "could not write " .. tostring(path) end
    local counts = { actor = 0, component = 0, skel = 0, particle = 0, actorTick = 0, compTick = 0 }
    for _, actor in ipairs(FindAllOf("Actor") or {}) do
        if try(function() return actor:IsValid() end) then
            local enabled, interval = tickState(actor, true)
            f:write(table.concat({ "actor", className(actor), "", enabled, interval }, "\t"), "\n")
            counts.actor = counts.actor + 1
            if enabled == "1" then counts.actorTick = counts.actorTick + 1 end
        end
    end
    -- Both native classes always exist, so these lookups hit (a miss would scan the whole object array).
    local skelClass = StaticFindObject("/Script/Engine.SkeletalMeshComponent")
    local particleClass = StaticFindObject("/Script/Engine.ParticleSystemComponent")
    for _, comp in ipairs(FindAllOf("ActorComponent") or {}) do
        if try(function() return comp:IsValid() end) then
            local cls = className(comp)
            local owner = try(function() return comp:GetOwner() end)
            local ownerClass = (owner and try(function() return owner:IsValid() end)) and className(owner) or ""
            local enabled, interval = tickState(comp, false)
            local extra = {}
            local isSkel = try(function() return comp:IsA(skelClass) end)
            local isParticle = (not isSkel) and try(function() return comp:IsA(particleClass) end)
            local rendered = (owner and ownerClass ~= "") and try(function() return owner:WasRecentlyRendered(0.2) end)
            local kind = "component"
            if isSkel then
                kind = "skel"
                counts.skel = counts.skel + 1
                extra = { flag(try(function() return comp.MeshComponentUpdateFlag end)),
                          flag(try(function() return comp.bEnableUpdateRateOptimizations end)), flag(rendered) }
            elseif isParticle then
                kind = "particle"
                counts.particle = counts.particle + 1
                local template = try(function() return comp.Template end)
                extra = { flag(try(function() return comp:IsActive() end)), flag(rendered),
                          (template and try(function() return template:IsValid() end)) and template:GetFName():ToString() or "" }
            end
            f:write(table.concat({ kind, cls, ownerClass, enabled, interval, table.unpack(extra) }, "\t"), "\n")
            counts.component = counts.component + 1
            if enabled == "1" then counts.compTick = counts.compTick + 1 end
        end
    end
    f:close()
    return string.format("%d actors (%d tick), %d components (%d tick), %d skeletal meshes, %d particle systems",
        counts.actor, counts.actorTick, counts.component, counts.compTick, counts.skel, counts.particle)
end

return profdump
