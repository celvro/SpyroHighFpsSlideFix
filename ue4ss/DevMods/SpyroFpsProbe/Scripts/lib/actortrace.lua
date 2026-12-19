-- Columns of replay_<take>_ref_actors.csv (the recording) and replay_<take>_run<cap>_<stamp>_actors.csv (a replay):
--   # actor,name,class,dead or alive                        who was in the level when the file was opened
--   t,name,x,y,z,vx,vy,vz,mode,yaw                           level-origin relative; a row per frame for one that moves,
--                                                           ~30 a second for one that stands, plus the last before he moves
--   # frames,count,seconds                                   at the end: the run's framerate
--   # deaths,on                                             deaths are logged; without it the file can't tell
--   # death,t,name,class,x,y,z,dist,who,charging,montage,state,dt   dist: from the player (who), his montage, the enemy's state
local log = require("lib.log")

local actortrace = {}

local HEADER = "t,name,x,y,z,vx,vy,vz,mode,yaw\n"

local DEATH_CHECKS = 4 -- characters asked IsDead per frame: 52 in Zephyr go round in 13 frames

local function csvText(s)
    return (tostring(s or ""):gsub("[,\r\n]", " "))
end

-- Opens the file and lists the characters. `skip` is the player's pawn. Returns the trace state, or nil.
function actortrace.open(path, origin, skip)
    local file = io.open(path, "w")
    if not file then
        log("replay: could not open %s", path)
        return nil
    end
    local skipAddress = nil
    pcall(function() skipAddress = skip:GetAddress() end)
    local list = {}
    for _, actor in ipairs(FindAllOf("Character") or {}) do
        local ok, entry = pcall(function()
            if not actor:IsValid() or actor:GetAddress() == skipAddress then return nil end
            local name = actor:GetFName():ToString()
            if name:match("^Default__") then return nil end
            local cmc, root = actor.CharacterMovement, actor.RootComponent
            if not (cmc and cmc:IsValid() and root and root:IsValid()) then return nil end
            -- A killed enemy stays in the level as a dead actor: only IsDead tells.
            local deadOk, dead = pcall(function() return actor:IsDead() end)
            return { actor = actor, cmc = cmc, root = root, name = name, dead = deadOk and dead == true,
                     killed = deadOk and dead == true, canDie = deadOk,
                     class = actor:GetClass():GetFName():ToString() }
        end)
        if ok and entry then list[#list + 1] = entry end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    -- For lib/divergence.lua: who is here, when each first moved and died.
    local byName = {}
    for _, e in ipairs(list) do e.present = not e.dead byName[e.name] = e end
    for _, e in ipairs(list) do
        file:write(string.format("# actor,%s,%s,%s\n", e.name, e.class, e.dead and "dead" or "alive"))
    end
    file:write("# deaths,on\n")
    file:write(HEADER)
    log("replay: tracing %d character(s) -> %s", #list, path)
    local who = ""
    pcall(function() who = skip:GetClass():GetFName():ToString() end)
    return { file = file, list = list, byName = byName, ox = origin.x, oy = origin.y, gone = 0,
             pawn = skip, who = who, next = 1, killed = 0 }
end

local function writeDeath(st, e, t, r)
    e.killed, e.deadAt = true, t
    st.killed = (st.killed or 0) + 1
    local x, y, z = 0, 0, 0
    if e.root:IsValid() then
        pcall(function() local l = e.root.RelativeLocation; x, y, z = l.X - st.ox, l.Y - st.oy, l.Z end)
    end
    local dist, charging, dt = -1, "", 0
    if r then
        local px, py, pz = (r.x or 0) - st.ox, (r.y or 0) - st.oy, r.z or 0
        dist = math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2)
        charging, dt = tostring(r.charging), r.dt or 0
    end
    local montage, state = "", ""
    if st.pawn and st.pawn:IsValid() then
        pcall(function()
            local m = st.pawn.Mesh:GetAnimInstance():GetCurrentActiveMontage()
            if m and m:IsValid() then montage = m:GetFName():ToString() end
        end)
    end
    pcall(function() state = e.actor.FalconEnemy:BP_GetCurrentStateName():ToString() end)
    st.file:write(string.format("# death,%.5f,%s,%s,%.2f,%.2f,%.2f,%.1f,%s,%s,%s,%s,%.5f\n", t, csvText(e.name),
        csvText(e.class), x, y, z, dist, csvText(st.who), csvText(charging), csvText(montage), csvText(state), dt))
end

-- DEATH_CHECKS characters that can die and have not yet, round robin from where the last frame stopped.
local function checkDeaths(st, t, r)
    local list, n = st.list, #st.list
    if n == 0 then return end
    local asked, i = 0, st.next or 1
    for _ = 1, n do
        if asked >= DEATH_CHECKS then break end
        if i > n then i = 1 end
        local e = list[i]
        i = i + 1
        if e.canDie and not e.killed and not e.dead then
            asked = asked + 1
            if e.actor:IsValid() then
                local ok, dead = pcall(function() return e.actor:IsDead() end)
                if ok and dead == true then writeDeath(st, e, t, r) end
            end
        end
    end
    st.next = i
end

-- A standing character is read and written every IDLE_REFRESH only (a moving base gives no velocity); a little under 1/30,
-- so a 30 FPS recording keeps a row per frame.
local IDLE_REFRESH = 1 / 30 - 0.005
local MOVED_SPEED_SQ = 30 * 30 -- first move (movedAt) for lib/divergence.lua: as its ACTOR_MOVE

function actortrace.sample(st, t, r)
    if not st then return end
    checkDeaths(st, t, r)
    local file, ox, oy = st.file, st.ox, st.oy
    local tText = string.format("%.5f,", t)
    st.frames, st.t0, st.t1 = (st.frames or 0) + 1, st.t0 or t, t
    for _, e in ipairs(st.list) do
        if not e.dead then
            if e.actor:IsValid() and e.cmc:IsValid() and e.root:IsValid() then
                local cmc = e.cmc
                local v = cmc.Velocity
                local vx, vy, vz = v.X, v.Y, v.Z
                local mode = cmc.MovementMode or 0
                local still = vx == 0 and vy == 0 and vz == 0
                if not e.movedAt and vx * vx + vy * vy >= MOVED_SPEED_SQ then e.movedAt = t end
                if still and e.stillRow and mode == e.stillMode and t < e.refreshAt and t >= e.stillAt then
                    e.skippedAt = tText
                else
                    if not still and e.stillRow and e.skippedAt then file:write(e.skippedAt, e.stillRow) end
                    e.skippedAt = nil
                    local l, rot = e.root.RelativeLocation, e.root.RelativeRotation
                    local tail = string.format("%s,%.2f,%.2f,%.2f,%.1f,%.1f,%.1f,%d,%.2f\n", e.name,
                        l.X - ox, l.Y - oy, l.Z, vx, vy, vz, mode, rot.Yaw)
                    file:write(tText, tail)
                    if still then
                        e.stillRow, e.stillMode, e.stillAt, e.refreshAt = tail, mode, t, t + IDLE_REFRESH
                    else
                        e.stillRow = nil
                    end
                end
            else
                e.dead, e.present = true, false -- freed (killed, or its sublevel streamed out): never touched again
                st.gone = st.gone + 1
            end
        end
    end
end

function actortrace.close(st)
    if not st then return end
    for _, e in ipairs(st.list) do
        if e.skippedAt and e.stillRow then st.file:write(e.skippedAt, e.stillRow) end
    end
    if st.frames then st.file:write(string.format("# frames,%d,%.5f\n", st.frames, st.t1 - st.t0)) end
    st.file:close()
    if (st.killed or 0) > 0 then log("replay: %d traced character(s) died during the run", st.killed) end
    if st.gone > 0 then log("replay: %d traced character(s) were freed during the run", st.gone) end
end

return actortrace
