-- Playing a stop once he is on it. Phases "settle", "approach", "verify", "play" and "dead"; finish() leaves "next" or "held".
-- Also writes autotest_deaths.txt, autotest_nohit.txt and autotest_kills.txt, a line per event.
local anim = require("lib.anim")
local igc = require("lib.igc")
local input = require("lib.input")
local invuln = require("lib.invuln")
local log = require("lib.log")
local paths = require("lib.paths")
local subworld = require("lib.subworld")
local arrive = require("tools.worldtour.arrive")
local drive = require("tools.worldtour.drive")
local plan = require("tools.worldtour.plan")
local samples = require("tools.worldtour.samples")
local scripts = require("tools.worldtour.scripts")
local kill = require("tools.worldtour.kill")

local play = {}

local SETTLE = 1.0   -- seconds standing still after the teleport, before the script starts
local SETTLE_MAX = 4.0 -- but a fall from the teleport is given this long to land before the stop is dropped
local APPROACH_MAX = 6.0   -- seconds of walking at the target before he is put next to it instead
local APPROACH_STALL = 1.0 -- told to walk and not moving for this long: the same
local APPROACH_FACING = 12 -- degrees off the target he may face and still be counted as lined up
local PLACED_DISTANCE = 300 -- how far off the spot he may still be and be counted as placed on it
local FELL_HEIGHT = 90 -- below the stop AND falling: put him back before the water kills him
local DEATH_SETTLE = 1.0    -- seconds on his feet again after a death before the run carries on
local VERIFY_SECONDS = 0.6 -- pushing forward at the next stop, to see whether he is still held
local LOST_HEIGHT = 1000   -- drop from the stop that means he is out of the level, not playing the script
local LOST_DISTANCE = 5000 -- and the same sideways (a respawn puts him at the level entrance)
local LOCKED_SECONDS = 2.0 -- held forward for this long without moving: the game has taken input away
-- Units behind him (gameplay is about 150): further out, with no input, the game is playing a cinematic, whatever igc.active says.
local CINEMATIC_CAM_DIST = 600
local TALK_SECONDS = 25.0  -- longest a stop waits for a conversation it started to finish
local SUBWORLD_SECONDS = 12.0 -- how long to play as whoever a subworld handed the controller to
local DEATHS = paths.modDir .. "\\autotest_deaths.txt"
local NOHIT = paths.modDir .. "\\autotest_nohit.txt"
local HIT_WORDS = { "hit", "death", "dead", "die", "flamed", "burn", "damage", "stun", "knock", "charged" }
local HIT_CHECK = 0.1 -- seconds between looks at the target: each is several reflection calls

-- The target's health attribute set, or nil. FindAllOf walks every object: call once per stop.
local function healthSetOf(actor)
    local address = actor:GetAddress()
    for _, set in ipairs(FindAllOf("PhasmidHealthSystemAttributeSet") or {}) do
        local ok, outer = pcall(function() return set:GetOuter():GetAddress() end)
        if ok and outer == address then return set end
    end
    return nil
end

local function healthOf(set)
    if not (set and set:IsValid()) then return nil end
    local ok, value = pcall(function() return set.HealthCurrent end)
    if not ok then return nil end
    if type(value) == "number" then return value end
    local okValue, current = pcall(function() return value.CurrentValue end)
    return okValue and type(current) == "number" and current or nil
end

local function hitWord(text)
    text = text:lower()
    for _, word in ipairs(HIT_WORDS) do
        if text:find(word, 1, true) then return true end
    end
    return false
end

local function watchHit(run, r)
    if run.hit or not run.hitWatch then return end
    run.hitNext = (run.hitNext or 0) - r.dt
    if run.hitNext > 0 then return end
    run.hitNext = HIT_CHECK
    local target = run.target
    if not (target and pcall(function() return target:IsValid() end) and target:IsValid()) then
        run.hit = "killed (the actor is gone)"
        return
    end
    local distance = drive.targetDistance(run, r)
    if distance and distance < (run.hitClosest or math.huge) then run.hitClosest = distance end
    local okLoc, loc = pcall(function() return target:K2_GetActorLocation() end)
    if okLoc then run.hitApart = loc.Z - r.z end
    local health = healthOf(run.hitSet)
    if health and run.hitHealth and health < run.hitHealth then
        run.hit = string.format("damaged (health %.0f to %.0f)", run.hitHealth, health)
        return
    end
    local state = anim.state(target)
    local now = state.enemyState .. " " .. state.montage
    if now ~= run.hitStart and hitWord(now) then run.hit = "reacted (" .. now .. ")" end
end

local function reportHit(run)
    if not run.hitWatch then return end
    local entry = run.step.entry
    if run.hit then
        run.dirty = true -- arrive.lua puts the enemies back before the next stop aimed at one
        log("autotest: %s stop %d (%s, %s) hit its target: %s", entry.stop.level, entry.id,
            entry.stop.script, entry.stop.note, run.hit)
    else
        local line = string.format("%s stop %d %s %s at %d FPS: NOT HIT in %.1f s (%.1f s walking in, closest %.0f units, %s)",
            entry.stop.level, entry.id, entry.stop.script, entry.stop.note, run.step.cap,
            (run.elapsed or 0) + (run.approachFor or 0), run.approachFor or 0, run.hitClosest or -1,
            run.hitApart and string.format("target %.0f units %s him", math.abs(run.hitApart), run.hitApart > 0 and "above" or "below") or "height unknown")
        log("autotest: %s -- flagged in autotest_nohit.txt", line)
        local file = io.open(NOHIT, "a")
        if file then
            file:write(os.date("%Y-%m-%d %H:%M:%S") .. " " .. line .. "\n")
            file:close()
        end
    end
    run.hitWatch, run.hit, run.hitHealth, run.hitStart, run.hitClosest, run.hitNext = nil, nil, nil, nil, nil, nil
    run.hitSet = nil
end

-- Seconds a kill is played on, so the samples catch the death state.
local KILL_LINGER = 1.5
local KILLS = paths.modDir .. "\\autotest_kills.txt"

local function killWatch(run, r)
    if not run.step.entry.stop.killPlan or run.killedAt then return end
    run.killNext = (run.killNext or 0) - r.dt
    if run.killNext > 0 then return end
    run.killNext = HIT_CHECK
    local target = run.target
    if not (target and pcall(function() return target:IsValid() end) and target:IsValid()) then
        run.killedAt, run.killHow = run.elapsed or 0, "the actor is gone"
        return
    end
    local state = anim.state(target)
    if kill.isDeath(state.enemyState) then
        run.killedAt, run.killHow = run.elapsed or 0, state.enemyState
    end
end

-- The script has run out and the target lives: starts the next attack in its plan. True when there was one.
local function killRetry(run, pawn, pc, r)
    local stop = run.step.entry.stop
    if not stop.killPlan or run.killedAt then return false end
    local try = (run.killTry or 1) + 1
    local nextScript = stop.killPlan[try]
    local target = run.target
    if not nextScript or not (target and pcall(function() return target:IsValid() end) and target:IsValid()) then
        return false
    end
    samples.take(run, pawn, r, run.nextSample)
    input.clear(pawn, pc)
    log("autotest: %s stop %d %s still alive after %s; try %d: %s", stop.level, run.step.entry.id,
        stop.note, stop.script, try, nextScript)
    run.killTry = try
    stop.script = nextScript
    anim.release(run.targetHeld)
    run.targetHeld = nil
    run.hitWatch, run.hit = nil, nil
    run.approached, run.approachPlaced = nil, nil
    run.spot = { x = r.x, y = r.y, z = r.z }
    run.phase, run.settled = "settle", SETTLE
    return true
end

local function killReport(run)
    local stop = run.step.entry.stop
    if not stop.killPlan then return end
    local line = string.format("%s stop %d %s %s at %d FPS: %s", stop.level, run.step.entry.id, stop.note,
        stop.killMethod or "?", run.step.cap,
        run.killedAt and string.format("KILLED by %s on try %d (%s)", stop.script, run.killTry or 1, run.killHow or "")
            or string.format("not killed after %d tries (%s)", run.killTry or 1, run.hit or "never hit"))
    log("autotest: kill %s", line)
    local file = io.open(KILLS, "a")
    if file then
        file:write(os.date("%Y-%m-%d %H:%M:%S") .. " " .. line .. "\n")
        file:close()
    end
    stop.script = stop.killPlan[1] -- the same stop at the next cap starts from the first attack again
    run.killTry, run.killedAt, run.killHow, run.killNext = nil, nil, nil, nil
end

local function finish(run, pawn, pc, reason)
    local entry = run.step.entry
    killReport(run)
    input.clear(pawn, pc)
    reportHit(run)
    drive.thaw(run.frozen)
    run.frozen = nil
    anim.release(run.targetHeld)
    run.targetHeld, run.targetOrigin = nil, nil
    if run.lockedFor and run.lockedFor >= LOCKED_SECONDS then
        run.lockedStops = (run.lockedStops or 0) + 1
    elseif scripts.walks(entry.stop.script) then
        run.lockedStops = 0
    end -- a script that never pushes the stick proves nothing either way
    local locked = (run.lockedStops or 0) > 0
    run.lockedFor = 0
    log("autotest %d FPS %s stop %d (%s, %s): %s after %.1f s, %d samples, ran at %.0f FPS",
        run.step.cap, entry.stop.level, entry.id, entry.stop.script, entry.stop.note,
        reason, run.elapsed or 0, run.samples or 0,
        (run.playTime or 0) > 0 and run.playFrames / run.playTime or 0)
    run.playFrames, run.playTime = nil, nil
    -- A text box left open takes the next stop with it.
    igc.close(pc, pawn, entry.stop.level)
    run.checkNext = locked or nil
    run.phase = "next"
    if run.hold then
        run.hold, run.phase = nil, "held"
        log("review: held at %s stop %d; F3 carries on", entry.stop.level, entry.id)
    end
    plan.saveProgress(run.index)
end

-- Leaves a stop that never got to play; a kill retry's frames must not count for the next one.
local function skip(run, why)
    run.hit = run.hit or "skipped, " .. why
    killReport(run)
    run.playFrames, run.playTime, run.phase = nil, nil, "next"
end

function play.settle(run, r, pawn, pc, cmc)
    local entry = run.step.entry
    run.settled = run.settled + r.dt
    if r.mode == 3 then
        if run.settled >= SETTLE_MAX then
            log("autotest: %s stop %d skipped, still falling after %.1f s (the spot is over a drop)",
                entry.stop.level, entry.id, run.settled)
            skip(run, "the spot is over a drop")
        end
        return
    end
    if run.settled < SETTLE then return end
    if run.spot then
        local dx, dy, dz = r.x - run.spot.x, r.y - run.spot.y, r.z - run.spot.z
        if dx * dx + dy * dy + dz * dz > PLACED_DISTANCE * PLACED_DISTANCE then
            if run.settled >= SETTLE_MAX then
                log("autotest: %s stop %d skipped, still %.0f units from the spot after %.1f s " ..
                    "(the teleport never landed)", entry.stop.level, entry.id,
                    math.sqrt(dx * dx + dy * dy + dz * dz), run.settled)
                skip(run, "the teleport never landed")
            end
            return
        end
    end
    -- Asked here, away from whoever may have been talking to him at the last stop.
    if run.checkNext then
        run.phase, run.verifyFor, run.verifyBest = "verify", 0, 0
        return
    end
    if pawn and not run.approached and scripts.approach(entry.stop.script)
       and drive.targetDistance(run, r) then
        run.phase, run.approachFor, run.approachStalled, run.approachPlaced = "approach", 0, 0, nil
        return
    end
    run.phase = "play"
    run.x0, run.y0, run.z0 = r.x, r.y, r.z
    run.elapsed, run.nextSample = 0, 0
    if run.target and pcall(function() return run.target:IsValid() end) and run.target:IsValid() then
        local loc = run.target:K2_GetActorLocation()
        run.targetOrigin = { x = loc.X, y = loc.Y, z = loc.Z }
        run.targetHeld = anim.hold(run.target)
        if scripts.approach(entry.stop.script) then
            local state = anim.state(run.target)
            run.hitWatch, run.hit, run.hitNext, run.hitClosest = true, nil, 0, nil
            run.hitSet = healthSetOf(run.target)
            run.hitHealth = healthOf(run.hitSet)
            run.hitStart = state.enemyState .. " " .. state.montage
        end
    end
end

-- Walks him to the script's reach of the target, or puts him there. Nothing is sampled and the script's clock does not run.
function play.approach(run, pawn, pc, cmc, r)
    local entry = run.step.entry
    local want = scripts.approach(entry.stop.script)
    local distance = drive.targetDistance(run, r)
    local function done(how)
        input.clear(pawn, pc)
        log("autotest: %s stop %d (%s, %s) %s, %.0f units away after %.1f s", entry.stop.level, entry.id,
            entry.stop.script, entry.stop.note, how, distance or -1, run.approachFor)
        run.approached, run.arrived, run.lockedFor = true, nil, nil
        run.spot = { x = r.x, y = r.y, z = r.z }
        run.phase, run.settled = "settle", SETTLE
    end
    if not distance then return done("lost its target on the way in") end
    run.approachFor = run.approachFor + r.dt
    local yaw = drive.yawTo(run.target, r.x, r.y)
    local facing = yaw and math.abs((r.yaw - yaw + 180) % 360 - 180) or 0
    local grounded = r.mode ~= 3
    local level = drive.levelWith(run.target, r)
    if distance <= want and facing <= APPROACH_FACING and grounded and level then
        return done(run.approachPlaced and "was put next to it" or "walked up to it")
    end
    if (r.speed or 0) < drive.LOCKED_SPEED then
        run.approachStalled = run.approachStalled + r.dt
    else
        run.approachStalled = 0
    end
    -- Within reach on the map but above or below him: walking can't close that.
    local apart = distance <= want and grounded and not level
    -- Walking would meet the front armour.
    local behind = entry.stop.script == "killFlameBack" and not run.approachPlaced
    local walking = not behind and not run.approachPlaced and not apart and drive.walkAt(run, pawn, pc, r)
    if walking and run.approachStalled < APPROACH_STALL and run.approachFor < APPROACH_MAX then return end
    input.clear(pawn, pc)
    if run.approachFor > APPROACH_MAX * 2 then return done("could not be put next to it") end
    if not grounded and run.approachPlaced then return end
    if run.approachPlaced and distance <= want and level then
        local toYaw = drive.yawTo(run.target, r.x, r.y)
        if toYaw then
            pawn:K2_SetActorRotation({ Pitch = 0, Yaw = toYaw, Roll = 0 }, false)
            pc:SetControlRotation({ Pitch = 0, Yaw = toYaw, Roll = 0 })
        end
        return
    end
    local reach = want * 0.85
    local from = r
    if behind then
        local okF, fwd = pcall(function() return run.target:GetActorForwardVector() end)
        local okL, loc = pcall(function() return run.target:K2_GetActorLocation() end)
        if okF and okL then
            from = { x = loc.X - fwd.X * 100, y = loc.Y - fwd.Y * 100, z = r.z }
        end
    end
    local spot = drive.spotBeside(pawn, run.target, from, reach)
    if not spot then
        local loc = run.target:K2_GetActorLocation()
        local dx, dy = r.x - loc.X, r.y - loc.Y
        local len = math.sqrt(dx * dx + dy * dy)
        if len < 1 then dx, dy, len = 1, 0, 1 end
        if run.approachPlaced then return done("has nowhere to stand beside it") end
        spot = { x = loc.X + dx / len * reach, y = loc.Y + dy / len * reach, z = r.z,
                 yaw = math.deg(math.atan(-dy, -dx)) }
    end
    pawn:K2_TeleportTo({ X = spot.x, Y = spot.y, Z = spot.z }, { Pitch = 0, Yaw = spot.yaw, Roll = 0 })
    cmc.Velocity = { X = 0, Y = 0, Z = 0 }
    pc:SetControlRotation({ Pitch = 0, Yaw = spot.yaw, Roll = 0 })
    pcall(function() pawn.FollowCamera:ResetBehind(true) end)
    run.approachPlaced = true
end

-- Pushes forward at the stop after a locked one, to see whether he still can't move.
function play.verify(run, pawn, pc, r)
    drive.forward(pawn, pc)
    run.verifyFor = run.verifyFor + r.dt
    run.verifyBest = math.max(run.verifyBest, r.speed or 0)
    if run.verifyFor < VERIFY_SECONDS then return end
    input.clear(pawn, pc)
    local moved = run.verifyBest >= drive.LOCKED_SPEED
    run.checkNext, run.verifyFor, run.verifyBest = nil, nil, nil
    if moved then
        -- Through the settle again: it pins the target.
        run.lockedStops = 0
        run.phase, run.settled = "settle", SETTLE
    else
        log("autotest: still cannot move at the next stop; loading %s again", run.step.entry.stop.level)
        run.lockedStops = arrive.LOCKED_STOPS
        run.phase = "next"
    end
end

function play.dead(run, pawn, pc, r)
    input.clear(pawn, pc)
    local health = invuln.health(pawn)
    if (health or 0) > 0 and r.mode ~= 3 and not r.rootMotion then
        run.deadFor = (run.deadFor or 0) + r.dt
        if run.deadFor >= DEATH_SETTLE then finish(run, pawn, pc, "died") end
    else
        run.deadFor = 0
    end
end

-- A conversation handed the controller to another character. Loading the level again is the only way out.
local function playSubworld(run, pawn, pc, r)
    samples.due(run, pawn, r)
    run.subworldFor = run.subworldFor + r.dt
    run.elapsed = run.elapsed + r.dt
    if run.subworldFor >= SUBWORLD_SECONDS then
        log("autotest: played %s for %.0f s; loading %s again to leave", run.inSubworld,
            run.subworldFor, run.step.entry.stop.level)
        run.inSubworld = nil
        finish(run, pawn, pc, "played a subworld")
        run.forceReload = true -- arrive.start loads the level again, whatever the reload count
        return
    end
    local phase, into = scripts.phaseAt("play", run.subworldFor % scripts.duration("play"))
    if phase then drive.frame(run, pawn, pc, phase, into, r) end
end

-- What ends a stop before its script does. True when the stop is over or has gone to "dead".
local function trouble(run, pawn, pc, cmc, r)
    local entry = run.step.entry
    local health = invuln.health(pawn)
    if health and health <= 0 then
        local stop = entry.stop
        log("autotest: DIED at %s stop %d (%s, %s) %.1f s into the script, %d FPS pass",
            stop.level, entry.id, stop.script, stop.note, run.elapsed, run.step.cap)
        local deaths = io.open(DEATHS, "a")
        if deaths then
            deaths:write(string.format("%s %s stop %d %s %s at %.1f s, %d FPS\n", os.date("%Y-%m-%d %H:%M:%S"),
                stop.level, entry.id, stop.script, stop.note, run.elapsed, run.step.cap))
            deaths:close()
        end
        run.phase, run.deadFor = "dead", 0
        input.clear(pawn, pc)
        return true
    end
    if r.mode == 3 and run.z0 - r.z > FELL_HEIGHT and not entry.stop.script:find("glide") then
        input.clear(pawn, pc)
        if run.spot then
            pawn:K2_TeleportTo({ X = run.spot.x, Y = run.spot.y, Z = run.spot.z },
                { Pitch = 0, Yaw = r.yaw, Roll = 0 })
            cmc.Velocity = { X = 0, Y = 0, Z = 0 }
        end
        finish(run, pawn, pc, "walked off an edge (put back on the stop)")
        return true
    end
    if math.abs(r.z - run.z0) > LOST_HEIGHT or math.abs(r.x - run.x0) > LOST_DISTANCE
       or math.abs(r.y - run.y0) > LOST_DISTANCE then
        finish(run, pawn, pc, "left the area (fell or respawned)")
        return true
    end
    if (run.lockedFor or 0) >= LOCKED_SECONDS and (r.camDist or 0) > CINEMATIC_CAM_DIST then
        run.lockedStops = arrive.LOCKED_STOPS
        finish(run, pawn, pc, string.format(
            "the game has the camera (%.0f units out, gameplay is about 150) and the input", r.camDist))
        return true
    end
    if (run.lockedFor or 0) >= LOCKED_SECONDS then
        -- A lead stop's ability has to happen, moving or not.
        if run.step.measure then
            run.lockedFor = 0
        elseif run.everMoved then
            run.arrived = run.elapsed
            run.lockedFor = 0
            log("autotest: up against something after %.1f s, no more walking for the rest of the stop",
                run.elapsed)
        else
            finish(run, pawn, pc, "could not move at all (input taken away)")
            return true
        end
    end
    return false
end

-- True while a conversation the stop started is being waited out.
local function playScript(run, pawn, pc, r)
    local entry = run.step.entry
    local level = entry.stop.level
    if igc.active(level) then igc.close(pc, pawn, level) end
    if run.killedAt and run.elapsed >= run.killedAt + KILL_LINGER then
        samples.take(run, pawn, r, run.nextSample)
        finish(run, pawn, pc, "killed its target")
        return false
    end
    local phase, into = scripts.phaseAt(entry.stop.script, run.elapsed)
    if phase then
        samples.due(run, pawn, r)
        drive.frame(run, pawn, pc, phase, into, r)
        run.elapsed = run.elapsed + r.dt
        return false
    end
    if igc.active(level) then
        igc.close(pc, pawn, level) -- Continue, as a player would, until it ends
        run.talking = (run.talking or 0) + r.dt
        if run.talking < TALK_SECONDS then
            samples.due(run, pawn, r)
            run.elapsed = run.elapsed + r.dt
            return true
        end
    end
    if killRetry(run, pawn, pc, r) then return false end
    samples.take(run, pawn, r, run.nextSample)
    finish(run, pawn, pc, (run.talking or 0) > 0 and "played (waited out a conversation)" or "played")
    return false
end

-- False lets the caller go straight on to the next stop.
function play.step(run, pawn, pc, cmc, r)
    run.playFrames, run.playTime = (run.playFrames or 0) + 1, (run.playTime or 0) + r.dt
    local now = subworld.character(pawn)
    if now and run.character and now ~= run.character and not run.inSubworld then
        run.inSubworld, run.subworldFor = now, 0
        log("autotest: %s took over at stop %d; playing its minigame", now, run.step.entry.id)
    end
    if run.inSubworld then
        playSubworld(run, pawn, pc, r)
        return true
    end
    watchHit(run, r)
    killWatch(run, r)
    if trouble(run, pawn, pc, cmc, r) then return true end
    return playScript(run, pawn, pc, r)
end

return play
