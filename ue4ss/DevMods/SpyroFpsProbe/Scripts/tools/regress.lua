-- Regression measurements for fixes a Spyro replay trace cannot show (tools/Test-Regressions.ps1,
-- docs/regressions.md): level actors (barrels, roof lasers, sand blocks), assets the fix patches (druid
-- montage, flame template) and effects (charge dust). One command:
--
--   regress <measure> [key=value ...]   started; done with "value=<number> <details>", error when it could
--                                        not measure (an object missing, a timeout)
--
-- Each measure runs over frames from the command channel's job poll (lib/cmd.lua), so it is game-thread
-- and frame-accurate. The suite runs the same measure at 30 FPS and at the other caps and compares the
-- values (manifest kind "probeValue"). Measures:
--
--   barrel   LS314  PandaRock1 (BP_LS314_PandaRock_C): Spyro put beside it (far actors tick every 0.1 s),
--                   Rolling set and its tick on, capsule relative yaw summed for `secs` (default 1). Value:
--                   deg/s. 300 at 30 FPS, 3184 at ~318 unfixed (bamboo-barrels.md).
--   laser    LS321  Roof laser `laser` (default 1, FindAllOf order) switched on and aimed at the clubber
--                   rhynoc in its sight every frame, Spyro beside the target. Value: seconds from its first
--                   LaserDamage to `hits` (default 10), then the laser is switched off again, so the target
--                   recovers (it dies at 30). ~0.33 s at 30; ~0.04 unfixed at 300 (frozen-altars-lasers.md).
--   druid    LS114  Energize notify time of AM_CES1035_GreenDruid_Casting_Up (LinkValue + TriggerTimeOffset).
--                   0.25089 unfixed, 0.24986 fixed (druid-energize.md). Static: the asset, not a cast.
--   flame    any    the flame breath's muzzle StartVelocity (sum of |table values|). The fix scales it by
--                   (1/30)/dt above 30 FPS: compare with the 30 FPS value (flame-breath.md).
--   dust     any    with `take=<id>`: plays that take (a charge) and counts the charge dust effects Spyro's
--                   Blueprint spawns while charging on the ground. Value: effects per grounded second with
--                   CustomTimeDilation >= 0.5, the ones that emit. ~30 at 30 FPS and fixed, the framerate
--                   unfixed (charge-dust.md).
--   sand     LS305  a sand block (`block`, default B12) dropped onto the one below it: the lower one is
--                   switched off with its own ChangeState(false, 0.2, false, false), what a stomp calls, and
--                   Spyro stands beside them. Value: seconds until the upper one lands. 0.866 s at 30, 0.273
--                   at 320 unfixed (sheila-sand-blocks.md). The castle is put back (ChangeAll) afterwards.
--   nan      LS101  the gem thief's anim Blueprint Speed set to NaN; value: seconds until it is a number
--                   again (`secs`, default 2, is the limit: error when it never comes back). The fix heals it
--                   within ~0.25 s at every framerate (gem-thief-anim.md).
local cmd = require("lib.cmd")
local log = require("lib.log")
local util = require("lib.util")

local regress = {}
local NAN = 0 / 0

local function finite(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end
local function name(obj)
    local ok, n = pcall(function() return obj:GetFName():ToString() end)
    return ok and n or "?"
end
local function valid(obj) return obj ~= nil and obj:IsValid() end

-- Actors of a class whose name contains `want` (or all of them when want is nil).
local function actors(class, want)
    local list = {}
    for _, a in ipairs(FindAllOf(class) or {}) do
        if a:IsValid() then
            local n = name(a)
            if not n:match("^Default__") and (not want or n:find(want, 1, true)) then list[#list + 1] = a end
        end
    end
    table.sort(list, function(a, b) return name(a) < name(b) end)
    return list
end

-- Spyro next to a spot: `side` units along +X/+Y, `up` above, velocity cleared.
local function placeBeside(pawn, cmc, at, side, up)
    pawn:K2_TeleportTo({ X = at.X + side, Y = at.Y + side * 0.3, Z = at.Z + (up or 100) }, pawn:K2_GetActorRotation())
    if cmc and cmc:IsValid() then cmc.Velocity = { X = 0, Y = 0, Z = 0 } end
end

local measures = {}

-- ------------------------------------------------------------------ barrel
measures.barrel = function(ctx, args)
    local rock = actors("BP_LS314_PandaRock_C", args.rock or "PandaRock1")[1]
    if not rock then return nil, "no BP_LS314_PandaRock_C named " .. (args.rock or "PandaRock1") .. " (in LS314?)" end
    local secs = tonumber(args.secs) or 1
    placeBeside(ctx.pawn, ctx.cmc, rock:K2_GetActorLocation(), tonumber(args.side) or 350, 150)
    local st = { t = 0, phase = "settle", sum = 0, frames = 0 }
    return function(c)
        if not (valid(rock) and valid(rock.Capsule)) then return "error", "the rock was freed" end
        local dt = c.r and c.r.dt or 0
        st.t = st.t + dt
        if st.phase == "settle" then
            if st.t < 1.0 then return nil end -- the game puts near actors back to tick interval 0
            rock.Rolling = true
            rock:SetActorTickEnabled(true)
            st.phase, st.t, st.prev = "roll", 0, rock.Capsule.RelativeRotation.Yaw
            st.interval = rock:GetActorTickInterval()
            return nil
        end
        local yaw = rock.Capsule.RelativeRotation.Yaw
        st.sum = st.sum + math.abs(util.angleDiff(yaw, st.prev))
        st.prev, st.frames = yaw, st.frames + 1
        if st.t < secs then return nil end
        rock.Rolling = false
        local rate = st.sum / st.t
        return "done", string.format("value=%.1f deg/s over %.2f s, %d frames (%.1f deg/frame), tick interval %.3f, %s",
            rate, st.t, st.frames, st.sum / math.max(1, st.frames), st.interval or -1, name(rock))
    end
end

-- ------------------------------------------------------------------ laser
measures.laser = function(ctx, args)
    local lasers = actors("BP_LS321_RoofLaser_C")
    local laser = lasers[tonumber(args.laser) or 1]
    if not laser then return nil, string.format("roof laser %s not found (%d in the level; in LS321?)", tostring(args.laser or 1), #lasers) end
    local target = actors("BP_CES3354_ClubberRhynoc_C", args.target or "Moby98")[1]
    if not target then return nil, "no BP_CES3354_ClubberRhynoc_C named " .. (args.target or "Moby98") end
    local aim = laser.AimPoint
    if not valid(aim) then return nil, "laser has no AimPoint" end
    local hits = tonumber(args.hits) or 10
    local timeout = tonumber(args.secs) or 8
    placeBeside(ctx.pawn, ctx.cmc, target:K2_GetActorLocation(), tonumber(args.side) or 250, 100)
    local st = { t = 0, first = nil, startDamage = target.LaserDamage or 0 }
    local hit = {}
    return function(c)
        if not (valid(laser) and valid(target) and valid(aim)) then return "error", "the laser or its target was freed" end
        st.t = st.t + (c.r and c.r.dt or 0)
        if st.t < 1.0 then return nil end -- settle beside the target
        if not st.on then
            laser.LaserActive = true
            st.on = true
            st.startDamage = target.LaserDamage
        end
        util.clearHit(hit)
        aim:K2_SetActorLocation(target:K2_GetActorLocation(), false, hit, true)
        local damage = target.LaserDamage
        if not st.first and damage > st.startDamage then st.first = st.t end
        if st.first and damage >= hits then
            laser.LaserActive = false
            return "done", string.format("value=%.3f s from the first hit to LaserDamage %d (now %d), laser tick interval %.3f, target %.3f, %s -> %s",
                st.t - st.first, hits, damage, laser:GetActorTickInterval(), target:GetActorTickInterval(), name(laser), name(target))
        end
        if st.t > 1.0 + timeout then
            laser.LaserActive = false
            return "error", string.format("LaserDamage only reached %s in %.0f s (first hit %s)", tostring(damage), timeout, tostring(st.first))
        end
        return nil
    end
end

-- ------------------------------------------------------------------ druid
local DRUID_MONTAGE = "/CES1035_GreenDruid/Animations/Montages/AM_CES1035_GreenDruid_Casting_Up.AM_CES1035_GreenDruid_Casting_Up"
measures.druid = function()
    -- One lookup, in a level that has the druids: a miss is a single object-array walk, not a poll.
    local montage = StaticFindObject(DRUID_MONTAGE)
    if not valid(montage) then return nil, "AM_CES1035_GreenDruid_Casting_Up is not loaded (in LS114?)" end
    local notifies = montage.Notifies
    for i = 1, notifies:GetArrayNum() do
        local n = notifies[i]
        if n.NotifyName:ToString() == "Energize" then
            local link, offset = n.LinkValue, n.TriggerTimeOffset
            return function()
                return "done", string.format("value=%.5f Energize at LinkValue %.5f + offset %.5f", link + offset, link, offset)
            end
        end
    end
    return nil, "no Energize notify in the montage"
end

-- ------------------------------------------------------------------ flame
local FLAME = "/VFX_Spryo/Shared/Particles/Characters/Spyro/FlameThrower/PS_VFX_Flame_Breath.PS_VFX_Flame_Breath"
measures.flame = function(_, args)
    local secs = tonumber(args.secs) or 2 -- the fix's frame-time average settles after a cap change
    local t = 0
    return function(c)
        t = t + (c.r and c.r.dt or 0)
        if t < secs then return nil end
        local template = StaticFindObject(FLAME)
        if not valid(template) then return "error", "PS_VFX_Flame_Breath is not loaded" end
        local sum, tables = 0, 0
        local emitters = template.Emitters
        for i = 1, emitters:GetArrayNum() do
            local emitter = emitters[i]
            if emitter:IsValid() and emitter.EmitterName:ToString() == "hard_flames_velocity_muzzle" then
                local lods = emitter.LODLevels
                for j = 1, lods:GetArrayNum() do
                    local modules = lods[j].Modules
                    for k = 1, modules:GetArrayNum() do
                        local m = modules[k]
                        if m:IsValid() and m:GetClass():GetFName():ToString() == "ParticleModuleVelocity" then
                            local values = m.StartVelocity.Table.Values
                            for n = 1, values:GetArrayNum() do sum = sum + math.abs(values[n]) end
                            tables = tables + 1
                        end
                    end
                end
            end
        end
        if tables == 0 then return "error", "no hard_flames_velocity_muzzle velocity table" end
        return "done", string.format("value=%.4f sum of |StartVelocity| over %d table(s), avg frame %.2f ms", sum, tables,
            (c.r and c.r.dt or 0) * 1000)
    end
end

-- ------------------------------------------------------------------ dust
local replayFinished = nil
measures.dust = function(_, args)
    if not args.take then return nil, "dust needs take=<id> (a charge)" end
    local replay = require("tools.replay")
    if not regress.watching then
        regress.watching = true
        replay.onFinish(function(s) if replayFinished then replayFinished(s) end end)
    end
    local st = { spawns = 0, emitting = 0, ground = 0, maxDilation = 0, last = nil, finished = nil, seen = false, t = 0 }
    replayFinished = function(s) st.finished = s end
    replay.requestPlay(args.take)
    return function(c)
        st.t = st.t + (c.r and c.r.dt or 0)
        if st.finished then
            replayFinished = nil
            if st.finished.reason ~= "completed" then return "error", "replay " .. tostring(st.finished.reason) end
            if st.ground <= 0 then return "error", "no grounded charge frames" end
            return "done", string.format("value=%.1f emitting dust effects per grounded charge second (%d of %d spawns, %.2f s, dilation max %.2f) trace=%s",
                st.emitting / st.ground, st.emitting, st.spawns, st.ground, st.maxDilation, tostring(st.finished.path))
        end
        if replay.running() then st.seen = true elseif not st.seen and st.t > 10 then
            replayFinished = nil
            return "error", "the replay did not start"
        end
        local pawn, r = c.pawn, c.r
        if not (pawn and r and r.charging and r.mode == 1) then st.last = nil; return nil end
        st.ground = st.ground + r.dt
        local ok, effect = pcall(function() return pawn.Charge_GroundEffects end)
        if ok and valid(effect) then
            local address = effect:GetAddress()
            if address ~= st.last then
                st.spawns = st.spawns + 1
                local d = effect.CustomTimeDilation
                if d >= 0.5 then st.emitting = st.emitting + 1 end
                if d > st.maxDilation then st.maxDilation = d end
            end
            st.last = address
        end
        return nil
    end, nil, 600
end

-- ------------------------------------------------------------------ sand
measures.sand = function(ctx, args)
    local upper = actors("BP_LS305_SandBlock_C", args.block or "B12")[1]
    if not upper then return nil, "no BP_LS305_SandBlock_C named " .. (args.block or "B12") .. " (in LS305?)" end
    local lower = upper.Below
    if not valid(lower) then return nil, name(upper) .. " has no block below it" end
    local timeout = tonumber(args.secs) or 5
    placeBeside(ctx.pawn, ctx.cmc, lower:K2_GetActorLocation(), tonumber(args.side) or 300, 50)
    local st = { t = 0 }
    local function restore()
        for _, m in ipairs(FindAllOf("SheilaCastleManager_C") or {}) do
            if m:IsValid() and not name(m):match("^Default__") then pcall(function() m:ChangeAll(true, false, false) end) end
        end
    end
    return function(c)
        if not (valid(upper) and valid(lower)) then return "error", "a block was freed" end
        st.t = st.t + (c.r and c.r.dt or 0)
        if not st.dropped then
            if st.t < 1.0 then return nil end -- settle beside the blocks (near actors tick every frame)
            if not (lower.On and upper.On) then restore(); return "error", "the blocks are not both on (broken already?)" end
            st.z0 = upper:K2_GetActorLocation().Z
            lower:ChangeState(false, 0.2, false, false) -- what a stomp calls; sets the upper block falling
            st.dropped, st.t = true, 0
            if not upper.Falling then restore(); return "error", "the upper block did not start falling" end
            return nil
        end
        if upper.Falling and st.t < timeout then return nil end
        local z = upper:K2_GetActorLocation().Z
        local landed = not upper.Falling
        restore()
        if not landed then return "error", string.format("still falling after %.0f s", timeout) end
        return "done", string.format("value=%.3f s for %s to drop %.1f units onto %s", st.t, name(upper), st.z0 - z, name(lower))
    end
end

-- ------------------------------------------------------------------ nan
measures.nan = function(_, args)
    local anim = require("lib.anim")
    local thief = actors("BP_CES1012_GemThief_C", args.thief)[1]
    if not thief then return nil, "no BP_CES1012_GemThief_C (in LS101?)" end
    local instance = anim.instance(thief)
    if not valid(instance) then return nil, "the gem thief has no anim instance" end
    local limit = tonumber(args.secs) or 2
    local st = { t = 0 }
    instance.Speed = NAN
    return function(c)
        if not (valid(thief) and valid(instance)) then return "error", "the thief was freed" end
        st.t = st.t + (c.r and c.r.dt or 0)
        local speed = instance.Speed
        if finite(speed) then
            return "done", string.format("value=%.3f s until Speed was a number again (%.1f), %s", st.t, speed, name(thief))
        end
        if st.t > limit then return "done", string.format("value=%.3f s: Speed still not a number (no heal), %s", st.t, name(thief)) end
        return nil
    end
end

-- ------------------------------------------------------------------ camera
-- camrepro's cold preset (tools/camrepro.lua) run inside a replay of a take that only holds charge (no stick,
-- free camera): Spyro is held `gap` deg right of the camera until the charge starts, then turned right at
-- `rate` deg/s for `secs`. Value: |Spyro yaw - camera yaw| at the end. 33 deg at stick rate reached ~81-83
-- with FIX_STUCK_CAMERA off at 30 and ~315 FPS; with it the camera swings through (charge-turn-camera.md).
measures.camera = function(_, args)
    if not args.take then return nil, "camera needs take=<id> (charge held, no stick, free camera)" end
    local replay = require("tools.replay")
    if not regress.watching then
        regress.watching = true
        replay.onFinish(function(s) if replayFinished then replayFinished(s) end end)
    end
    local gap, rate, secs = tonumber(args.gap) or 33, tonumber(args.rate) or 130.8, tonumber(args.secs) or 3
    local st = { phase = "armed", t = 0, seen = false }
    replayFinished = function(s) st.finished = s end
    replay.requestPlay(args.take)
    local function setYaw(pawn, yaw)
        local rot = pawn:K2_GetActorRotation()
        pawn:K2_SetActorRotation({ Pitch = rot.Pitch, Yaw = yaw, Roll = rot.Roll }, false)
    end
    return function(c)
        local r, pawn = c.r, c.pawn
        if st.finished then
            replayFinished = nil
            if not st.result then return "error", "the charge never started or ended early (" .. tostring(st.finished.reason) .. ")" end
            return "done", st.result
        end
        if replay.running() then st.seen = true elseif not st.seen then
            st.wait = (st.wait or 0) + (r and r.dt or 0)
            if st.wait > 10 then replayFinished = nil; return "error", "the replay did not start" end
            return nil
        end
        if not (r and pawn and r.camYaw and r.yaw) or st.result then return nil end
        if st.phase == "armed" then
            if r.charging then
                st.phase, st.t, st.gap0 = "turning", 0, util.angleDiff(r.yaw, r.camYaw)
            else
                setYaw(pawn, r.camYaw + gap)
            end
            return nil
        end
        st.t = st.t + r.dt
        if not r.charging or st.t >= secs then
            st.result = string.format("value=%.1f deg between Spyro and the camera after %.2f s of turning at %.1f deg/s (gap %.1f at the charge start, camera rate %.1f deg/s%s)",
                math.abs(util.angleDiff(r.yaw, r.camYaw)), st.t, rate, st.gap0 or 0, r.camRate or 0, r.charging and "" or ", charge ended")
            return nil
        end
        setYaw(pawn, r.yaw + rate * r.dt)
        return nil
    end, nil, 300
end

-- ------------------------------------------------------------------ dragon
-- Fireworks Factory's segmented fire dragons, during a replay of `take` (one that starts the fight): the mean
-- horizontal distance between consecutive body segments (not head to first) on frames where the head moves
-- at `speed` (default 650) or more. 58-61 at 30 and fixed, ~13 unfixed at 144 (fire-dragon.md).
measures.dragon = function(_, args)
    if not args.take then return nil, "dragon needs take=<id> (one that starts the dragon fight)" end
    local replay = require("tools.replay")
    if not regress.watching then
        regress.watching = true
        replay.onFinish(function(s) if replayFinished then replayFinished(s) end end)
    end
    local minSpeed = tonumber(args.speed) or 650
    local st = { links = 0, sum = 0, frames = 0, prev = {}, heads = nil, t = 0, seen = false, nextLook = 0 }
    replayFinished = function(s) st.finished = s end
    replay.requestPlay(args.take)
    return function(c)
        local dt = c.r and c.r.dt or 0
        st.t = st.t + dt
        if st.finished then
            replayFinished = nil
            if st.links == 0 then return "error", string.format("no dragon frame at speed %d+ (%s)", minSpeed, tostring(st.finished.reason)) end
            return "done", string.format("value=%.1f mean horizontal segment link over %d frames (%d links) trace=%s",
                st.sum / st.links, st.frames, st.links, tostring(st.finished.path))
        end
        if replay.running() then st.seen = true elseif not st.seen then
            if st.t > 10 then replayFinished = nil; return "error", "the replay did not start" end
            return nil
        end
        if (not st.heads or #st.heads == 0) and st.t >= st.nextLook then
            st.heads, st.nextLook = actors("BP_CBS3012_FireDragon_C"), st.t + 1 -- once a second until found
        end
        if dt <= 0 then return nil end
        for _, head in ipairs(st.heads or {}) do
            if valid(head) then
                local loc = head:K2_GetActorLocation()
                local key = head:GetAddress()
                local p = st.prev[key]
                st.prev[key] = loc
                if p and math.sqrt((loc.X - p.X) ^ 2 + (loc.Y - p.Y) ^ 2 + (loc.Z - p.Z) ^ 2) / dt >= minSpeed then
                    local segs, last = head.BodySegments, nil
                    for i = 1, segs:GetArrayNum() do
                        local seg = segs[i]
                        if seg:IsValid() and seg.IsAlive_0 then
                            local s = seg:K2_GetActorLocation()
                            if last then
                                st.sum = st.sum + math.sqrt((s.X - last.X) ^ 2 + (s.Y - last.Y) ^ 2)
                                st.links = st.links + 1
                            end
                            last = s
                        end
                    end
                    st.frames = st.frames + 1
                end
            end
        end
        return nil
    end, nil, 900
end

-- ------------------------------------------------------------------ gulp
-- Gulp's Overlook, on a freshly loaded level (the suite travels away and back first: a probe reset leaves the
-- fight broken). W held and Space tapped as real keys to start the fight, then Gulp's ground speed from his
-- positions for `secs` (default 30). Value: his top speed over every move from a standstill. 196-442 at 30,
-- 178-419 fixed at ~400, never past 141 unfixed (npc-stalls.md). An error when a move reaches 90% of its top
-- within 0.1 s (the first version of the fix launched him: t90 0.00).
measures.gulp = function(_, args)
    local gulp = actors("BP_CBS2002_Gulp_C")[1]
    if not gulp then return nil, "no BP_CBS2002_Gulp_C (in LS219?)" end
    local realkeys = require("lib.realkeys")
    realkeys.start()
    local secs = tonumber(args.secs) or 30
    local W = 0x57
    local st = { t = 0, phase = "keys", moves = {}, prev = nil, top = 0, dist = 0 }
    local move = nil
    return function(c)
        if not valid(gulp) then realkeys.up(W); return "error", "Gulp was freed" end
        local dt = c.r and c.r.dt or 0
        st.t = st.t + dt
        if st.phase == "keys" then
            if not realkeys.ready() then
                if st.t > 10 then return "error", "the key helper never got ready" end
                return nil
            end
            if not st.down then realkeys.down(W); st.down, st.t = true, 0 end
            if st.t > (st.nextTap or 0.3) then realkeys.tap(realkeys.SPACE); st.nextTap = (st.nextTap or 0.3) + 0.4 end
            if st.t >= 1.5 then realkeys.up(W); st.phase, st.t = "watch", 0 end
            return nil
        end
        local p = gulp:K2_GetActorLocation()
        if st.prev and dt > 0 then
            local dx, dy = p.X - st.prev.X, p.Y - st.prev.Y
            local d = math.sqrt(dx * dx + dy * dy)
            local speed = d / dt
            st.dist = st.dist + d
            if speed > st.top then st.top = speed end
            if not move and speed > 20 then
                move = { start = st.t, top = speed, samples = { { st.t, speed } } }
            elseif move then
                if speed < 5 then
                    st.moves[#st.moves + 1] = move
                    move = nil
                else
                    if speed > move.top then move.top = speed end
                    move.samples[#move.samples + 1] = { st.t, speed }
                end
            end
        end
        st.prev = p
        if st.t < secs then return nil end
        if move then st.moves[#st.moves + 1] = move end
        local tops, minT90, launched = {}, math.huge, false
        for _, m in ipairs(st.moves) do
            if m.top > 100 and #m.samples > 2 then
                for _, s in ipairs(m.samples) do
                    if s[2] >= 0.9 * m.top then
                        local t90 = s[1] - m.start
                        if t90 < minT90 then minT90 = t90 end
                        if t90 < 0.1 and m.top > 400 then launched = true end
                        break
                    end
                end
                tops[#tops + 1] = string.format("%.0f", m.top)
            end
        end
        local text = string.format("top %.1f units/s over %d moves (tops %s), shortest t90 %s s, walked %.0f units in %.0f s",
            st.top, #st.moves, table.concat(tops, " "), minT90 < math.huge and string.format("%.2f", minT90) or "-", st.dist, secs)
        if launched then return "error", "launched (a move at full speed within 0.1 s): " .. text end
        return "done", "value=" .. string.format("%.1f ", st.top) .. text
    end, nil, secs + 60
end

-- ------------------------------------------------------------------ readjust
-- Sunrise Spring head-bash rock (`Boulder`) and its egg: the suite resets them first (egg-reset ... save, then
-- a level load). Spyro is put 120 units behind the rock along the camera, walks 0.15 s, jumps and head-bashes
-- (FaceTop) at the apex; the quest then walks him to (115.6, -1.8) from the rock. The walk-and-jump approach
-- missed the rock at 320 FPS (2026-12-13), so after the settle he is dropped from `dz` (200) above the rock,
-- `back` (20) units behind its centre, and bashes once falling. Value: seconds from the head
-- bash until he is within 30 units of that spot. ~1.0 s after the break at 30 (+ the drop), ~1.25-1.5 fixed,
-- ~5.5 unfixed (s3-reports-2026-11.md).
measures.readjust = function(ctx, args)
    local rock = actors("BP_S2_TreasureChest_HeadbashRock_C", args.rock or "Boulder")[1]
    if not rock then return nil, "no head-bash rock named " .. (args.rock or "Boulder") .. " (in LS301?)" end
    local input = require("lib.input")
    local at = rock:K2_GetActorLocation()
    local yaw = ctx.pc:GetControlRotation().Yaw
    local rad = math.rad(yaw)
    ctx.pawn:K2_TeleportTo({ X = at.X - 120 * math.cos(rad), Y = at.Y - 120 * math.sin(rad), Z = at.Z + 60 }, { Pitch = 0, Yaw = yaw, Roll = 0 })
    if ctx.cmc then ctx.cmc.Velocity = { X = 0, Y = 0, Z = 0 } end
    local target = { X = at.X + 115.6, Y = at.Y - 1.8 }
    local timeout = tonumber(args.secs) or 12
    local st = { phase = "settle", t = 0 }
    local function faceTop(pawn, pc, down)
        local comp = input.component(pawn, pc)
        if comp then pcall(function() comp:InputAction_FaceTop(down) end) end
    end
    return function(c)
        local pawn, pc, r = c.pawn, c.pc, c.r
        if not (pawn and r) then return nil end
        st.t = st.t + r.dt
        if st.phase == "settle" then
            if st.t < 1.0 then return nil end
            local back, dz = tonumber(args.back) or 20, tonumber(args.dz) or 200
            pawn:K2_TeleportTo({ X = at.X - back * math.cos(rad), Y = at.Y - back * math.sin(rad), Z = at.Z + dz }, { Pitch = 0, Yaw = yaw, Roll = 0 })
            if c.cmc then c.cmc.Velocity = { X = 0, Y = 0, Z = 0 } end
            st.phase, st.t = "drop", 0
        elseif st.phase == "drop" then
            if st.t > 0.1 and r.vz and r.vz < 0 and r.mode ~= 1 then
                faceTop(pawn, pc, true); st.phase, st.t, st.bashT = "bash", 0, 0
            elseif st.t > 2 then input.clear(pawn, pc); return "error", "not falling within 2 s of the drop" end
        elseif st.phase == "bash" then
            faceTop(pawn, pc, false); st.phase = "walkoff"
        end
        if st.phase ~= "settle" and st.phase ~= "walkoff" then input.apply(pawn, pc) end
        if st.phase == "walkoff" then
            local p = pawn:K2_GetActorLocation()
            local d = math.sqrt((p.X - target.X) ^ 2 + (p.Y - target.Y) ^ 2)
            if d <= 30 then
                input.clear(pawn, pc)
                return "done", string.format("value=%.3f s from the head bash to the quest spot (%.1f units off), rock %s",
                    st.t, d, valid(rock) and "still there" or "gone")
            end
            if st.t > timeout then
                input.clear(pawn, pc)
                return "error", string.format("not at the quest spot after %.0f s (%.0f units off, at %.0f,%.0f from the rock)",
                    timeout, d, p.X - at.X, p.Y - at.Y)
            end
        end
        return nil
    end, nil, timeout + 30
end

cmd.register("regress", function(ctx, args)
    local which = args[1]
    local fn = which and measures[which]
    if not fn then
        local list = {}
        for k in pairs(measures) do list[#list + 1] = k end
        table.sort(list)
        return "error", "regress <" .. table.concat(list, "|") .. "> [key=value ...]"
    end
    local poll, why, timeout = fn(ctx, args)
    if not poll then return "error", why end
    log("regress %s started", which)
    return "started", "measuring " .. which, function(c)
        local status, text = poll(c)
        if status then log("regress %s %s: %s", which, status, tostring(text)) end
        return status, text
    end, timeout or 60
end, { pawn = true, help = "regress <barrel|laser|druid|flame|dust|sand|nan|camera|dragon|gulp|readjust> [key=value] - one regression measurement (tools/regress.lua, docs/regressions.md)" })

return regress
