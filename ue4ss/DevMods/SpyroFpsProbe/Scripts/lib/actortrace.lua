-- Every character's position and velocity, every frame of a level replay and of the recording itself
-- (tools/replay.lua), so a run can be compared character by character with the recording or another run
-- (tools/Compare-ReplayActors.ps1) instead of by reading logs. Spyro is in the run's own trace and is
-- left out here.
--
--   replay_<take>_ref_actors.csv               while the take is recorded (t = the take's clock)
--   replay_<take>_run<cap>_<stamp>_actors.csv  during each replay (t = time since the take started playing)
--     "# actor,<name>,<class>,<dead|alive>"   one line per character, at the top: who was in the level and
--                                 whether it was dead (IsDead) when the file was opened (the state field
--                                 from 2026-11-19 on)
--     t,name,x,y,z,vx,vy,vz,mode,yaw  then one row per character per frame: game time since the take
--                                 started, the actor's name (the same in every run: placed actors keep
--                                 the name the level gave them through the replay's sublevel reload),
--                                 position relative to the level origin as the run's trace has it,
--                                 CharacterMovement.Velocity, MovementMode (1 walking, 2 navwalking,
--                                 3 falling, 4 swimming, 5 flying, 6 custom), and yaw (from 2026-11-19;
--                                 lib/actorstart.lua puts the characters back on the recording's first row)
--
-- Cost (Stone Hill, 27 characters, 2026-11-19): 0.11 ms a frame to read them all through properties
-- (RootComponent.RelativeLocation, which for a character's root is its world location, and
-- CharacterMovement.Velocity); K2_GetActorLocation would double it. Zephyr's 52 cost 0.57-0.69 ms
-- (2026-12-12), which is why sample() below skips the reads for characters standing still. The list is taken once, when the take
-- starts playing (one FindAllOf walk), so a character spawned later in the run is not in it.
--
-- Every character is IsValid-checked before every read: a sublevel streaming out frees its actors, and
-- touching a freed one takes the game down (CLAUDE.md).
--
-- Deaths (2026-12-13, docs/defeat-matrix.md): a killed enemy is NOT freed -- it stays in the level as a dead
-- actor and keeps its rows above, and the actors that do vanish from a trace went with a sublevel streaming
-- out -- so the rows cannot say who was defeated. Each frame DEATH_CHECKS characters still alive (round
-- robin) are asked IsDead, and the first time one answers yes a comment line goes into this same file,
-- between the rows (every reader of these files skips '#' lines past the header; a sibling file would be
-- taken for a run trace by the tools that pick runs as "replay_<take>_run*.csv but not *_actors.csv"):
--     "# death,t,name,class,x,y,z,dist,who,charging,montage,state,dt"
--       t, x, y, z   when and where (level-origin relative, as in the actors file) it was seen dead
--       dist         from Spyro (or whoever is played) at that frame
--       who          the played character's class (Spyro, or Sheila / Byrd / Bentley / Agent 9 / Sparx)
--       charging     whether he was charging that frame; montage his montage (a flame shows here)
--       state        the enemy's FalconEnemy state as it died (Death, LaunchToDeath, ...)
--       dt           that frame's delta time, so the framerate is in the file as well as its name
-- The header gets a "# deaths,on" line, so a file with no death lines reads as "nobody died" rather than as
-- a take made before this.
-- Cost: DEATH_CHECKS IsDead calls a frame (a UFunction call each), plus a pawn read on a death.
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
            -- A killed enemy stays in the level as a dead actor (Zephyr's birds, 2026-11-19), so being listed
            -- is not being alive: PhasmidCharacter's IsDead says which.
            local deadOk, dead = pcall(function() return actor:IsDead() end)
            return { actor = actor, cmc = cmc, root = root, name = name, dead = deadOk and dead == true,
                     killed = deadOk and dead == true, canDie = deadOk,
                     class = actor:GetClass():GetFName():ToString() }
        end)
        if ok and entry then list[#list + 1] = entry end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    for _, e in ipairs(list) do
        file:write(string.format("# actor,%s,%s,%s\n", e.name, e.class, e.dead and "dead" or "alive"))
    end
    file:write("# deaths,on\n")
    file:write(HEADER)
    log("replay: tracing %d character(s) -> %s", #list, path)
    local who = ""
    pcall(function() who = skip:GetClass():GetFName():ToString() end)
    return { file = file, list = list, ox = origin.x, oy = origin.y, gone = 0,
             pawn = skip, who = who, next = 1, killed = 0 }
end

-- The first frame a character answers IsDead: one "# death" line. `r` is the frame's trace row
-- (tools/replay.lua: x, y, z in world space, dt, charging), or nil.
local function writeDeath(st, e, t, r)
    e.killed = true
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

-- One row per character still alive.
--
-- A character standing still (velocity exactly zero, movement mode unchanged) gets the row it was last
-- written with while standing, under the new time, without its location and rotation being read again:
-- in Zephyr (52 characters, ~88% of rows standing) the full reads cost 0.57-0.69 ms a frame during a
-- replay (2026-12-12, docs/findings/frame-rate-ceiling.md). The cached row is refreshed at least every
-- IDLE_REFRESH of take time, so something that moves a character without giving it a velocity (a moving
-- base, a teleport) shows up within one 30 FPS frame. The file format is unchanged.
local IDLE_REFRESH = 1 / 30

function actortrace.sample(st, t, r)
    if not st then return end
    checkDeaths(st, t, r)
    local file, ox, oy = st.file, st.ox, st.oy
    local tText = string.format("%.5f,", t)
    for _, e in ipairs(st.list) do
        if not e.dead then
            if e.actor:IsValid() and e.cmc:IsValid() and e.root:IsValid() then
                local cmc = e.cmc
                local v = cmc.Velocity
                local vx, vy, vz = v.X, v.Y, v.Z
                local mode = cmc.MovementMode or 0
                local still = vx == 0 and vy == 0 and vz == 0
                if still and e.stillRow and mode == e.stillMode and t < e.refreshAt and t >= e.stillAt then
                    file:write(tText, e.stillRow)
                else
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
                e.dead = true -- freed (killed, or its sublevel streamed out): never touched again
                st.gone = st.gone + 1
            end
        end
    end
end

function actortrace.close(st)
    if not st then return end
    st.file:close()
    if (st.killed or 0) > 0 then log("replay: %d traced character(s) died during the run", st.killed) end
    if st.gone > 0 then log("replay: %d traced character(s) were freed during the run", st.gone) end
end

return actortrace
