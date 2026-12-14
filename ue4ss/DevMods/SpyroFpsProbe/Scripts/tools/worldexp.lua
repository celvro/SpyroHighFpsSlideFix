-- Fact-finding for lib/replaystate.lua and lib/npcmoves.lua (2026-12-13). Called through
-- `Invoke-Probe.ps1 eval require('tools.worldexp').<fn>(...)`; every answer also goes to worldexp.txt in the
-- probe folder. Dev only: nothing requires it.
local UEHelpers = require("UEHelpers")
local paths = require("lib.paths")

local exp = {}
local OUT = paths.modDir .. "\\worldexp.txt"

local function out(fmt, ...)
    local line = string.format(fmt, ...)
    local f = io.open(OUT, "a")
    if f then f:write(line .. "\n") f:close() end
    return line
end

local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function gs()
    local pc = UEHelpers.GetPlayerController()
    return UEHelpers.GetGameplayStatics():GetGameState(pc.Pawn)
end

function exp.spirit()
    local g = gs()
    local o = {}
    pcall(function() g["Get Spirit Particle Count"](g, o) end)
    local o2 = {}
    pcall(function() g["get player inventory item count"](g, 24, true, o2) end)
    return out("spirit count=%s inventory24=%s", tostring(o.count), tostring(o2["item count"]))
end

function exp.gates()
    local parts = {}
    for _, gate in ipairs(FindAllOf("AbilityGate_Base_C") or {}) do
        if valid(gate) then
            parts[#parts + 1] = string.format("%s state=%s last=%s value=%s activated=%s watch=%s",
                gate:GetFName():ToString(), tostring(gate.AbilityState), tostring(gate.WatchEnum_Last),
                tostring(gate.WatchEnum_Value), tostring(gate.Activated), tostring(gate.WatchForValue))
        end
    end
    return out("gates: %s", #parts > 0 and table.concat(parts, " | ") or "none")
end

-- Way 1: clear, then write the param in place.
function exp.setSpiritDirect(n)
    local g = gs()
    g["clear spirit particles"](g)
    local list = g["checkpoint save - s2 spirit particles"]
    local ok, err = pcall(function() list.saveDataList[1].itemParamList.saveParams[1].paramValue = n end)
    local o = {}
    g["Get Spirit Particle Count"](g, o)
    return out("setSpiritDirect(%d): write ok=%s err=%s, count now %s", n, tostring(ok), tostring(err), tostring(o.count))
end

-- Way 2: clear, then the game's own add, n times.
function exp.setSpiritAdd(n)
    local g = gs()
    g["clear spirit particles"](g)
    for _ = 1, n do g["Add Spirit Particle"](g) end
    local o = {}
    g["Get Spirit Particle Count"](g, o)
    return out("setSpiritAdd(%d): count now %s", n, tostring(o.count))
end

local function propList(struct, depth)
    local names = {}
    local s = struct
    local level = 0
    while valid(s) and level < (depth or 4) do
        local sname = s:GetFName():ToString()
        pcall(function()
            s:ForEachProperty(function(p)
                names[#names + 1] = string.format("%s.%s:%s", sname, p:GetFName():ToString(), p:GetClass():GetFName():ToString())
            end)
        end)
        local ok, super = pcall(function() return s:GetSuperStruct() end)
        if not ok then break end
        s = super
        level = level + 1
    end
    return names
end

function exp.cowlekProps()
    local c = FindFirstOf("BP_Cowlek_C")
    if not valid(c) then return out("no cowlek") end
    local fe = c.FalconEnemy
    local lines = {}
    lines[#lines + 1] = "FalconEnemy: " .. table.concat(propList(fe:GetClass(), 3), " ")
    local st = c.FalconEnemyState_Cowlek_Wander
    if valid(st) then
        lines[#lines + 1] = "WanderState: " .. table.concat(propList(st:GetClass(), 3), " ")
        pcall(function()
            local stateProp = nil
            st:GetClass():ForEachProperty(function(p) if p:GetFName():ToString() == "State" then stateProp = p end end)
            if stateProp then lines[#lines + 1] = "State struct: " .. table.concat(propList(stateProp:GetStruct(), 1), " ") end
        end)
        pcall(function() lines[#lines + 1] = "Wander MovementMode=" .. tostring(st.State.MovementMode) ..
            " WanderOuterRadius=" .. tostring(st.State.WanderOuterRadius) .. " WanderDelay=" .. tostring(st.State.WanderDelay) end)
    end
    pcall(function()
        local en = StaticFindObject("/Script/Falcon.EFalconMovementMode")
        local names = {}
        en:ForEachName(function(name, value) names[#names + 1] = name:ToString() .. "=" .. tostring(value) end)
        lines[#lines + 1] = "EFalconMovementMode: " .. table.concat(names, " ")
    end)
    pcall(function()
        local ctrl = c.Controller
        lines[#lines + 1] = "Controller: " .. (valid(ctrl) and ctrl:GetClass():GetFName():ToString() or "none")
        if valid(ctrl) then lines[#lines + 1] = "ControllerProps: " .. table.concat(propList(ctrl:GetClass(), 2), " ") end
    end)
    for _, l in ipairs(lines) do out("%s", l) end
    return string.format("%d lines to worldexp.txt", #lines)
end

local function stateName(c)
    local ok, name = pcall(function()
        local fe = c.FalconEnemy
        local cur = fe.CurrentState
        if valid(cur) then return cur:GetFName():ToString() end
        return "?"
    end)
    return ok and name or "err"
end

-- Per-frame rows for every cowlek for `frames` frames: position, velocity, request, flag, acceleration.
-- mode: nil = watch, "suppress" = Wander state's MovementMode set to `none` first for cowlek 1,
-- "drive" = suppress and request (55,0) every frame for cowlek 1.
function exp.sample(frames, mode, noneValue)
    local list = {}
    for _, c in ipairs(FindAllOf("BP_Cowlek_C") or {}) do
        if valid(c) then list[#list + 1] = c end
    end
    table.sort(list, function(a, b) return a:GetFName():ToString() < b:GetFName():ToString() end)
    local first = list[1]
    local saved = nil
    if mode and first then
        local st = first.FalconEnemyState_Cowlek_Wander
        saved = st.State.MovementMode
        st.State.MovementMode = noneValue or 0
        out("sample: %s Wander MovementMode %s -> %s (now reads %s)", first:GetFName():ToString(), tostring(saved),
            tostring(noneValue or 0), tostring(st.State.MovementMode))
    end
    local n = 0
    local myRun = (_G.__worldexpRun or 0) + 1
    _G.__worldexpRun = myRun
    local done = false
    LoopInGameThreadAfterFrames(1, function()
        if done then return true end -- a finished loop may keep being called: it does nothing
        if _G.__worldexpRun ~= myRun or n >= frames then
            if saved ~= nil and valid(first) then pcall(function() first.FalconEnemyState_Cowlek_Wander.State.MovementMode = saved end) end
            done = true
            return true
        end
        n = n + 1
        local cells = {}
        for i, c in ipairs(list) do
            if valid(c) then
                local cmc = c.CharacterMovement
                local l, v, q = c.RootComponent.RelativeLocation, cmc.Velocity, cmc.RequestedVelocity
                cells[#cells + 1] = string.format("%d:%s %.2f,%.2f v%.1f,%.1f q%.2f,%.2f h%s a%.0f", i, stateName(c), l.X, l.Y,
                    v.X, v.Y, q.X, q.Y, tostring(cmc.bHasRequestedVelocity), cmc:GetCurrentAcceleration().X)
                if mode == "drive" and i == 1 then
                    cmc.RequestedVelocity = { X = 55, Y = 0, Z = 0 }
                    cmc.bHasRequestedVelocity = true
                    pcall(function() cmc.bRequestedMoveUseAcceleration = true end)
                end
            end
        end
        local w = UEHelpers.GetGameplayStatics():GetWorldDeltaSeconds(first)
        out("f%d dt%.4f %s", n, w, table.concat(cells, " | "))
        return false
    end)
    return out("sample started: %d frames, mode %s, %d cowleks", frames, tostring(mode), #list)
end

local function v3(v)
    if not v then return "?" end
    return string.format("(%.1f %.1f %.1f)", v.X, v.Y, v.Z)
end

-- Cloud Temples (2026-12-13): the treasure chests near (x, y, z) within r, and every whirlwind. For each chest:
-- level, actor location, root and mesh world locations, mesh scale, physics, state. For each whirlwind: its
-- particle system active/visible, and its Inactive/Saved/InUse flags.
function exp.props(x, y, z, r)
    -- Default: around the metal vase in front of the start of LS224_20261212_210309, found from
    -- BP_Whirlwind2_592 in the same sublevel (placed at -3477.7,163,413.3; the vase at -2576,188,350), since
    -- the level's world position moves (its streaming offset; the world origin was also seen shifted).
    if not x then
        x, y, z = 0, 0, 0
        for _, w in ipairs(FindAllOf("BP_Whirlwind_C") or {}) do
            if valid(w) and w:GetFName():ToString() == "BP_Whirlwind2_592" then
                local l = w:K2_GetActorLocation()
                x, y, z = l.X + 901.7, l.Y + 25, l.Z - 63.3
            end
        end
    end
    r = r or 1500
    local parts = {}
    for _, c in ipairs(FindAllOf("BP_TreasureChest_BASE_C") or {}) do
        if valid(c) then
            local ok, line = pcall(function()
                local l = c:K2_GetActorLocation()
                local dx, dy, dz = l.X - x, l.Y - y, l.Z - z
                if dx * dx + dy * dy + dz * dz > r * r then return nil end
                local lvl = c:GetFullName():match("Maps/([%w_]+)%.") or "?"
                local state = "?"
                pcall(function() state = c.FalconLevelActorStateMachine.CurrentState:GetFName():ToString() end)
                -- Positions relative to the centre (the vase's placement when found from the whirlwind), so
                -- runs with a different world origin compare directly.
                local function rel(v) return v and { X = v.X - x, Y = v.Y - y, Z = v.Z - z } end
                local function comp(name, f)
                    local o = c[name]
                    if not valid(o) then return "none" end
                    local okc, v = pcall(f, o)
                    return okc and v3(v) or "?"
                end
                return string.format("%s [%s] actor=%s root=%s mesh=%s destructible=%s meshScale=%s actorScale=%s state=%s",
                    c:GetFName():ToString(), lvl, v3(rel(l)),
                    comp("SceneRoot", function(o) return rel(o:K2_GetComponentLocation()) end),
                    comp("tempmesh_base", function(o) return rel(o:K2_GetComponentLocation()) end),
                    comp("Destructible", function(o) return rel(o:K2_GetComponentLocation()) end),
                    comp("tempmesh_base", function(o) return o:K2_GetComponentScale() end),
                    v3(c:GetActorScale3D()), state)
            end)
            if not ok then parts[#parts + 1] = "chest error: " .. tostring(line):match("^[^\n]*")
            elseif line then parts[#parts + 1] = line end
        end
    end
    for _, w in ipairs(FindAllOf("BP_Whirlwind_C") or {}) do
        if valid(w) then
            local ok, line = pcall(function()
                local ps = w.ParticleSystem
                return string.format("%s [%s] at %s particles active=%s visible=%s inactive=%s saved=%s inuse=%s",
                    w:GetFName():ToString(), w:GetFullName():match("Maps/([%w_]+)%.") or "?",
                    v3(w:K2_GetActorLocation()), tostring(ps:IsActive()), tostring(ps:IsVisible()),
                    tostring(w.Inactive), tostring(w.Saved), tostring(w.InUse))
            end)
            parts[#parts + 1] = ok and line or ("whirlwind error: " .. tostring(line))
        end
    end
    return out("props: %s", #parts > 0 and table.concat(parts, "\n  ") or "none")
end

-- One line for the reset-before-record failures (2026-12-14): Spyro's position (relative to the current
-- level's origin), movement mode, and the streamed sublevels grouped by level, each marked L (loaded),
-- V (visible), and w when wanted (bShouldBeLoaded) but not loaded yet.
function exp.streams()
    local levels = require("lib.levels")
    local pc = UEHelpers.GetPlayerController()
    local pawn = pc and pc.Pawn
    if not valid(pawn) then return out("streams: no pawn") end
    local level, origin = levels.current(pawn)
    origin = origin or { X = 0, Y = 0 }
    local l = pawn:K2_GetActorLocation()
    local mode = "?"
    pcall(function() mode = tostring(pawn.CharacterMovement.MovementMode) end)
    local groups, order = {}, {}
    levels.each(pawn, function(sl, package)
        local prefix, suffix = levels.parts(package or "")
        prefix, suffix = prefix or "other", suffix or tostring(package and package:match("([^/]+)$") or package)
        local loaded, visible, want = false, false, false
        pcall(function() loaded = sl:IsLevelLoaded() end)
        pcall(function() visible = sl:IsLevelVisible() end)
        pcall(function() want = sl.bShouldBeLoaded end)
        if not (loaded or want) then return end
        if not groups[prefix] then groups[prefix] = {}; order[#order + 1] = prefix end
        local g = groups[prefix]
        g[#g + 1] = suffix .. ":" .. (loaded and "L" or "") .. (visible and "V" or "") .. ((want and not loaded) and "w" or "")
    end)
    local parts = {}
    for _, p in ipairs(order) do parts[#parts + 1] = p .. "[" .. table.concat(groups[p], " ") .. "]" end
    return out("streams: t=%.1f level=%s rel=(%.0f %.0f %.0f) mode=%s %s", os.clock(), tostring(level),
        l.X - origin.X, l.Y - origin.Y, l.Z, mode, table.concat(parts, " "))
end

return exp
