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
local log = require("lib.log")

local actortrace = {}

local HEADER = "t,name,x,y,z,vx,vy,vz,mode,yaw\n"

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
                     class = actor:GetClass():GetFName():ToString() }
        end)
        if ok and entry then list[#list + 1] = entry end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    for _, e in ipairs(list) do
        file:write(string.format("# actor,%s,%s,%s\n", e.name, e.class, e.dead and "dead" or "alive"))
    end
    file:write(HEADER)
    log("replay: tracing %d character(s) -> %s", #list, path)
    return { file = file, list = list, ox = origin.x, oy = origin.y, gone = 0 }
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

function actortrace.sample(st, t)
    if not st then return end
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
    if st.gone > 0 then log("replay: %d traced character(s) were freed during the run", st.gone) end
end

return actortrace
