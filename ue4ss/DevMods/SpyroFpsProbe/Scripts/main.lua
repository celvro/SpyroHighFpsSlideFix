-- Keys of the probe, which samples Spyro's movement every frame to compare framerates (docs/probe.md).
--
-- None may be F11, Ctrl+R or bound in DefaultInput.ini. `key <name>` in cmd.txt presses them too.
--   F1                 show or hide the replay keys; in a minigame recording: mark a glitch
--   F2 / C             minigame recording: retry / next one
--   F3 / F4            press Continue / cap 320; in a review tour: fine / wrong
--   F5 / F6 / F7 / F8  cap 30 / 60 / 120 / uncapped
--   F9 / F10 / K       dump the camera / rescan for flames / cycle the flame experiment
--   V / B / L / N      save this spot / go back to it / reload the level / dump the transporter
--   G / U / J / R      glide test / spawn test / slide pose / stuck camera repro
--   M / H / O          record a tour stop or minigame take / scan this level for stops / world tour
--   I / Y / T          montage sweep / gem thief or speed sweep / poison the thief's Speed
--   Home / End / PgUp  record a take / pick, play or abort one / reset the level to its start
--   Up / Down          move in the take picker
--   Insert             mirror play: sync the other game to this one (tools/sync.lua)

local UEHelpers = require("UEHelpers")
local log = require("lib.log")
local config = require("config")
local profile = require("lib.profile")
local levels = require("lib.levels")
local igc = require("lib.igc")
local dialogue = require("lib.dialogue")
local invuln = profile.wrap("invuln", require("lib.invuln"))
local mouse = require("lib.mouse")
local paths = require("lib.paths")
local activity = require("lib.activity")
local ACTIVITY_FILE = paths.modDir .. "\\activity.txt"
local row = profile.wrap("row", require("lib.row"))
local state = require("lib.state")
local trace = profile.wrap("trace", require("lib.trace"))
local util = require("lib.util")
-- Before anything binds a key: it records every RegisterKeyBind.
local cmd = require("lib.cmd")
local controller = require("lib.controller")
local mode = require("lib.mode")

-- A tracker that is off keeps its constants, but its functions do nothing.
local function noop() end
local function tracker(name)
    local module = require("trackers." .. name)
    if config.TRACKERS[name] then return profile.wrap(name, module) end
    local disabled = {}
    for key, value in pairs(module) do
        disabled[key] = type(value) == "function" and noop or value
    end
    return disabled
end

local function anyOn(...)
    for _, name in ipairs({ ... }) do
        if config.TRACKERS[name] then return true end
    end
    return false
end

local buzz = tracker("buzz")
local camera = tracker("camera")
local charge = tracker("charge")
local dragons = tracker("dragons")
local flames = tracker("flames")
local flight = tracker("flight")
local glide = tracker("glide")
local hits = tracker("hits")
local movement = tracker("movement")
local supercharge = tracker("supercharge")
local thieves = tracker("thieves")
local stalls = tracker("stalls")
local lizard = tracker("lizard")
local turtle = tracker("turtle")
local gemthief = tracker("gemthief")
local nanspeed = tracker("nanspeed")
local walkin = tracker("walkin")
local skaterace = tracker("skaterace")
local resume = require("lib.resume")
local gameswap = require("lib.gameswap")
local quicksave = profile.wrap("quicksave", require("tools.quicksave"))
local glidetest = require("tools.glidetest")
local spawntest = require("tools.spawntest")
local slide = require("tools.slide")
local camrepro = require("tools.camrepro")
local worldtour = require("tools.worldtour.worldtour")
local minigame = require("tools.minigame")
local animtest = require("tools.animtest")
local routes = require("tools.routes")
local scan = require("tools.scan")
local scansweep = require("tools.scansweep")
local replaytest = profile.wrap("replay", require("tools.replay"))
require("tools.tickwatch") -- tickwatch command (docs/scanners.md)
local padtake = profile.wrap("padtake", require("tools.padtake")) -- gamepad takes, any character (virtual pad playback)
local originTool = require("tools.origin") -- world-origin rebasing experiment: origin/originreport/origincheck commands
local regressTool = require("tools.regress") -- regress <measure>: level-actor measurements for tools/Test-Regressions.ps1
local playas = require("lib.playas")
local dumpstate = require("tools.dumpstate")
local debugunlock = require("tools.debugunlock")
local skillpoints = require("lib.skillpoints")
local sync = profile.wrap("sync", require("tools.sync")) -- mirror play: sync-export, sync-import, mirror

local KEEP_SPARX_FULL = true
local DEFAULT_SIM_STEP = 0.05 -- engine default MaxSimulationTimeStep; the game never changes it
local RECENT_FRAMES = 10
local setFpsCap -- defined with the key binds below; the world tour sets its caps with it
local requestRecord = false -- M: record this spot as a tour stop (tools/routes.lua)
local requestClose = false -- F3: press Continue on the text box that is up (lib/dialogue.lua)

-- The coordinator's idle check reads activity.txt; also while loading, paused or off.
local function noteActivity(r)
    local yaw = r and r.camYaw
    activity.observe(r and { x = r.x, y = r.y, z = r.z }, yaw == yaw and yaw or nil, os.clock())
end

local function sample()
    activity.sources(quicksave.travelling() or gameswap.running(), replaytest.running())
    activity.write(ACTIVITY_FILE, os.clock())
    local current = mode.get()
    if current == "off" then
        cmd.update(setFpsCap) -- so `mode full` can still be sent
        return
    end
    local full = current == "full" -- else "replay": lib/mode.lua says what that leaves out
    if full then
        mouse.register()
        hits.register()
        flames.beforeSample()
    end
    resume.update()     -- also runs with no pawn: it drives the title screen after a restart
    padtake.tick()      -- gamepad sessions: every frame, paused or loading too (tools/padtake.lua)
    gameswap.update()   -- the same, for a tour swapping games through the title (lib/gameswap.lua)
    if full then dumpstate.update() end -- the dumpstate.txt diagnostic, also with no pawn
    cmd.update(setFpsCap) -- cmd.txt commands (lib/cmd.lua); also at the title and while paused
    local pcTravel = controller.get()
    if pcTravel:IsValid() then quicksave.updateTravelIntro(pcTravel) end -- skips a travel's entry cutscene (no pawn)
    local pc = controller.get()
    if not pc:IsValid() then return end
    originTool.update(pc, pc.Pawn:IsValid() and pc.Pawn or nil) -- origin follow mode (experiment), also during loads
    local pawn = pc.Pawn
    if not pawn:IsValid() then return end
    local cmc = pawn.CharacterMovement
    if not cmc:IsValid() then return end
    if full then glide.register() end -- after the pawn exists: its abilities are loaded by then
    skillpoints.update() -- gives back what a take cut short left taken away (lib/skillpoints.lua)
    debugunlock.update(pawn) -- once per pawn: guidebook to any level, Spyro 2/3 moves (config DEBUG_UNLOCKS)
    -- Before the pause check: leaving a minigame goes through the pause menu.
    playas.update(pawn, pc, cmc)

    local statics = UEHelpers.GetGameplayStatics()
    local time = statics:GetTimeSeconds(pawn)
    if state.lastTime == time then
        pcall(replaytest.paused, pawn, pc) -- text box pauses for a take, and the divergence check of a run
        -- Paused by a prompt: an unattended run has to answer it. Not during a character switch, whose pause menu this would close.
        if (worldtour.running() or scansweep.running() or replaytest.running()) and not playas.running() then
            dialogue.advance()
        end
        return
    end
    state.lastTime = time
    profile.beginFrame(pc, statics)

    local prev = state.prevRow
    if not full then
        -- Nothing called here may read a row field buildLite leaves out.
        local r = row.buildLite(pc, pawn, cmc, statics, time)
        if KEEP_SPARX_FULL then invuln.update(pawn) end
        quicksave.update(pawn, pc, cmc, r)
        sync.update(pawn, pc, cmc, r)
        replaytest.update(pawn, pc, cmc, r, setFpsCap)
        noteActivity(r)
        state.prevRow = r
        profile.endFrame(r.dt)
        return
    end
    local r = row.build(pc, pawn, cmc, statics, time, prev)
    noteActivity(r)
    r.superStage, r.superDetectedBy = supercharge.stage(pawn, r)

    -- Substeps smaller than a frame reproduce the high-FPS rounding bugs at any framerate.
    if not state.simStepChecked then
        state.simStepChecked = true
        if math.abs(r.simStep - DEFAULT_SIM_STEP) > 1e-6 then
            cmc.MaxSimulationTimeStep = DEFAULT_SIM_STEP
            log("MaxSimulationTimeStep was %.4f; restored engine default %.2f", r.simStep, DEFAULT_SIM_STEP)
        end
    end

    local frameTime = prev and r.time - prev.time or 0
    movement.update(r, util.isGrounded(r.mode))
    -- A tour measures Spyro himself on each level's first few stops only.
    local touring = worldtour.running()
    local measureLevel = (not touring) or worldtour.measuring()
    if measureLevel then
        glide.update(r, prev, util.isGrounded(r.mode))
        supercharge.update(r, prev)
        charge.update(r, prev)
        camera.updateTransition(r, prev)
        camera.updateDump(pawn, r)
    end
    dragons.update(r.time, frameTime)
    -- A new pawn (level load, respawn) may come with new thieves, dragons or flame components.
    local pawnAddress = pawn:GetAddress()
    if pawnAddress ~= state.pawnAddress then
        state.pawnAddress = pawnAddress
        dragons.pawnChanged()
        thieves.pawnChanged()
        buzz.pawnChanged()
        stalls.pawnChanged()
        lizard.pawnChanged()
        turtle.pawnChanged()
        gemthief.pawnChanged()
        nanspeed.pawnChanged()
        flames.rescan()
    end
    if measureLevel then
        thieves.update(r, prev)
        buzz.update(r, prev)
    end
    stalls.update(r, prev, pawn)
    lizard.update(r, prev)
    turtle.update(r, prev)
    gemthief.update(r)
    nanspeed.update(r)
    flames.update(r, frameTime)
    if KEEP_SPARX_FULL then invuln.update(pawn) end
    quicksave.update(pawn, pc, cmc, r)
    sync.update(pawn, pc, cmc, r)
    glidetest.update(pawn, pc, cmc, r)
    spawntest.update(pawn, pc, setFpsCap, frameTime)
    slide.update(pawn, r)
    camrepro.update(pawn, r)
    worldtour.update(pawn, pc, cmc, r, setFpsCap)
    minigame.update(pawn, pc, cmc, r, state.fpsCap or 0)
    animtest.update(pawn, pc, r, setFpsCap)
    replaytest.update(pawn, pc, cmc, r, setFpsCap)
    scan.update(pawn, pc)
    scansweep.update(pawn, pc, r, touring)
    if requestClose then
        requestClose = false
        igc.forget() -- asked for by hand, so never trust a list from an earlier level
        igc.close(pc, pawn, levels.current(pawn)) -- presses Continue on a text box, if one is up
    end
    if requestRecord then
        requestRecord = false
        -- In a minigame M starts and stops a take; otherwise it records a tour stop.
        if minigame.running() then
            minigame.toggleRecord()
        else
            local okRecord, recordErr = pcall(routes.record, pawn, pc, r)
            if not okRecord then log("routes error: %s", tostring(recordErr)) end
        end
    end
    if measureLevel then
        walkin.update(pc, cmc, r, prev)
        skaterace.update(pawn, r)
        flight.update(pawn, cmc, r, prev)
        hits.update(r, prev)
    end

    trace.writeRow(r)
    state.prevRow = r
    table.insert(state.recent, r)
    if #state.recent > RECENT_FRAMES then table.remove(state.recent, 1) end
    profile.endFrame(r.dt)
end

setFpsCap = function(cap)
    ExecuteInGameThread(function()
        local pc = UEHelpers.GetPlayerController()
        if not pc:IsValid() then return end
        UEHelpers.GetKismetSystemLibrary():ExecuteConsoleCommand(pc, "t.MaxFPS " .. cap, pc)
        state.fpsCap = cap
        log("t.MaxFPS %d", cap)
    end)
end

RegisterKeyBind(Key.F4, function()
    if worldtour.reviewing() then worldtour.rate("wrong") else setFpsCap(320) end
end)
RegisterKeyBind(Key.F5, function() setFpsCap(30) end)
RegisterKeyBind(Key.F6, function() setFpsCap(60) end)
RegisterKeyBind(Key.F7, function() setFpsCap(120) end)
RegisterKeyBind(Key.F8, function() setFpsCap(0) end)
RegisterKeyBind(Key.F9, camera.requestDump)
RegisterKeyBind(Key.F10, flames.rescan)
RegisterKeyBind(Key.V, function() quicksave.request("save") end)
RegisterKeyBind(Key.B, function() quicksave.request("load") end)
RegisterKeyBind(Key.L, function() quicksave.request("reload") end)
RegisterKeyBind(Key.N, function() quicksave.request("transporter") end)
RegisterKeyBind(Key.K, flames.cycleExperiment)
RegisterKeyBind(Key.G, glidetest.request)
RegisterKeyBind(Key.U, spawntest.toggle)
RegisterKeyBind(Key.J, slide.request)
RegisterKeyBind(Key.R, camrepro.arm)
RegisterKeyBind(Key.O, worldtour.toggle)
RegisterKeyBind(Key.M, function() requestRecord = true end)
RegisterKeyBind(Key.F3, function()
    if worldtour.reviewing() then worldtour.rate("fine") else requestClose = true end
end)
RegisterKeyBind(Key.F1, function()
    if minigame.running() then minigame.mark() else replaytest.toggleKeys() end
end)
RegisterKeyBind(Key.F2, minigame.retry)
RegisterKeyBind(Key.C, function() minigame.request("next") end)
RegisterKeyBind(Key.H, scan.request)
-- Some UE4SS builds' Key table lacks these.
if Key.HOME then
    RegisterKeyBind(Key.HOME, function()
        if padtake.ownsHome() then padtake.pressHome() else replaytest.requestRecord() end
    end)
else
    log("replay: this UE4SS build has no Key.HOME; recording has no key")
end
if Key.END then
    RegisterKeyBind(Key.END, replaytest.requestReplay)
else
    log("replay: this UE4SS build has no Key.END; replaying has no key")
end
if Key.PAGE_UP then
    RegisterKeyBind(Key.PAGE_UP, replaytest.requestReset)
else
    log("replay: this UE4SS build has no Key.PAGE_UP; the level reset has no key")
end
local insert = Key.INS or Key.INSERT
if insert then RegisterKeyBind(insert, sync.request) else log("sync: this UE4SS build has no Insert key; use the pad or the mirror command") end
if Key.UP_ARROW then RegisterKeyBind(Key.UP_ARROW, replaytest.menuUp) end
if Key.DOWN_ARROW then RegisterKeyBind(Key.DOWN_ARROW, replaytest.menuDown) end
RegisterKeyBind(Key.I, animtest.toggle)
RegisterKeyBind(Key.T, gemthief.poison)
RegisterKeyBind(Key.Y, function()
    gemthief.toggle()
    nanspeed.toggle()
end)

NotifyOnNewObject("/Script/Engine.ParticleSystemComponent", function(object)
    animtest.onNewFx(object)
    flames.onNewComponent(object)
end)
NotifyOnNewObject("/Script/Engine.AudioComponent", animtest.onNewAudio)
-- Fires on every character the game constructs.
if anyOn("stalls", "nanspeed", "gemthief", "lizard", "turtle") then
    NotifyOnNewObject(stalls.CLASS, function(object)
        stalls.onNewObject(object)
        nanspeed.onNewObject(object)
        gemthief.onNewObject(object)
        lizard.onNewObject(object)
        turtle.onNewObject(object)
    end)
end

-- Level Blueprint classes load with their level.
if anyOn("dragons", "thieves", "buzz") then
    local levelClasses = { [dragons.CLASS] = dragons }
    for className in pairs(thieves.CLASSES) do levelClasses[className] = thieves end
    for className in pairs(buzz.CLASSES) do levelClasses[className] = buzz end
    NotifyOnNewObject("/Script/Engine.BlueprintGeneratedClass", function(object)
        local ok, name = pcall(function() return object:GetFName():ToString() end)
        local watcher = ok and levelClasses[name]
        if watcher then watcher.classLoaded() end
    end)
end

if not EngineTickAvailable then
    log("EngineTick hook unavailable; per-frame sampling disabled")
    return
end

quicksave.load()

LoopInGameThreadAfterFrames(1, function()
    local ok, err = pcall(sample)
    if not ok and not state.errorLogged then
        state.errorLogged = true
        log("sample error: %s", tostring(err))
    end
end)

local on = {}
for name, enabled in pairs(config.TRACKERS) do
    if enabled then on[#on + 1] = name end
end
table.sort(on)
log("loaded; mode %s; trackers on: %s", mode.get(), #on > 0 and table.concat(on, " ") or "none")

-- Refused while a tool that only full runs is busy: it would sit frozen until switched back.
cmd.register("mode", function(_, args)
    -- Read by tools/replay.lua when a run starts.
    if args.actors then
        if args.actors ~= "on" and args.actors ~= "off" then return "error", "actors=on|off" end
        config.REPLAY_ACTORS = args.actors == "on"
    end
    local actorsText = " actors=" .. (config.REPLAY_ACTORS and "on" or "off")
    local name = args[1]
    if not name then return "ok", "mode " .. mode.get() .. actorsText end
    name = name:lower()
    -- tools/animtest.lua has no running() to ask.
    if name ~= "full" and (worldtour.running() or scansweep.running() or minigame.running()) then
        return "error", "a world tour, scan sweep or minigame run needs mode full; stop it first"
    end
    local ok, why = mode.set(name)
    if not ok then return "error", why end
    -- It may be a cut-down one, which full must not compare against.
    state.prevRow = nil
    return "ok", "mode " .. name .. actorsText
end, { help = "mode [full|replay|off] [actors=on|off] - how much of the probe runs each frame (lib/mode.lua), and whether replays trace the other characters (REPLAY_ACTORS); no argument: the current ones" })

if config.TRACE then
    log("writing %s", paths.trace)
else
    log("trace CSV off (config.TRACE)")
end
