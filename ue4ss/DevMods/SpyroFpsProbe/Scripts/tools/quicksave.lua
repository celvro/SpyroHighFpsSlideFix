-- Quicksave: V saves a spot, B goes to it (travelling first), L reloads the level's gameplay sublevels, N dumps the transporter.
-- Restores position, facing and camera only, not the velocity or the ability state.
local UEHelpers = require("UEHelpers")
local dialogue = require("lib.dialogue")
local dump = require("lib.dump")
local frontend = require("lib.frontend")
local gamestate = require("lib.gamestate")
local levels = require("lib.levels")
local levelstate = require("lib.levelstate")
local log = require("lib.log")
local paths = require("lib.paths")
local realkeys = require("lib.realkeys")
local util = require("lib.util")

local asString, tryCall, describeOut = util.asString, util.tryCall, util.describeOut

local RELOAD_TIMEOUT = 60 -- seconds before a stuck reload gives up and puts everything back
local RELOAD_SETTLE = 0.5 -- seconds after the sublevels are back (or the travel arrives) before Spyro is put down
local TRAVEL_TIMEOUT = 90 -- seconds before a travel that never arrives is given up on
local IN_LEVEL_FALLBACK = 8 -- seconds motionless in the target level that count as arrived
local STREAM_DATA_TABLE = "/GameplayCommon/LevelMechanics/LevelStreaming/StreamingData/LevelStreams/SpyroStreamData.SpyroStreamData"
local LEVEL_OFFSET = 300000 -- GlobalTransporter LevelOffset: levels are placed on this grid
-- The sublevels L reloads. Art, lighting, audio and the Transport levels are left alone.
local RELOAD_SUFFIXES = { design = true, enemy = true, loot = true, cinematics = true }

local quicksave = {}

local spot = nil     -- the one saved spot
local travel = nil   -- a StartAtLevelCheckpoint travel in progress, waiting to arrive (and teleport, for B)
local reload = nil   -- a level reload in progress, waiting to teleport back to the spot
local request = nil  -- "save", "load", "reload" or "transporter", set by a key and handled in the game thread

function quicksave.load()
    local file = io.open(paths.spots, "r")
    if not file then return end
    local line = file:read("l")
    file:close()
    local fields = {}
    for field in (line or ""):gmatch("[^|]+") do table.insert(fields, field) end
    if #fields < 9 then return end
    local x, y = tonumber(fields[2]), tonumber(fields[3])
    spot = {
        level = fields[1],
        x = x, y = y, z = tonumber(fields[4]),
        pitch = tonumber(fields[5]), yaw = tonumber(fields[6]), roll = tonumber(fields[7]),
        ctrlPitch = tonumber(fields[8]), ctrlYaw = tonumber(fields[9]),
        -- Older spots.txt files have no origin: on the grid.
        originX = tonumber(fields[10]) or math.floor(x / LEVEL_OFFSET + 0.5) * LEVEL_OFFSET,
        originY = tonumber(fields[11]) or math.floor(y / LEVEL_OFFSET + 0.5) * LEVEL_OFFSET,
    }
    log("quicksave spot: %s at (%.0f, %.0f, %.0f)", spot.level, spot.x, spot.y, spot.z)
end

local function writeSpot()
    local file = io.open(paths.spots, "w")
    if not file then
        log("could not write %s", paths.spots)
        return
    end
    local s = spot
    file:write(string.format("%s|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.1f|%.1f\n",
        s.level, s.x, s.y, s.z, s.pitch, s.yaw, s.roll, s.ctrlPitch, s.ctrlYaw, s.originX, s.originY))
    file:close()
end

local function saveSpot(pawn, pc, r)
    local level, origin = levels.current(pawn)
    if not (level and origin) then
        log("quicksave: the level name or placement is unavailable")
        return
    end
    local rot = pawn:K2_GetActorRotation()
    local ctrl = pc:GetControlRotation()
    spot = {
        level = level, x = r.x, y = r.y, z = r.z,
        pitch = rot.Pitch, yaw = rot.Yaw, roll = rot.Roll,
        ctrlPitch = ctrl.Pitch, ctrlYaw = ctrl.Yaw,
        originX = origin.X, originY = origin.Y,
    }
    writeSpot()
    log("quicksave: %s at (%.0f, %.0f, %.0f) facing %.0f", level, r.x, r.y, r.z, rot.Yaw)
end

-- Puts Spyro on the saved spot. The caller makes sure its level is the one he is in (B travels first).
local function teleportToSpot(pawn, pc, cmc, what, dz)
    if not spot then
        log("%s: nothing saved yet (press V to save a spot)", what)
        return false
    end
    local level, origin = levels.current(pawn)
    if level ~= spot.level or not origin then
        log("%s: can't place the %s spot (Spyro is in %s)", what, spot.level, tostring(level))
        return false
    end
    local x, y = spot.x - spot.originX + origin.X, spot.y - spot.originY + origin.Y
    -- K2_TeleportTo looks for room at the spot and returns false if it can't find any.
    local z = spot.z + (dz or 0)
    local placed = pawn:K2_TeleportTo({ X = x, Y = y, Z = z },
        { Pitch = spot.pitch, Yaw = spot.yaw, Roll = spot.roll })
    cmc.Velocity = { X = 0, Y = 0, Z = 0 }
    pc:SetControlRotation({ Pitch = spot.ctrlPitch, Yaw = spot.ctrlYaw, Roll = 0 })
    if not tryCall("FollowCamera:ResetBehind", function() pawn.FollowCamera:ResetBehind(true) return true end) then
        tryCall("FollowCamera:SetCameraYaw", function() pawn.FollowCamera:SetCameraYaw(spot.yaw) return true end)
    end
    log("%s: %s at (%.0f, %.0f, %.0f)%s", what, spot.level, x, y, z,
        placed == false and " (no room there; the engine moved him)" or "")
    return true
end

function quicksave.teleportAbove(pawn, pc, cmc, dz)
    return teleportToSpot(pawn, pc, cmc, "glide test", dz)
end

-- RestartLevel drops to the title screen, so L streams the gameplay sublevels out and in, holding Spyro in Flying.
local function reloadTargets(pawn, level)
    local targets = {}
    levels.each(pawn, function(sl, package)
        local prefix, suffix = levels.parts(package)
        if prefix == level and suffix and RELOAD_SUFFIXES[suffix:lower()] then
            table.insert(targets, { streaming = sl, package = package })
        end
    end)
    return targets
end

local function logTargets(targets, when)
    for _, t in ipairs(targets) do
        local name = tryCall("LevelStreaming:GetFName", function() return t.streaming:GetFName():ToString() end)
        local translation = tryCall("LevelStreaming.LevelTransform", function()
            local tr = t.streaming.LevelTransform.Translation
            return string.format("(%.1f, %.1f, %.1f)", tr.X, tr.Y, tr.Z)
        end)
        log("  %s %s: instance=%s packageName=%s toLoad=%s transform=%s", when,
            (t.package:match("([^/]+)$")), tostring(name),
            tostring(asString(t.streaming.PackageName)), tostring(asString(t.streaming.PackageNameToLoad)),
            tostring(translation))
    end
end

local function setStreamingWanted(targets, wanted)
    for _, t in ipairs(targets) do
        t.streaming.bShouldBeLoaded = wanted
        t.streaming.bShouldBeVisible = wanted
    end
end

local function streamingAll(targets, read, want)
    for _, t in ipairs(targets) do
        local ok, value = pcall(read, t.streaming)
        if not ok or value ~= want then return false end
    end
    return true
end

local function requestReload(pawn)
    local level = levels.current(pawn)
    local targets = level and reloadTargets(pawn, level) or {}
    if #targets == 0 then
        log("reload: no gameplay sublevels found for %s", tostring(level))
        levels.dump(pawn)
        return
    end
    levelstate.keepClasses(level)
    reload = { level = level, targets = targets, stage = "unloading", started = os.clock() }
    setStreamingWanted(targets, false)
    local names = {}
    for _, t in ipairs(targets) do table.insert(names, (t.package:match("([^/]+)$"))) end
    log("reload: streaming out %s", table.concat(names, ", "))
    logTargets(targets, "before")
end

local function updateReload(pawn, pc, cmc, r)
    local s = reload
    if not s then return end
    local elapsed = os.clock() - s.started

    -- LS###_design holds the floor, so keep him flying in place until it is back.
    if r.mode ~= 5 then cmc:SetMovementMode(5, 0) end
    cmc.Velocity = { X = 0, Y = 0, Z = 0 }

    local function finish(what)
        setStreamingWanted(s.targets, true)
        reload = nil
        cmc:SetMovementMode(1, 0)
        log("reload: %s after %.1f s", what, elapsed)
        logTargets(s.targets, "after")
        if spot and spot.level == s.level and not s.skipSpot then teleportToSpot(pawn, pc, cmc, "reload") end
        if s.onDone then
            local okDone, doneErr = pcall(s.onDone)
            if not okDone then log("reload: onDone failed: %s", tostring(doneErr)) end
        end
    end

    if elapsed > RELOAD_TIMEOUT then
        finish("gave up waiting")
        return
    end
    if s.stage == "unloading" then
        setStreamingWanted(s.targets, false) -- in case the game's own streaming re-enables them
        if streamingAll(s.targets, function(sl) return sl:IsLevelLoaded() end, false) then
            s.stage = "loading"
            setStreamingWanted(s.targets, true)
            log("reload: streamed out after %.1f s; streaming back in", elapsed)
        end
    elseif s.stage == "loading" then
        setStreamingWanted(s.targets, true)
        if streamingAll(s.targets, function(sl) return sl:IsLevelVisible() end, true) then
            s.stage, s.settled = "settling", 0
        end
    else
        s.settled = s.settled + r.dt
        if s.settled >= RELOAD_SETTLE then finish("done") end
    end
end

local function dumpTransporter()
    local transporter = FindFirstOf("GlobalTransporter_C")
    if not transporter or not transporter:IsValid() then
        log("transporter: no GlobalTransporter_C found")
        return
    end
    log("transporter: %s", transporter:GetFullName())
    dump.write("transporter", dump.object(transporter))
    local tables = FindAllOf("DataTable") or {}
    for _, dt in ipairs(tables) do
        local ok, name = pcall(function() return dt:GetFullName() end)
        if ok and name:lower():match("level") then log("transporter: data table %s", name) end
    end
end

-- FindFirstOf can hand back the class default object, which would take the call and do nothing.
local function findTransporter()
    local instances = FindAllOf("GlobalTransporter_C") or {}
    for _, obj in ipairs(instances) do
        local ok, name = pcall(function() return obj:GetFullName() end)
        if ok and obj:IsValid() and not name:match("Default__") then return obj, name end
    end
    return nil
end

-- The level table is only in memory once something has loaded it; LoadAsset (game thread) loads it if not.
local function findStreamData()
    local streamData = StaticFindObject(STREAM_DATA_TABLE)
    if streamData and streamData:IsValid() then return streamData end
    local ok, loaded = pcall(LoadAsset, STREAM_DATA_TABLE)
    if ok and loaded and loaded:IsValid() then return loaded end
    log("travel: LoadAsset(%s) failed: %s", STREAM_DATA_TABLE, tostring(loaded))
    return nil
end

-- BP_LoadIntoLevel, not the GlobalTransporter alone, which leaves Spyro falling in a void. A conversation's box whose
-- speaker streams out stays drawn, so it is finished first, with Enter (Space is also Jump).
local TRAVEL_CLOSE_FOR = 10
local TRAVEL_CLOSE_EVERY = 1 -- whole seconds
local TRAVEL_CLOSE_QUIET = 1

-- `context` is Spyro or the player controller. False (logged) when the call failed.
local function load(context, s)
    local game = tonumber(s.level:match("^LS(%d)"))
    local ok, err = pcall(function()
        local statics = StaticFindObject("/Script/Falcon.Default__FalconGameplayStatics")
        statics:SetActiveGameIndex(context, game - 1)
        statics:SetGameIndex(context, game - 1)
        UEHelpers.GetGameplayStatics():GetGameState(context):BP_LoadIntoLevel(FName(s.level), FName("None"), 0)
    end)
    if not ok then
        log("travel: BP_LoadIntoLevel failed: %s", tostring(err))
        return false
    end
    s.started = os.clock()
    log("travel: loading %s (game index %d)", s.level, game - 1)
    return true
end

local function travelToLevel(pawn, level, teleport)
    local game = tonumber(level:match("^LS(%d)"))
    if not game then
        log("travel: %s isn't a level key", level)
        return false
    end
    if not findStreamData() then return false end -- BP_LoadIntoLevel reads it; make sure it's loaded
    local s = { level = level, started = os.clock(), settled = 0, teleport = teleport }
    local box, kind = dialogue.up()
    if box and not dialogue.speakerGone(box) then
        s.closing = os.clock()
        travel = s
        log("travel: a %s is up (%s); pressing Enter through it before loading %s", kind, dialogue.describe(box), level)
        return true
    end
    if box then
        log("travel: a %s is up with its speaker gone (%s); loading %s anyway, it stays drawn", kind,
            dialogue.describe(box), level)
    end
    if not load(pawn, s) then return false end
    travel = s
    return true
end

local function updateTravelClose(pc, pawn, s)
    local now = os.clock()
    local box, kind = dialogue.up()
    if box then
        s.clearSince = nil
        if now - s.closing < TRAVEL_CLOSE_FOR and not dialogue.speakerGone(box) then
            dialogue.advance(TRAVEL_CLOSE_EVERY)
            return
        end
        log("travel: the %s is still up after %.0f s (%s); loading %s anyway", kind, now - s.closing,
            dialogue.describe(box), s.level)
    else
        dialogue.advance() -- nothing up: logs the box closing
        s.clearSince = s.clearSince or now
        if now - s.clearSince < TRAVEL_CLOSE_QUIET then return end
        log("travel: conversation over after %.1f s; loading %s", now - s.closing, s.level)
    end
    s.closing = nil
    if not load(pawn or pc, s) then travel = nil end
end

local function updateTravel(pawn, pc, cmc, r)
    local s = travel
    if not s or s.closing then return end
    if os.clock() - s.started > TRAVEL_TIMEOUT then
        travel = nil
        log("travel: %s never loaded (still in %s); StartAtLevelCheckpoint did nothing",
            s.level, tostring(levels.current(pawn)))
        return
    end
    if levels.current(pawn) ~= s.level then return end
    s.settled = (r.mode == 1 and not r.rootMotion) and s.settled + r.dt or 0
    local still = math.abs(r.vx or 0) + math.abs(r.vy or 0) + math.abs(r.vz or 0) < 1
    s.inLevel = still and (s.inLevel or 0) + r.dt or 0
    if s.settled < RELOAD_SETTLE and s.inLevel < IN_LEVEL_FALLBACK then return end
    travel = nil
    if s.settled < RELOAD_SETTLE then
        log("travel: arrived in %s after %.1f s (not walking: mode %s, still for %.0f s)", s.level,
            os.clock() - s.started, tostring(r.mode), s.inLevel)
    else
        log("travel: arrived in %s after %.1f s (%d skip press(es))", s.level, os.clock() - s.started, s.skips or 0)
    end
    if s.teleport then teleportToSpot(pawn, pc, cmc, "quickload") end
end

-- Skips an entry cutscene with real Space presses. Space is also Jump, so with a pawn only in game state 5.
local TRAVEL_SKIP_INTRO = true
local TRAVEL_SKIP_AFTER = 2
local TRAVEL_SKIP_EVERY = 1
local TRAVEL_NOTE_EVERY = 5
function quicksave.updateTravelIntro(pc)
    local s = travel
    if not s then return end
    local now = os.clock()
    local pawn = pc:IsValid() and pc.Pawn or nil
    local hasPawn = pawn ~= nil and pawn:IsValid()
    if s.closing then
        updateTravelClose(pc, hasPawn and pawn or nil, s)
        return
    end
    local state = gamestate.current(pc)
    local cutscene = state == gamestate.CUTSCENE
    if now >= (s.nextNote or s.started + TRAVEL_NOTE_EVERY) then
        s.nextNote = now + TRAVEL_NOTE_EVERY
        log("travel: %.0f s into %s: pawn=%s state=%s skips=%d", now - s.started, s.level, tostring(hasPawn),
            tostring(state), s.skips or 0)
    end
    if not TRAVEL_SKIP_INTRO or (hasPawn and not cutscene) then return end
    if now - s.started < TRAVEL_SKIP_AFTER or now < (s.nextSkip or 0) then return end
    s.nextSkip = now + TRAVEL_SKIP_EVERY
    realkeys.start()
    if realkeys.ready() and not frontend.open() then
        realkeys.tap(realkeys.SPACE)
        s.skips = (s.skips or 0) + 1
        if s.skips == 1 then
            log("travel: %s %.0f s into %s; pressing Space (skip) each %.0f s",
                hasPawn and "cutscene (game state 5)" or "no Spyro", now - s.started, s.level, TRAVEL_SKIP_EVERY)
        end
    end
end

function quicksave.request(kind)
    request = kind
end

local function update(pawn, pc, cmc, r, kind)
    if kind == "save" then
        saveSpot(pawn, pc, r)
    elseif kind == "load" then
        if spot and spot.level ~= levels.current(pawn) then
            travelToLevel(pawn, spot.level, true)
        else
            teleportToSpot(pawn, pc, cmc, "quickload")
        end
    elseif kind == "reload" then
        requestReload(pawn)
    elseif kind == "transporter" then
        dumpTransporter()
    end
    updateReload(pawn, pc, cmc, r)
    updateTravel(pawn, pc, cmc, r)
end

function quicksave.update(pawn, pc, cmc, r)
    local kind = request
    request = nil
    local ok, err = pcall(update, pawn, pc, cmc, r, kind)
    if not ok then
        reload = nil
        log("quicksave error: %s", tostring(err))
    end
end

-- For tools/replay.lua: no teleport at the end; onDone runs once the reload ended. False: nothing to reload.
function quicksave.reloadLevel(pawn, onDone)
    requestReload(pawn)
    if not reload then return false end
    reload.skipSpot = true
    reload.onDone = onDone
    return true
end

function quicksave.travel(pawn, level)
    return travelToLevel(pawn, level, false)
end

-- "start game"(game index, save slot) does nothing from inside a loaded level; lib/gameswap.lua swaps games.
function quicksave.startGame(pawn, game)
    local ok, err = pcall(function()
        local statics = StaticFindObject("/Script/Falcon.Default__FalconGameplayStatics")
        local slot = statics:GetActiveSaveSlotIndex(pawn)
        local gs = UEHelpers.GetGameplayStatics():GetGameState(pawn)
        gs["start game"](gs, game - 1, slot)
    end)
    if not ok then log("travel: start game(Spyro %d) failed: %s", game, tostring(err)) end
    return ok
end

function quicksave.reloading()
    return reload ~= nil or request == "reload"
end

function quicksave.travelling()
    return travel ~= nil
end

-- The level keys (LS101 ... LS337) in the stream data table's order, or nil if it can't be read.
function quicksave.levelNames()
    return tryCall("DataTableFunctionLibrary:GetDataTableRowNames", function()
        local streamData = findStreamData()
        if not streamData then
            log("travel: %s not loaded", STREAM_DATA_TABLE)
            return nil
        end
        local lib = StaticFindObject("/Script/Engine.Default__DataTableFunctionLibrary")
        local out = {}
        lib:GetDataTableRowNames(streamData, out)
        local names = {}
        for _, n in ipairs(out.OutRowNames or out.RowNames or {}) do names[#names + 1] = asString(n) end
        return names
    end)
end

return quicksave
