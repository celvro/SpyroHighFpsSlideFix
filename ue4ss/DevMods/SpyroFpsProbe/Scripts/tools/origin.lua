-- World-origin rebasing experiment (docs/findings/origin-recenter.md). Command-channel verbs only, no keys:
--
--   origin                     the world origin and Spyro's position
--   origin level               rebase the world onto the current level's LevelTransform (x, y; z stays 0)
--   origin set <x> <y> [z]     rebase onto an absolute point (integers; UWorld::OriginLocation is an FIntVector)
--   origin reset               back to (0, 0, 0)
--   originreport               what a rebase can break, now: Spyro's mode and floor, the camera, every
--                              character's distance from Spyro and how many are falling
--   origincheck [walk=1.5]
--                              the whole step 1 check in one command (started/done): characters watched
--                              for 3 s, the rebase, watched again for 3 s, then Spyro walks forward for
--                              `walk` seconds and stops. Answers with one line of measurements per phase.
--   originfollow [on|off]      keep the world rebased onto Spyro's level, back at zero while any level
--                              streams (a plain rebase breaks every level streamed in after it); counters
--
-- UGameplayStatics::SetWorldOriginLocation only *requests* the move (UWorld::RequestNewWorldOrigin); the
-- world applies it at the start of its next tick (SetNewWorldOrigin), shifting every loaded level's actors,
-- the physics scene and the navigation data by the difference. LevelTransform on the streaming levels is
-- not changed, so lib/levels.lua subtracts the origin when it works out level-relative positions.
local UEHelpers = require("UEHelpers")
local cmd = require("lib.cmd")
local input = require("lib.input")
local levels = require("lib.levels")
local util = require("lib.util")

local tryCall = util.tryCall

local origin = {}

local MODES = { [0] = "none", "walk", "navwalk", "fall", "swim", "fly", "custom" }

local function statics() return UEHelpers.GetGameplayStatics() end

local function getOrigin(pawn)
    return levels.worldOrigin(pawn) or { X = 0, Y = 0, Z = 0 }
end

local function fmtVec(v) return string.format("%.3f,%.3f,%.3f", v.X, v.Y, v.Z) end

local function request(pawn, x, y, z)
    local target = { X = math.floor(x + 0.5), Y = math.floor(y + 0.5), Z = math.floor((z or 0) + 0.5) }
    statics():SetWorldOriginLocation(pawn, target)
    return target
end

-- The current level's LevelTransform translation as stored (not rebased).
local function levelPlacement(pawn)
    local level, rel = levels.current(pawn)
    if not rel then return level, nil end
    local o = getOrigin(pawn)
    return level, { X = rel.X + o.X, Y = rel.Y + o.Y, Z = 0 }
end

local function loc(actor)
    local l = actor:K2_GetActorLocation()
    return { X = l.X, Y = l.Y, Z = l.Z }
end

local function dist(a, b)
    return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
end

-- Spyro, the camera and every other character, by name (names are stable within a load).
local function snapshot(pawn, pc)
    local s = { spyro = loc(pawn), chars = {}, origin = getOrigin(pawn) }
    local cmc = pawn.CharacterMovement
    s.mode = cmc.MovementMode
    local v = cmc.Velocity
    s.speed = math.sqrt(v.X * v.X + v.Y * v.Y)
    s.cam = tryCall("PlayerCameraManager:GetCameraLocation", function()
        local c = pc.PlayerCameraManager:GetCameraLocation()
        return { X = c.X, Y = c.Y, Z = c.Z }
    end)
    local all = FindAllOf("Character") or {}
    for _, c in ipairs(all) do
        if c:IsValid() and c:GetAddress() ~= pawn:GetAddress() then
            local ok, entry = pcall(function()
                local m = c.CharacterMovement
                return { pos = loc(c), mode = m:IsValid() and m.MovementMode or -1 }
            end)
            if ok then s.chars[c:GetFName():ToString()] = entry end
        end
    end
    return s
end

local function median(list)
    if #list == 0 then return 0 end
    table.sort(list)
    return list[(#list + 1) // 2]
end

-- How characters moved between two snapshots, after taking `shift` (new origin - old) off the first.
local function compare(a, b, shift)
    shift = shift or { X = 0, Y = 0, Z = 0 }
    local moves, n, falling, far = {}, 0, 0, 0
    local worst, worstName = 0, "-"
    for name, ca in pairs(a.chars) do
        local cb = b.chars[name]
        if cb then
            n = n + 1
            local expect = { X = ca.pos.X - shift.X, Y = ca.pos.Y - shift.Y, Z = ca.pos.Z - shift.Z }
            local d = dist(expect, cb.pos)
            moves[#moves + 1] = d
            if d > worst then worst, worstName = d, name end
            if d > 500 then far = far + 1 end
            if cb.mode == 3 then falling = falling + 1 end
        end
    end
    local spyroExpect = { X = a.spyro.X - shift.X, Y = a.spyro.Y - shift.Y, Z = a.spyro.Z - shift.Z }
    return string.format("chars=%d median=%.2f max=%.1f (%s) over500=%d falling=%d spyroMoved=%.2f spyroMode=%s",
        n, median(moves), worst, worstName, far, falling, dist(spyroExpect, b.spyro), MODES[b.mode] or tostring(b.mode))
end

local function camDist(s)
    return s.cam and string.format("%.1f", dist(s.cam, s.spyro)) or "?"
end

function origin.report(pawn, pc)
    local s = snapshot(pawn, pc)
    local level, rel = levels.current(pawn)
    local ds, falling, near = {}, 0, 0
    for _, c in pairs(s.chars) do
        local d = dist(c.pos, s.spyro)
        ds[#ds + 1] = d
        if d < 30000 then near = near + 1 end
        if c.mode == 3 then falling = falling + 1 end
    end
    return string.format("origin=%s level=%s rel=%s spyro=%s mode=%s speed=%.1f cam=%s chars=%d within30000=%d falling=%d medianDist=%.0f",
        fmtVec(s.origin), tostring(level),
        rel and string.format("%.1f,%.1f", s.spyro.X - rel.X, s.spyro.Y - rel.Y) or "?",
        fmtVec(s.spyro), MODES[s.mode] or tostring(s.mode), s.speed, camDist(s), #ds, near, falling, median(ds))
end

cmd.register("origin", function(ctx, args)
    local pawn = ctx.pawn
    local sub = args[1] and args[1]:lower() or "get"
    local before = getOrigin(pawn)
    local target
    if sub == "get" then
        return "ok", string.format("origin=%s spyro=%s", fmtVec(before), fmtVec(loc(pawn)))
    elseif sub == "level" then
        local level, placement = levelPlacement(pawn)
        if not placement then return "error", "no LevelTransform for " .. tostring(level) end
        target = request(pawn, placement.X, placement.Y, 0)
    elseif sub == "set" then
        local x, y, z = tonumber(args[2]), tonumber(args[3]), tonumber(args[4] or "0")
        if not x or not y then return "error", "usage: origin set <x> <y> [z]" end
        target = request(pawn, x, y, z)
    elseif sub == "reset" then
        target = request(pawn, 0, 0, 0)
    else
        return "error", "usage: origin [get|level|set x y [z]|reset]"
    end
    local spyro0 = loc(pawn)
    local frames = 0
    return "started", "requested " .. fmtVec(target), function(c)
        frames = frames + 1
        if not c.pawn then return nil end
        local now = getOrigin(c.pawn)
        if now.X == target.X and now.Y == target.Y and now.Z == target.Z then
            return "done", string.format("origin %s -> %s after %d poll(s); spyro %s -> %s",
                fmtVec(before), fmtVec(now), frames, fmtVec(spyro0), fmtVec(loc(c.pawn)))
        end
        if frames > 300 then
            return "error", string.format("origin still %s after %d polls (requested %s)", fmtVec(now), frames, fmtVec(target))
        end
    end, 30
end, { pawn = true, help = "origin [get|level|set x y [z]|reset] - rebase the world origin (tools/origin.lua)" })

-- ---------------------------------------------------------------- follow mode
-- A rebased world breaks every level streamed in afterwards: UE 4.19 offsets a newly added level by the
-- world origin only through WorldComposition, which this game does not use, so the level's actors come in
-- at their LevelTransform as if the origin were zero (measured: all 45 characters ~424,000 units away
-- after a probe reload in a rebased Cloud Temples). So follow mode goes back to (0, 0, 0) while any
-- streaming level is on its way in or out, and rebases onto the level Spyro is in once streaming has been
-- quiet for QUIET seconds. The scan is every frame (a hidden level that is already loaded can be made
-- visible in one tick). Counters go into the `origin follow` answer.
local QUIET = 0.2
local follow = { on = false, quietSince = nil, toZero = 0, toLevel = 0, scanTime = 0, scans = 0 }

local function streamingPending(world)
    local pending = false
    world.StreamingLevels:ForEach(function(_, element)
        if pending then return end
        local sl = element:get()
        if not sl:IsValid() then return end
        local wantVisible, wantLoaded = sl.bShouldBeVisible, sl.bShouldBeLoaded
        local visible = sl:IsLevelVisible()
        if wantVisible ~= visible then pending = true return end
        if wantLoaded and not sl:IsLevelLoaded() then pending = true end
    end)
    return pending
end

function origin.update(pc, pawn)
    if not follow.on then return end
    local t0 = os.clock()
    local world = pc:GetWorld()
    if not world:IsValid() then return end
    local pending = streamingPending(world)
    local o = getOrigin(pc)
    if pending then
        follow.quietSince = nil
        if o.X ~= 0 or o.Y ~= 0 or o.Z ~= 0 then
            if follow.last ~= "zero" then follow.toZero, follow.last = follow.toZero + 1, "zero" end
            request(pc, 0, 0, 0)
        end
    elseif pawn then
        follow.quietSince = follow.quietSince or os.clock()
        if os.clock() - follow.quietSince >= QUIET then
            local _, placement = levelPlacement(pawn)
            if placement and (o.X ~= math.floor(placement.X + 0.5) or o.Y ~= math.floor(placement.Y + 0.5)) then
                if follow.last ~= "level" then follow.toLevel, follow.last = follow.toLevel + 1, "level" end
                request(pc, placement.X, placement.Y, 0)
            end
        end
    end
    follow.scanTime, follow.scans = follow.scanTime + (os.clock() - t0), follow.scans + 1
end

cmd.register("originfollow", function(ctx, args)
    local v = args[1] and args[1]:lower()
    if v == "on" then follow.on, follow.quietSince = true, nil
    elseif v == "off" then follow.on = false end
    return "ok", string.format("follow=%s toZero=%d toLevel=%d scans=%d avgScan=%.3f ms", tostring(follow.on),
        follow.toZero, follow.toLevel, follow.scans, follow.scans > 0 and follow.scanTime / follow.scans * 1000 or 0)
end, { help = "originfollow [on|off] - keep the world rebased onto Spyro's level, at zero while levels stream (tools/origin.lua)" })

cmd.register("originreport", function(ctx)
    return "ok", origin.report(ctx.pawn, ctx.pc)
end, { pawn = true, help = "originreport - Spyro, camera and characters after a world rebase (tools/origin.lua)" })

-- The step-1 check as one started command (see the header).
cmd.register("origincheck", function(ctx, args)
    local walk = tonumber(args.walk) or 1.5
    local phase, t0, out = "watch0", os.clock(), {}
    local s0 = snapshot(ctx.pawn, ctx.pc)
    local s1, s2, shift, walkStart, walkMinZ, walkMaxZ, stopT
    local function line(fmt, ...) out[#out + 1] = string.format(fmt, ...) end
    line("before: %s", origin.report(ctx.pawn, ctx.pc))
    return "started", "origincheck running", function(c)
        local pawn, pc = c.pawn, c.pc
        if not pawn then return nil end
        local t = os.clock() - t0
        if phase == "watch0" and t >= 3 then
            s1 = snapshot(pawn, pc)
            line("3 s unshifted: %s cam=%s", compare(s0, s1), camDist(s1))
            local _, placement = levelPlacement(pawn)
            if not placement then return "error", "no level placement" end
            request(pawn, placement.X, placement.Y, 0)
            phase, t0 = "shifting", os.clock()
        elseif phase == "shifting" then
            local o = getOrigin(pawn)
            if o.X ~= s1.origin.X or o.Y ~= s1.origin.Y then
                s2 = snapshot(pawn, pc)
                shift = { X = o.X - s1.origin.X, Y = o.Y - s1.origin.Y, Z = o.Z - s1.origin.Z }
                line("shift %s after %.3f s: %s cam=%s", fmtVec(shift), t, compare(s1, s2, shift), camDist(s2))
                phase, t0 = "watch1", os.clock()
            elseif t > 5 then
                return "error", table.concat(out, " | ") .. " | origin never changed"
            end
        elseif phase == "watch1" and t >= 3 then
            local s3 = snapshot(pawn, pc)
            line("3 s shifted: %s cam=%s", compare(s2, s3), camDist(s3))
            s2 = s3
            input.hold({ leftY = 1 })
            walkStart, walkMinZ, walkMaxZ = loc(pawn), math.huge, -math.huge
            phase, t0 = "walk", os.clock()
        elseif phase == "walk" then
            input.apply(pawn, pc)
            local p = loc(pawn)
            walkMinZ, walkMaxZ = math.min(walkMinZ, p.Z), math.max(walkMaxZ, p.Z)
            if t >= walk then
                local cm = pawn.CharacterMovement
                local v = cm.Velocity
                line("walk %.1f s: moved %.1f, z %.2f..%.2f, speed %.1f, mode %s, pos %s", walk,
                    dist(walkStart, p), walkMinZ - walkStart.Z, walkMaxZ - walkStart.Z,
                    math.sqrt(v.X * v.X + v.Y * v.Y), MODES[cm.MovementMode] or "?", fmtVec(p))
                input.clear(pawn, pc)
                phase, t0 = "stop", os.clock()
            end
        elseif phase == "stop" then
            local v = pawn.CharacterMovement.Velocity
            local sp = math.sqrt(v.X * v.X + v.Y * v.Y)
            if sp < 0.01 and not stopT then stopT = t end
            if t >= 2 then
                line("release: %s after 2 s speed %.2f; %s", stopT and string.format("stopped in %.3f s", stopT) or "never stopped",
                    sp, origin.report(pawn, pc))
                return "done", table.concat(out, " | ")
            end
        end
        return nil
    end, 60
end, { pawn = true, help = "origincheck [walk=<s>] - watch, rebase onto the level, watch, walk, stop (tools/origin.lua)" })

return origin
