-- Loaded by tools/tests/game/aistates.ps1 through the probe's eval (dofile): what the AI of one character
-- class exposes for its state machine. Lists, for the first living character of AISTATES_CLASS:
--   * the FalconEnemy component's properties and its functions with "State" in the name (with their params),
--   * every FalconEnemyStateComponent the character owns: name, State.MovementMode, and which is current,
--   * the state component class's own properties.
-- Returns one string (lines joined by "\n").
local class = AISTATES_CLASS or "BP_CFS3339_DivingDuck_C"
local out = {}
local function add(fmt, ...) out[#out + 1] = string.format(fmt, ...) end
local function name(o) return o:GetFName():ToString() end
local function typeName(p) local ok, n = pcall(function() return p:GetClass():GetFName():ToString() end) return ok and n or "?" end

local actor
for _, a in ipairs(FindAllOf(class) or {}) do
    if a:IsValid() and not name(a):match("^Default__") then actor = a break end
end
if not actor then return "no " .. class end
add("actor %s", name(actor))

local fe = actor.FalconEnemy
add("FalconEnemy %s", fe:GetFullName())

local function walk(cls, fn)
    while cls and cls:IsValid() do
        fn(cls)
        cls = cls:GetSuperStruct()
    end
end

walk(fe:GetClass(), function(cls)
    add("-- class %s", name(cls))
    cls:ForEachProperty(function(p) add("  prop %s : %s", name(p), typeName(p)) end)
    cls:ForEachFunction(function(f)
        local n = name(f)
        if n:find("State") or n:find("Random") or n:find("Wander") then
            local ps = {}
            f:ForEachProperty(function(p) ps[#ps + 1] = name(p) .. ":" .. typeName(p) end)
            add("  func %s(%s)", n, table.concat(ps, ", "))
        end
    end)
end)

local cur = fe.CurrentState
local curAddr = (cur and cur:IsValid()) and cur:GetAddress() or 0
local first
for _, c in ipairs(FindAllOf("FalconEnemyStateComponent") or {}) do
    if c:IsValid() then
        local ok, owner = pcall(function() return c:GetOwner() end)
        if ok and owner and owner:IsValid() and owner:GetAddress() == actor:GetAddress() then
            first = first or c
            local okm, mode = pcall(function() return c.State.MovementMode end)
            add("state %s mode=%s%s", name(c), okm and tostring(mode) or "?", c:GetAddress() == curAddr and "  <- current" or "")
        end
    end
end
if first then
    walk(first:GetClass(), function(cls)
        add("-- state class %s", name(cls))
        cls:ForEachProperty(function(p) add("  prop %s : %s", name(p), typeName(p)) end)
        cls:ForEachFunction(function(f)
            local ps = {}
            f:ForEachProperty(function(p) ps[#ps + 1] = name(p) .. ":" .. typeName(p) end)
            add("  func %s(%s)", name(f), table.concat(ps, ", "))
        end)
    end)
end
return table.concat(out, "\n")
