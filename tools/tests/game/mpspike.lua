-- Multiplayer spike (docs/findings/multiplayer-spike.md), loaded into the probe's Lua state by
-- mpspike.ps1 through `eval` (read with io.open and load, kept in the global MPSPIKE). Each function is
-- called by its own `eval` line and returns one text line for the script to print.
--
--   info()                    game mode, default pawn, local players and their viewport sizes
--   create(id)                UGameplayStatics::CreatePlayer(world, id, true): controller, pawn, where
--   remove(id)                UGameplayStatics::RemovePlayer(pc, true)
--   move(on)                  extra pawns walk in circles (AddMovementInput every frame) or stop
--   where()                   every extra pawn's position and speed
--   pause(on)                 SetGamePaused: what is left on the game thread with the world stopped
--   mark()                    frames and real seconds since the last mark (the probe's own framerate)
--   loadInstances(dx, skip)   LoadLevelInstance of the current level's loaded sublevels, moved dx in X
--   instancesReady(k)         loaded/visible counts of instance k
--   ticks(k)                  characters near instance k's origin and their GetActorTickInterval
--   remember()                player 0's start, the reference for the copies
--   findBosses(class), bosses()  the boss of the original (region 0) and of each copy: state, place, tick
--   approach(id, k, dist)     put pawn id (0 = player 0) dist from region k's boss and walk it at him
--   distances()               each pawn's distance to each boss
--   unloadInstances()         bShouldBeLoaded/bShouldBeVisible off for every instance loaded here
--
-- Kept across frames: controllers, pawns and streaming objects, each IsValid-checked before every use.
-- One per-frame loop (LoopInGameThreadAfterFrames does not stop on `return true` in this build, so it
-- stays and does almost nothing while nothing moves).
local UEHelpers = require("UEHelpers")
local levels = require("lib.levels")
local util = require("lib.util")

local M = { extras = {}, instances = {}, moving = false, frames = 0, walkTo = {}, bossList = {} }

local function valid(o) return o ~= nil and type(o) == "userdata" and o:IsValid() end
local function cname(o)
    if not valid(o) then return "nil" end
    local ok, n = pcall(function() return o:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end
local function oname(o)
    if not valid(o) then return "nil" end
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    return ok and n or "?"
end
local function v3(v) return string.format("%.0f,%.0f,%.0f", v.X, v.Y, v.Z) end
local function world() return UEHelpers.GetWorld() end
local function statics() return UEHelpers.GetGameplayStatics() end

-- The frame counter and the extras' walking, once per frame.
local run = (_G.__mpspikeRun or 0) + 1
_G.__mpspikeRun = run
local loopError = false
LoopInGameThreadAfterFrames(1, function()
    if _G.__mpspikeRun ~= run then return end
    M.frames = M.frames + 1
    if not M.moving and not next(M.walkTo) then return end
    local ok, err = pcall(function()
        local a = M.frames * 0.004
        if M.moving then
            for id, e in pairs(M.extras) do
                if valid(e.pawn) and not M.walkTo[id] then
                    e.pawn:AddMovementInput({ X = math.cos(a + id * 2), Y = math.sin(a + id * 2), Z = 0 }, 1.0, false)
                end
            end
        end
        -- Walking to a point: straight at it until within 150 units (id 0 = player 0).
        for id, w in pairs(M.walkTo) do
            local pawn = id == 0 and w.pawn or (M.extras[id] and M.extras[id].pawn)
            if not valid(pawn) then
                M.walkTo[id] = nil
            else
                local l = pawn:K2_GetActorLocation()
                local dx, dy = w.X - l.X, w.Y - l.Y
                local d = math.sqrt(dx * dx + dy * dy)
                if d < 150 then
                    M.walkTo[id] = nil
                else
                    pawn:AddMovementInput({ X = dx / d, Y = dy / d, Z = 0 }, 1.0, false)
                end
            end
        end
    end)
    if not ok and not loopError then
        loopError = true
        print("[mpspike] move error: " .. tostring(err))
    end
end)

local markFrames, markTime = 0, nil
function M.mark()
    local now = statics():GetRealTimeSeconds(world())
    local frames, secs = M.frames - markFrames, markTime and (now - markTime) or 0
    markFrames, markTime = M.frames, now
    return string.format("frames=%d secs=%.3f fps=%.1f", frames, secs, secs > 0 and frames / secs or 0)
end

local function localPlayerText(pc)
    local ok, text = pcall(function()
        local lp = pc.Player
        if not valid(lp) then return "player=nil" end
        local s, o = lp.Size, lp.Origin
        return string.format("viewport=%.2fx%.2f@%.2f,%.2f", s.X, s.Y, o.X, o.Y)
    end)
    return ok and text or ("viewport=? " .. tostring(text))
end

function M.info()
    local w, gs = world(), statics()
    local parts = {}
    local gm = gs:GetGameMode(w)
    parts[#parts + 1] = "gamemode=" .. cname(gm)
    if valid(gm) then
        local ok, dp = pcall(function() return gm.DefaultPawnClass end)
        parts[#parts + 1] = "defaultpawn=" .. ((ok and valid(dp)) and oname(dp) or "nil")
    end
    local gi = gs:GetGameInstance(w)
    parts[#parts + 1] = "gameinstance=" .. cname(gi)
    pcall(function() parts[#parts + 1] = "localplayers=" .. gi.LocalPlayers:GetArrayNum() end)
    local settings = StaticFindObject("/Script/EngineSettings.Default__GameMapsSettings")
    if valid(settings) then pcall(function() parts[#parts + 1] = "bUseSplitscreen=" .. tostring(settings.bUseSplitscreen) end) end
    for i = 0, 4 do
        local pc = gs:GetPlayerController(w, i)
        if valid(pc) then
            parts[#parts + 1] = string.format("pc%d=%s pawn%d=%s %s", i, cname(pc), i, cname(pc.Pawn), localPlayerText(pc))
        end
    end
    return table.concat(parts, " ")
end

function M.create(id)
    local w, gs = world(), statics()
    local pc = gs:CreatePlayer(w, id, true)
    if not valid(pc) then return string.format("create %d: no controller", id) end
    local pawn = pc.Pawn
    M.extras[id] = { pc = pc, pawn = valid(pawn) and pawn or nil }
    local p0 = gs:GetPlayerPawn(w, 0)
    local where = valid(pawn) and v3(pawn:K2_GetActorLocation()) or "-"
    local from0 = (valid(pawn) and valid(p0)) and util.vecDist(pawn:K2_GetActorLocation(), p0:K2_GetActorLocation()) or -1
    local sameAs0 = valid(pawn) and valid(p0) and pawn:GetAddress() == p0:GetAddress()
    -- Who player 0 is now: a second Spyro registering itself globally would show up here.
    local c0 = gs:GetPlayerCharacter(w, 0)
    return string.format("create %d: pc=%s(%s) pawn=%s(%s) at=%s from0=%.0f sameAs0=%s %s player0char=%s",
        id, oname(pc), cname(pc), oname(pawn), cname(pawn), where, from0, tostring(sameAs0), localPlayerText(pc),
        valid(c0) and oname(c0) or "nil")
end

function M.remove(id)
    local e = M.extras[id]
    M.extras[id] = nil
    if not e or not valid(e.pc) then return string.format("remove %d: nothing", id) end
    statics():RemovePlayer(e.pc, true)
    return string.format("remove %d: done", id)
end

function M.move(on)
    M.moving = on and true or false
    return "moving=" .. tostring(M.moving)
end

function M.where()
    local parts = {}
    for id, e in pairs(M.extras) do
        if valid(e.pawn) then
            local v = e.pawn:GetVelocity()
            parts[#parts + 1] = string.format("%d@%s v=%.0f", id, v3(e.pawn:K2_GetActorLocation()), math.sqrt(v.X * v.X + v.Y * v.Y))
        else
            parts[#parts + 1] = string.format("%d@nil", id)
        end
    end
    return #parts > 0 and table.concat(parts, " ") or "no extras"
end

function M.pause(on)
    local ok = statics():SetGamePaused(world(), on and true or false)
    return string.format("paused=%s ok=%s", tostring(statics():IsGamePaused(world())), tostring(ok))
end

-- The current level's sublevels as streamed now: package, translation, loaded/visible.
local function currentSublevels(skip)
    local p0 = statics():GetPlayerPawn(world(), 0)
    local level = levels.current(p0)
    local list = {}
    levels.each(p0, function(sl, package)
        local prefix, suffix = levels.parts(package)
        if prefix ~= level or not suffix or skip[suffix:lower()] then return end
        local ok, loaded = pcall(function() return sl:IsLevelLoaded() and sl:IsLevelVisible() end)
        if not (ok and loaded) then return end
        local t = sl.LevelTransform.Translation
        local q = sl.LevelTransform.Rotation
        list[#list + 1] = { package = package, suffix = suffix, x = t.X, y = t.Y, z = t.Z,
                            identity = math.abs(q.X) + math.abs(q.Y) + math.abs(q.Z) < 1e-4 }
    end)
    return level, list
end

function M.loadInstances(dx, skipText)
    local skip = {}
    for s in tostring(skipText or ""):gmatch("[^,]+") do skip[s:lower()] = true end
    local level, list = currentSublevels(skip)
    local lsk = StaticFindObject("/Script/Engine.Default__LevelStreamingKismet")
    if not valid(lsk) then return "no LevelStreamingKismet" end
    local k = #M.instances + 1
    local inst = { dx = dx, streams = {}, level = level }
    local names, failed = {}, {}
    for _, s in ipairs(list) do
        local out = {}
        local ls = lsk:LoadLevelInstance(world(), s.package, { X = s.x + dx, Y = s.y, Z = s.z },
            { Pitch = 0, Yaw = 0, Roll = 0 }, out)
        if valid(ls) then
            inst.streams[#inst.streams + 1] = ls
            names[#names + 1] = s.suffix .. (s.identity and "" or "(rotated!)")
        else
            failed[#failed + 1] = s.suffix .. ":" .. tostring(out.bOutSuccess)
        end
    end
    M.instances[k] = inst
    return string.format("instance %d of %s at dx=%.0f: %d streams (%s)%s", k, tostring(level), dx, #inst.streams,
        table.concat(names, ","), #failed > 0 and (" failed: " .. table.concat(failed, ",")) or "")
end

function M.instancesReady(k)
    local inst = M.instances[k]
    if not inst then return "loaded=0 visible=0 total=0" end
    local loaded, visible = 0, 0
    for _, ls in ipairs(inst.streams) do
        if valid(ls) then
            if ls:IsLevelLoaded() then loaded = loaded + 1 end
            if ls:IsLevelVisible() then visible = visible + 1 end
        end
    end
    return string.format("loaded=%d visible=%d total=%d", loaded, visible, #inst.streams)
end

-- Characters (not players) in the original level (k = 0) or instance k, by X offset, with their tick
-- interval: the game slows far actors to a 0.1 s tick (docs/findings/bamboo-barrels.md). One FindAllOf
-- per call (a test step, never per frame).
function M.ticks(k)
    local dx = k == 0 and 0 or (M.instances[k] and M.instances[k].dx or 0)
    local p0 = statics():GetPlayerPawn(world(), 0)
    local base = p0:K2_GetActorLocation()
    local all = FindAllOf("Character") or {}
    local pcClass = StaticFindObject("/Script/Engine.PlayerController")
    local count, slow, intervals, classes = 0, 0, {}, {}
    for _, c in ipairs(all) do
        if valid(c) then
            local isPlayer = false
            pcall(function() isPlayer = valid(c.Controller) and c.Controller:IsA(pcClass) end)
            local l = c:K2_GetActorLocation()
            if not isPlayer and math.abs(l.X - (base.X + dx)) < 60000 then
                count = count + 1
                local ti = c:GetActorTickInterval()
                if ti > 0.05 then slow = slow + 1 end
                local key = string.format("%.2f", ti)
                intervals[key] = (intervals[key] or 0) + 1
                local cn = cname(c)
                classes[cn] = (classes[cn] or 0) + 1
            end
        end
    end
    local iv, cl = {}, {}
    for key, n in pairs(intervals) do iv[#iv + 1] = key .. "s x" .. n end
    for key, n in pairs(classes) do cl[#cl + 1] = key .. " x" .. n end
    table.sort(iv); table.sort(cl)
    return string.format("region %d: %d characters, %d on a slow tick; intervals %s; classes %s", k, count, slow,
        table.concat(iv, " "), table.concat(cl, " "))
end

-- The boss in the original level (region 0) and in each copy: one FindAllOf when asked to look (never per
-- frame), kept and IsValid-checked after. Region from the X offset of each copy.
local function regionOf(x, baseX)
    local best, bestD = 0, math.abs(x - baseX)
    for k, inst in ipairs(M.instances) do
        local d = math.abs(x - (baseX + inst.dx))
        if d < bestD then best, bestD = k, d end
    end
    return best
end

function M.findBosses(className)
    M.bossList = {}
    local p0 = statics():GetPlayerPawn(world(), 0)
    local baseX = M.baseX or p0:K2_GetActorLocation().X
    M.baseX = baseX
    for _, b in ipairs(FindAllOf(className) or {}) do
        if valid(b) then M.bossList[regionOf(b:K2_GetActorLocation().X, baseX)] = b end
    end
    return M.bosses()
end

local function stateOf(b)
    local ok, s = pcall(function() return b.FalconEnemy:BP_GetCurrentStateName():ToString() end)
    return ok and s or ("?" .. tostring(s))
end

function M.bosses()
    local parts = {}
    for k = 0, #M.instances do
        local b = M.bossList[k]
        if valid(b) then
            local l, v = b:K2_GetActorLocation(), b:GetVelocity()
            parts[#parts + 1] = string.format("region %d: %s state=%s at=%s v=%.0f tick=%.2f", k, oname(b), stateOf(b), v3(l),
                math.sqrt(v.X * v.X + v.Y * v.Y), b:GetActorTickInterval())
        else
            parts[#parts + 1] = string.format("region %d: none", k)
        end
    end
    return table.concat(parts, "; ")
end

-- Puts a pawn (id 0 = player 0, else an extra) `dist` units from the boss of region k, on the side toward
-- where player 0 started, then walks it at the boss (the per-frame loop) until within 150 units.
function M.approach(id, k, dist)
    local b = M.bossList[k]
    if not valid(b) then return "approach: no boss in region " .. k end
    local pawn = id == 0 and statics():GetPlayerPawn(world(), 0) or (M.extras[id] and M.extras[id].pawn)
    if not valid(pawn) then return "approach: no pawn " .. id end
    local bl = b:K2_GetActorLocation()
    local from = M.start0 or statics():GetPlayerPawn(world(), 0):K2_GetActorLocation()
    local fx, fy = from.X + (k > 0 and M.instances[k].dx or 0) - bl.X, from.Y - bl.Y
    local fd = math.sqrt(fx * fx + fy * fy)
    if fd < 1 then fx, fy, fd = 1, 0, 1 end
    local hit = {}
    pawn:K2_SetActorLocation({ X = bl.X + fx / fd * dist, Y = bl.Y + fy / fd * dist, Z = bl.Z + 100 }, false, hit, true)
    M.walkTo[id] = { X = bl.X, Y = bl.Y, pawn = pawn }
    return string.format("pawn %d put %.0f from the region %d boss at %s, walking at it", id, dist, k, v3(pawn:K2_GetActorLocation()))
end

function M.distances()
    local parts = {}
    for k = 0, #M.instances do
        local b = M.bossList[k]
        if valid(b) then
            local bl = b:K2_GetActorLocation()
            local row = {}
            local p0 = statics():GetPlayerPawn(world(), 0)
            for id, pawn in pairs({ [0] = p0, [1] = M.extras[1] and M.extras[1].pawn, [2] = M.extras[2] and M.extras[2].pawn }) do
                if valid(pawn) then
                    local _, d2 = util.vecDist(pawn:K2_GetActorLocation(), bl)
                    row[#row + 1] = string.format("p%d %.0f", id, d2)
                end
            end
            parts[#parts + 1] = string.format("boss %d: %s", k, table.concat(row, " "))
        end
    end
    return table.concat(parts, "; ")
end

function M.remember()
    M.start0 = statics():GetPlayerPawn(world(), 0):K2_GetActorLocation()
    M.start0 = { X = M.start0.X, Y = M.start0.Y, Z = M.start0.Z }
    M.baseX = M.start0.X
    return "player 0 starts at " .. v3(M.start0)
end

function M.unloadInstances()
    local n = 0
    for _, inst in ipairs(M.instances) do
        for _, ls in ipairs(inst.streams) do
            if valid(ls) then
                ls.bShouldBeLoaded = false
                ls.bShouldBeVisible = false
                n = n + 1
            end
        end
    end
    M.instances = {}
    return "unload requested for " .. n .. " streams"
end

M.version = "mpspike 1"
return M
