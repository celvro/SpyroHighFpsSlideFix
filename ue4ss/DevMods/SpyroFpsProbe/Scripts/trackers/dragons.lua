-- Fireworks Factory's segmented fire dragons; docs/findings/fire-dragon.md.
--   "dragon"  once a second per dragon: head speed, live and managed (bAlive off) segments, link distances, lag next to its predictions
local log = require("lib.log")
local util = require("lib.util")

local vecDist, lookupDue = util.vecDist, util.lookupDue

local DRAGON_REPORT_INTERVAL = 1.0 -- seconds of game time per dragon line
local DRAGON_MIN_SPEED = 100       -- slower head frames are left out of the lag average

local dragons = { CLASS = "BP_CBS3012_FireDragon_C" }

local heads = {}
local lookup = { lookups = 1, nextLookup = 0 }
local classSeen = false
local stats = {} -- head address -> accumulated dragon line values
local errorLogged = false

-- Seconds a segment trails a steady leader when MoveUpdate gets `delta` once per frame: it keeps (1 - 4 * delta)^2 per call.
local function dragonTrail(dt, delta)
    local keep = (1 - 4 * delta) ^ 2
    return dt * keep / (1 - keep)
end

local function newStats(loc, time)
    return { prevLoc = loc, start = time, frames = 0, dtSum = 0, speedSum = 0, links = 0, linkSum = 0,
             linkHSum = 0, firstSum = 0, bodySum = 0, lagSum = 0, lagFrames = 0, segments = 0, managed = 0 }
end

local function logDragon(s, name)
    local lag = s.lagFrames > 0 and s.lagSum / s.lagFrames or 0 / 0
    local avgDt = s.dtSum / s.frames
    log("dragon %s: fps %.1f, speed %.1f, segments %d (managed %d), link %.1f (horiz %.1f, first %.1f), body %.1f, lag %.4f s/link (30 FPS 0.1006, unfixed here %.4f)",
        name, s.frames / s.dtSum, s.speedSum / s.frames, s.segments, s.managed, s.linkSum / math.max(s.links, 1),
        s.linkHSum / math.max(s.links, 1), s.firstSum / s.frames, s.bodySum / s.frames, lag,
        dragonTrail(avgDt, math.max(avgDt, 0.033)))
end

local function update(time, dt)
    if lookupDue(lookup, time) then heads = FindAllOf(dragons.CLASS) or {} end
    if dt <= 0 then return end
    for _, head in ipairs(heads) do
        if head:IsValid() and not head.bIsDead then
            local address = head:GetAddress()
            local loc = head:K2_GetActorLocation()
            local s = stats[address]
            if not s or not s.prevLoc then
                stats[address] = newStats(loc, time)
            else
                local speed = vecDist(loc, s.prevLoc) / dt
                s.prevLoc = loc
                local leaderLoc, segments, managed, links, linkSum, body = loc, 0, 0, 0, 0, 0
                local first = 0
                local bodySegments = head.BodySegments
                for i = 1, bodySegments:GetArrayNum() do
                    local segment = bodySegments[i]
                    if segment:IsValid() and segment.IsAlive_0 then
                        local segLoc = segment:K2_GetActorLocation()
                        local link, linkH = vecDist(segLoc, leaderLoc)
                        if segments == 0 then first = link end
                        segments = segments + 1
                        if not segment.DragonSineMovement.bAlive then managed = managed + 1 end
                        links = links + 1
                        linkSum = linkSum + link
                        s.linkHSum = s.linkHSum + linkH
                        body = body + link
                        leaderLoc = segLoc
                    end
                end
                if segments > 0 then
                    s.frames = s.frames + 1
                    s.dtSum = s.dtSum + dt
                    s.speedSum = s.speedSum + speed
                    s.links = s.links + links
                    s.linkSum = s.linkSum + linkSum
                    s.firstSum = s.firstSum + first
                    s.bodySum = s.bodySum + body
                    s.segments, s.managed = segments, managed
                    if speed >= DRAGON_MIN_SPEED then
                        s.lagSum = s.lagSum + linkSum / links / speed
                        s.lagFrames = s.lagFrames + 1
                    end
                end
                if time - s.start >= DRAGON_REPORT_INTERVAL then
                    if s.frames > 0 then
                        local name = head:GetFName():ToString()
                        logDragon(s, name:find("Purple") and "purple" or name:find("Red") and "red" or name)
                    end
                    stats[address] = newStats(loc, time)
                end
            end
        end
    end
end

function dragons.update(time, dt)
    local ok, err = pcall(update, time, dt)
    if not ok and not errorLogged then
        errorLogged = true
        log("fire dragon stats error: %s", tostring(err))
    end
end

function dragons.classLoaded()
    lookup.lookups, lookup.nextLookup, classSeen = util.NEW_OBJECT_LOOKUPS, 0, true
end

function dragons.pawnChanged()
    if classSeen then lookup.lookups, lookup.nextLookup = util.NEW_OBJECT_LOOKUPS, 0 end
end

return dragons
