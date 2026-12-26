-- Level input capture and replay (Home / End / PgUp): docs/probe.md. replay_<level>_<stamp>_inputs.csv holds a take's rows,
-- _ref.csv its trace, _run<cap>_<t>.csv a run's trace; replay_takes.txt has a line per take, "<level> <level>_<stamp>".
local UEHelpers = require("UEHelpers")
local actorstart = require("lib.actorstart")
local chestreset = require("lib.chestreset")
local divergence = require("lib.divergence")
local replayevents = require("lib.replayevents")
local replaytalk = require("lib.replaytalk")
local actortrace = require("lib.actortrace")
local anim = require("lib.anim")
local config = require("config")
local realkeys = require("lib.realkeys")
local input = require("lib.input")
local levels = require("lib.levels")
local levelreset = require("lib.levelreset")
local levelstate = require("lib.levelstate")
local log = require("lib.log")
local paths = require("lib.paths")
local playerready = require("lib.playerready")
local replaystate = require("lib.replaystate")
local skillpoints = require("lib.skillpoints")
local recordflag = require("lib.recordflag")
local npcmoves = require("lib.npcmoves")
local quicksave = require("tools.quicksave")
local overlay = require("tools.overlay")
local util = require("lib.util")

local num = util.num

local replay = {}

local SETTLE = 1.0       -- seconds standing on the start spot before the take plays
local SETTLE_MAX = 6.0   -- a start spot still falling/unplaced after this long aborts the run
local CAPTURE_FRAMES = 3 -- frames between reading the level, a long frame, and the take's first
local PLACE_TOLERANCE = 5 -- units from the take's start the settle accepts (horizontal)
local TAIL = 0.5         -- seconds of stillness written after the last input row
local PROGRESS_EVERY = 10 -- seconds of game time between "replay: ... s" progress lines
local INDEX = paths.modDir .. "\\replay_takes.txt"
local DIVERGENCES = paths.modDir .. "\\replay_divergences.txt" -- a line per run that parted from its recording
local DIVERGENCE_SHOWN = 60 -- real seconds the last divergence stays on the overlay after its run

-- bp: implemented by Spyro's Blueprint; the others are FalconCharacterInputComponent's own UFunctions.
local NATIVE_CLASS = "/Script/Falcon.FalconCharacterInputComponent:"
local BUTTONS = {
    { key = "jump",     event = "InputAction_FaceBottom",    bp = true },
    { key = "flame",    event = "InputAction_FaceRight",     bp = true },
    { key = "charge",   event = "InputAction_FaceLeft",      bp = false },
    { key = "shoulderL", event = "InputAction_ShoulderLeft",  bp = false },
    { key = "shoulderR", event = "InputAction_ShoulderRight", bp = false },
    { key = "triggerL", event = "InputAction_TriggerLeft",   bp = false },
    { key = "triggerR", event = "InputAction_TriggerRight",  bp = false },
}
local BUTTON_ORDER = { "jump", "charge", "flame", "shoulderL", "shoulderR", "triggerL", "triggerR" }

local held = {}          -- button key -> true while the player holds it (written by the hooks)
local hooked = {}        -- button key -> true once its event hook is registered
local hookFailed = {}    -- button key -> true once registering was tried and failed (logged then)
local hooksTriedAt = nil -- os.clock() of the last registration sweep that left something unhooked
local chargeFallback = false -- charge comes from the charging tag (its event could not be hooked)
local axisProbe = nil    -- which optional axis properties this component has (probed once)

local pending = nil      -- "record" or "replay", set by a key, handled in the game thread
local pendingMenu = nil  -- "toggle" or "cycle" for the take picker (Ins / Del)
local rec = nil          -- recording in progress
local recSoon = nil      -- { frames, opened } of a recording that starts once the level has been read
local run = nil          -- replay in progress
local pendingId = nil    -- the take a "play" request names (lib/cmd.lua), instead of the picker's
local pendingTrim = nil  -- { from, to } of a "play" request: only that part of the take (trimStart)
local finishListeners = {} -- called with { id, cap, reason, path, elapsed, resetOnly } when a run ends
local playListeners = {}   -- called with { id, cap, path } when a run starts playing the take (after reload and settle)
local lastSaved = nil    -- { id, frames, seconds } of the take the last recording saved
local lastDivergence = nil -- { text, untilClock } of the last run that parted from its recording, for the overlay

-- ---------------------------------------------------------------- take picker (Ins / Del) and overlay
local menuOpen = false
local menuTakes = {}     -- { { id, when }, ... } newest first, for menuLevel
local menuLevel = nil
local menuIndex = 1
local selected = nil     -- { level, id } the user picked; End prefers it over the newest

-- "<level>_<date>_142209" -> "14:22:09"
local function takeWhen(id)
    local h, m, s = id:match("_%d%d%d%d%d%d%d%d_(%d%d)(%d%d)(%d%d)$")
    return h and string.format("%s:%s:%s", h, m, s) or id
end

-- Every take recorded for a level, newest first (replay_takes.txt is appended, so newest is last).
local function takesFor(level)
    local list = {}
    local file = io.open(INDEX, "r")
    if file then
        for line in file:lines() do
            local lineLevel, id = util.stripBom(line):match("^(%S+)%s+(%S+)$")
            if lineLevel == level then table.insert(list, 1, { id = id, when = takeWhen(id) }) end
        end
        file:close()
    end
    return list
end

local keysShown = false -- F1
local fps = { shown = 0, seconds = 0, frames = 0 }
local recMark = nil     -- the recording's line on screen; read twice a second, as finding the level walks every sublevel

-- Shown with F1; keep it in step with main.lua's key binds. ASCII only (the widget's font).
local LEGEND = {
    "-- replay keys (F1 hides) --",
    "Home    record a take (again to stop)",
    "End     take picker / play selected / abort",
    "PgUp    reset level to the take's start",
    "Up/Down choose a take (picker open)",
    "F5      30 FPS      F6   60 FPS",
    "F7      120 FPS     F8   uncapped",
}

-- The arrows and the stick move the picker, not the character, whose own time all but stands still meanwhile.
-- Not 0: a zero-length frame leaves NaN in an animation. The keys still give speed, so that and the place are held too.
local STILL = 0.001
local stilled = nil -- { address of the pawn, its CustomTimeDilation before, where it stood }
local function holdStill(pawn, cmc)
    local address = pawn:GetAddress()
    if stilled and not (menuOpen and stilled.address == address) then
        if stilled.address == address then pawn.CustomTimeDilation = stilled.before end
        stilled = nil
    end
    if menuOpen and not stilled then
        local at = pawn:K2_GetActorLocation()
        stilled = { address = address, before = pawn.CustomTimeDilation, at = { X = at.X, Y = at.Y, Z = at.Z } }
        pawn.CustomTimeDilation = STILL
    end
    if stilled then
        cmc.Velocity = { X = 0, Y = 0, Z = 0 }
        local at = pawn:K2_GetActorLocation()
        if math.abs(at.X - stilled.at.X) + math.abs(at.Y - stilled.at.Y) + math.abs(at.Z - stilled.at.Z) > 0.5 then
            pawn:K2_SetActorLocation(stilled.at, false, {}, true)
        end
    end
end

local function recordingMark(pawn, dt, recording)
    fps.seconds, fps.frames = fps.seconds + (dt or 0), fps.frames + 1
    local due = fps.seconds >= 0.5
    if due then fps.shown, fps.seconds, fps.frames = math.floor(fps.frames / fps.seconds + 0.5), 0, 0 end
    if not recording then recMark = nil return end
    if due or not recMark then
        local level = levels.current(pawn)
        recMark = string.format("%d FPS  %s", fps.shown, level and levels.name(pawn, level) or "")
    end
    return recMark
end

local function drawOverlay(pc, pawn, r)
    local lines = {}
    local recording = rec ~= nil or recordflag.current() ~= nil
    local mark = recordingMark(pawn, r.dt, recording)
    if recording then
        lines[#lines + 1] = mark
    elseif run then
        local total = run.take.rows[#run.take.rows].t
        lines[#lines + 1] = string.format("[%s] %s  @%d fps   %s   %.1f/%.1fs    (End aborts)",
            run.resetOnly and "RESET" or "PLAY", run.take.id, run.cap, run.phase, run.elapsed or 0, total)
    end
    if lastDivergence and os.clock() < lastDivergence.untilClock then
        lines[#lines + 1] = "[DIVERGED] " .. lastDivergence.text
    end
    if menuOpen then
        lines[#lines + 1] = string.format("-- replay takes for %s  (Up/Down choose, End plays) --",
            tostring(menuLevel))
        if #menuTakes == 0 then
            lines[#lines + 1] = "   (none for this level -- Home records one)"
        else
            for i, take in ipairs(menuTakes) do
                lines[#lines + 1] = string.format("  %s %s  (%s)%s",
                    i == menuIndex and ">" or "  ", take.id, take.when, i == 1 and "   [newest]" or "")
            end
        end
        local cancelIdx = #menuTakes + 1
        lines[#lines + 1] = string.format("  %s [ cancel ]", menuIndex == cancelIdx and ">" or "  ")
    end
    local onlyMark = recording and #lines == 1 and not keysShown
    if keysShown then
        for _, text in ipairs(LEGEND) do lines[#lines + 1] = text end
    end
    if #lines == 0 then overlay.hide() else overlay.set(pc, table.concat(lines, "\n"), onlyMark) end
end


-- ---------------------------------------------------------------- capture: button hooks

-- The left stick of a frame whose Jump arrives as a real Space key, held back until that Jump has run.
local deferredStick = nil
local jumpPending = false -- a real Space change is on its way and its Jump has not run yet
local JUMP_WAIT_TICKS = 3 -- ticks a stick is held back for that Jump before it is sent as usual

local function sendDeferredStick()
    local d = deferredStick
    deferredStick, jumpPending = nil, false
    if d and d.pawn:IsValid() and d.pc:IsValid() then input.sendLeftStick(d.pawn, d.pc, d.x, d.y, d.prevY) end
end

local function hookButton(b, path)
    local fn = StaticFindObject(path)
    if not (fn and fn:IsValid()) then return false, "not found" end
    local ok, err = pcall(RegisterHook, path, function(context, pressed)
        local okGet, value = pcall(function() return pressed:get() end)
        if okGet and type(value) == "boolean" then held[b.key] = value or nil end
        if b.key == "jump" then
            if deferredStick then pcall(sendDeferredStick) else jumpPending = false end
        end
    end)
    if not ok then return false, tostring(err) end
    return true
end

-- Retried at most once a second: a StaticFindObject miss scans the object array.
local function registerHooks(pawn, pc)
    local missing = false
    for _, b in ipairs(BUTTONS) do
        if not hooked[b.key] and not hookFailed[b.key] then missing = true end
    end
    if not missing then return end
    if hooksTriedAt and os.clock() - hooksTriedAt < 1.0 then return end
    hooksTriedAt = os.clock()
    local component = input.component(pawn, pc)
    local bpPrefix = nil
    if component then
        local ok, full = pcall(function() return component:GetClass():GetFullName() end)
        local path = ok and type(full) == "string" and full:match("^%S+%s+(.+)$") or nil
        if path then bpPrefix = path .. ":" end
    end
    for _, b in ipairs(BUTTONS) do
        if not hooked[b.key] and not hookFailed[b.key] then
            local tried = {}
            -- Each class falls back to the other, for a character that overrides differently.
            local order = b.bp and { bpPrefix, NATIVE_CLASS } or { NATIVE_CLASS, bpPrefix }
            for _, prefix in ipairs(order) do
                if prefix then
                    local ok, why = hookButton(b, prefix .. b.event)
                    if ok then
                        hooked[b.key] = true
                        break
                    end
                    tried[#tried + 1] = string.format("%s (%s)", prefix .. b.event, tostring(why))
                end
            end
            if not hooked[b.key] and (bpPrefix or not b.bp) then
                hookFailed[b.key] = true
                if b.key == "charge" then
                    chargeFallback = true
                    log("replay: charge events not hookable; recording charge from the charging tag instead (%s)",
                        table.concat(tried, "; "))
                else
                    log("replay: %s not captured: %s", b.key, table.concat(tried, "; "))
                end
            end
        end
    end
end

-- ---------------------------------------------------------------- replay: forcing the stored stick
-- The charge reads the stored axes, which the engine's input tick resets to the hardware's 0: a hook restores the take's.
local INJECT_FUNCS = {
    InputAxisLeftStickX = "/CharacterCommon/Components/CharacterInputComponent/CharacterInputComponent_Spyro.CharacterInputComponent_Spyro_C:InputAxis_LeftStick_X",
    InputAxisLeftStickY = "/CharacterCommon/Components/CharacterInputComponent/CharacterInputComponent_Spyro.CharacterInputComponent_Spyro_C:InputAxis_LeftStick_Y",
    InputAxisRightStickX = "/CharacterCommon/Components/CharacterInputComponent/CharacterInputComponent_Spyro.CharacterInputComponent_Spyro_C:InputAxis_RightStick_X",
}
local injectAxes = nil       -- { InputAxisLeftStickX/Y = n, InputAxisRightStickX = n } while a replay drives; nil otherwise
local LEFT_STICK = { leftX = true, leftY = true } -- input.apply leaves these to input.sendLeftStick
-- The raw value of each stick event, which walking uses: for keys the stored axis is a smoothed ramp.
local rawAxes = {}
-- Calls of each stick event since the last trace row, in order (the trace's `evt` column).
local eventCalls = { InputAxisLeftStickX = {}, InputAxisLeftStickY = {} }
-- Pawn:AddMovementInput calls since the last trace row, as dirX, dirY, scale (the `ami` column).
local amiCalls = {}
local amiHooked = false
local amiTriedAt = nil
local amiTries = 0
-- Which spelling StaticFindObject answers to is unknown, so each is tried.
local AMI_PATHS = {
    "/Script/Engine.Pawn:AddMovementInput",
    "Function /Script/Engine.Pawn:AddMovementInput",
    "/Script/Engine.Default__Pawn:AddMovementInput",
}
local function registerAmiHook()
    if amiHooked then return end
    if amiTriedAt and os.clock() - amiTriedAt < 2.0 then return end
    amiTriedAt = os.clock()
    amiTries = amiTries + 1
    for _, path in ipairs(AMI_PATHS) do
        local fn = StaticFindObject(path)
        if fn and fn:IsValid() then
            local ok, err = pcall(RegisterHook, path, function(context, dir, scale)
                local okd, d = pcall(function() return dir:get() end)
                local oks, sc = pcall(function() return scale:get() end)
                if okd and type(d) == "table" and #amiCalls < 12 then
                    amiCalls[#amiCalls + 1] = string.format("%.2f|%.2f|%.3f", d.X or 0, d.Y or 0, oks and sc or 0)
                end
            end)
            if ok then
                amiHooked = true
                log("replay: AddMovementInput hook registered via %s", path)
            else
                log("replay: AddMovementInput hook failed on %s: %s", path, tostring(err))
                amiHooked = true -- do not retry a failing RegisterHook forever
            end
            return
        end
    end
    if amiTries == 5 then
        log("replay: AddMovementInput not found under any path (%d tries); the ami column stays empty", amiTries)
    end
end

local injectHooked = {}      -- property name -> true once its hook is registered
local injectTriedAt = nil    -- os.clock() of the last registration sweep that left one unhooked

local function registerInjectHooks()
    registerAmiHook()
    local missing = false
    for prop in pairs(INJECT_FUNCS) do if not injectHooked[prop] then missing = true end end
    if not missing then return end
    if injectTriedAt and os.clock() - injectTriedAt < 1.0 then return end
    injectTriedAt = os.clock()
    for prop, path in pairs(INJECT_FUNCS) do
        if not injectHooked[prop] then
            local fn = StaticFindObject(path)
            if fn and fn:IsValid() then
                local ok, err = pcall(RegisterHook, path, function(context, value)
                    local okv, raw = pcall(function() return value:get() end)
                    if okv and type(raw) == "number" then
                        rawAxes[prop] = raw
                        local calls = eventCalls[prop]
                        if calls and #calls < 12 then calls[#calls + 1] = string.format("%.3f", raw) end
                    end
                    if not injectAxes then return end
                    if prop == "InputAxisRightStickX" then
                        local okc, comp = pcall(function() return context:get() end)
                        if okc and comp and comp:IsValid() then
                            pcall(function() comp.InputAxisRightStickX = injectAxes.InputAxisRightStickX or 0 end)
                        end
                        return
                    end
                    if prop ~= "InputAxisLeftStickY" then return end
                    local okc, comp = pcall(function() return context:get() end)
                    if okc and comp and comp:IsValid() then
                        pcall(function()
                            comp.InputAxisLeftStickX = injectAxes.InputAxisLeftStickX or 0
                            comp.InputAxisLeftStickY = injectAxes.InputAxisLeftStickY or 0
                        end)
                    end
                end)
                if ok then
                    injectHooked[prop] = true
                    log("replay: stick injection hook on %s registered", prop)
                else
                    log("replay: could not hook %s (%s); the charge turn may not replay", prop, tostring(err))
                end
            end
        end
    end
end

-- ---------------------------------------------------------------- capture: axes

local function probeAxes(component)
    if axisProbe then return axisProbe end
    local probe = {}
    local function has(name)
        local ok, value = pcall(function() return component[name] end)
        return ok and type(value) == "number"
    end
    probe.ry = has("InputAxisRightStickY")
    probe.tl = has("InputAxisTriggerLeft")
    probe.tr = has("InputAxisTriggerRight")
    axisProbe = probe
    local missing = {}
    if not probe.ry then missing[#missing + 1] = "right stick Y" end
    if not probe.tl then missing[#missing + 1] = "trigger L" end
    if not probe.tr then missing[#missing + 1] = "trigger R" end
    if #missing > 0 then
        log("replay: this input component has no %s axis; recorded as 0", table.concat(missing, ", "))
    end
    return probe
end

local function readAxes(pawn, pc)
    local component = input.component(pawn, pc)
    if not component then return nil end
    local ok, axes = pcall(function()
        local probe = probeAxes(component)
        return {
            lx = component.InputAxisLeftStickX, ly = component.InputAxisLeftStickY,
            rx = component.InputAxisRightStickX,
            ry = probe.ry and component.InputAxisRightStickY or 0,
            tl = probe.tl and component.InputAxisTriggerLeft or 0,
            tr = probe.tr and component.InputAxisTriggerRight or 0,
        }
    end)
    return ok and axes or nil
end

-- ---------------------------------------------------------------- the trace both modes write

-- acc: the current acceleration's length; last, pend: the last and the pending movement input vector's.
local TRACE_HEADER = "t,dt,x,y,z,yaw,vx,vy,vz,speed,mode,custom_mode,charging,pressed_jump,montage,montage_pos,cam_yaw,acc,last,pend,ami,evt\n"

local function vectorLength(call)
    local ok, v = pcall(call)
    if not (ok and type(v) == "table" or ok and v ~= nil) then return -1 end
    local okLen, len = pcall(function() return math.sqrt((v.X or 0) ^ 2 + (v.Y or 0) ^ 2 + (v.Z or 0) ^ 2) end)
    return okLen and len or -1
end

local function inputDiagnostics(pawn)
    local cmc = nil
    pcall(function() cmc = pawn.CharacterMovement end)
    local acc = cmc and vectorLength(function() return cmc:GetCurrentAcceleration() end) or -1
    local last = vectorLength(function() return pawn:GetLastMovementInputVector() end)
    local pend = vectorLength(function() return pawn:GetPendingMovementInputVector() end)
    return acc, last, pend
end

local function writeTraceRow(file, t, r, pawn, origin)
    local s = anim.state(pawn)
    local acc, last, pend = inputDiagnostics(pawn)
    local ami = table.concat(amiCalls, ";")
    amiCalls = {}
    local evt = string.format("x:%s;y:%s",
        table.concat(eventCalls.InputAxisLeftStickX, "/"), table.concat(eventCalls.InputAxisLeftStickY, "/"))
    eventCalls.InputAxisLeftStickX, eventCalls.InputAxisLeftStickY = {}, {}
    file:write(string.format("%.5f,%.5f,%.3f,%.3f,%.3f,%.5f,%.3f,%.3f,%.3f,%.2f,%d,%d,%s,%s,%s,%.4f,%.3f,%.2f,%.4f,%.4f,%s,%s\n",
        t, num(r.dt), num(r.x) - origin.x, num(r.y) - origin.y, num(r.z), num(r.yaw),
        num(r.vx), num(r.vy), num(r.vz), num(r.speed), num(r.mode), num(r.customMode),
        tostring(r.charging), tostring(r.pressedJump), s.montage, s.position, num(r.camYaw),
        acc, last, pend, ami, evt))
end

-- ---------------------------------------------------------------- recording

local function startRecord(pawn, pc, r, opened)
    if run then
        log("replay: can't record while a replay is running (End aborts it)")
        return
    end
    local level, origin = levels.current(pawn)
    if not level then
        log("replay: the level name is unavailable; not recording")
        return
    end
    if not origin then
        origin = { X = 0, Y = 0 }
        log("replay: no LevelTransform for %s; recording absolute positions (comparable within this load only)", level)
    end
    if r.mode == 3 then
        log("replay: start on the ground, not falling; not recording")
        return
    end
    local id = string.format("%s_%s", level, os.date("%Y%m%d_%H%M%S"))
    local inputsPath = string.format("%s\\replay_%s_inputs.csv", paths.modDir, id)
    local refPath = string.format("%s\\replay_%s_ref.csv", paths.modDir, id)
    local inputs = io.open(inputsPath, "w")
    local ref = io.open(refPath, "w")
    if not inputs or not ref then
        if inputs then inputs:close() end
        if ref then ref:close() end
        log("replay: could not open %s", inputs and refPath or inputsPath)
        return
    end
    local rot = pawn:K2_GetActorRotation()
    local ctrl = pc:GetControlRotation()
    inputs:write(string.format("# v1|level=%s|cap=%s|origin=%.1f,%.1f|start=%.3f,%.3f,%.3f|rot=%.3f,%.3f,%.3f|ctrl=%.3f,%.3f|char=%s\n",
        level, tostring(require("lib.state").fpsCap or ""), origin.X, origin.Y,
        r.x - origin.X, r.y - origin.Y, r.z, rot.Pitch, rot.Yaw, rot.Roll, ctrl.Pitch, ctrl.Yaw, tostring(require("lib.subworld").character(pawn))))
    inputs:write("t,lx,ly,rx,ry,tl,tr," .. table.concat(BUTTON_ORDER, ",") .. ",rlx,rly,cpitch,cyaw\n")
    ref:write(TRACE_HEADER)
    rec = {
        id = id, level = level, origin = { x = origin.X, y = origin.Y },
        inputs = inputs, ref = ref, start = r.time, frames = 0,
    }
    if config.REPLAY_ACTORS then
        rec.actors = actortrace.open(string.format("%s\\replay_%s_ref_actors.csv", paths.modDir, id), rec.origin, pawn)
    end
    -- The chests already broken now stay broken in its replays; the rest come back whole (lib/chestreset.lua).
    if config.REPLAY_CHEST_RESET then chestreset.noteBroken(id, level) end
    if config.REPLAY_WORLD_STATE then skillpoints.hold(pawn, level) end
    if config.REPLAY_WORLD_STATE then replaystate.save(id, pawn) end -- spirit particles (lib/replaystate.lua)
    rec.ev = replayevents.open(id, true) -- pauses, text boxes and deaths (lib/replayevents.lua)
    rec.npc = npcmoves.openRecord(string.format("%s\\replay_%s_npcmoves.csv", paths.modDir, id), config.REPLAY_NPC_MOVES, config.REPLAY_RANDOM_AI)
    rec.opened = levelstate.begin(id, opened)
    recordflag.set(id)
    log("replay: RECORDING %s (stop with Home). Play the level; avoid dying.", id)
end

local function stopRecord(reason)
    local r = rec
    rec = nil
    if not r then return end
    recordflag.set(nil)
    skillpoints.release(true)
    r.inputs:close()
    r.ref:close()
    actortrace.close(r.actors)
    replayevents.close(r.ev)
    npcmoves.closeRecord(r.npc)
    levelstate.close(r.opened)
    local index = io.open(INDEX, "a")
    if index then
        index:write(string.format("%s %s\n", r.level, r.id))
        index:close()
    end
    log("replay: take %s saved, %d frames, %.1f s (%s)", r.id, r.frames, r.lastT or 0, reason)
    lastSaved = { id = r.id, frames = r.frames, seconds = r.lastT or 0 }
end

local function updateRecord(pawn, pc, r)
    registerHooks(pawn, pc)
    local axes = readAxes(pawn, pc)
    if not axes then return end -- no component this frame; the gap stays out of the file
    if chargeFallback then held.charge = r.charging or nil end
    rec.t = rec.frames == 0 and 0 or rec.t + r.dt
    local t = rec.t
    local flags = {}
    for i, key in ipairs(BUTTON_ORDER) do flags[i] = held[key] and "1" or "0" end
    rec.inputs:write(string.format("%.5f,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%s,%.9g,%.9g,%.5f,%.5f\n",
        t, num(axes.lx), num(axes.ly), num(axes.rx), num(axes.ry), num(axes.tl), num(axes.tr),
        table.concat(flags, ","),
        num(rawAxes.InputAxisLeftStickX or axes.lx), num(rawAxes.InputAxisLeftStickY or axes.ly),
        num(r.camPitch), num(r.camYaw)))
    writeTraceRow(rec.ref, t, r, pawn, rec.origin)
    actortrace.sample(rec.actors, t, r)
    replayevents.frame(rec.ev, t, pawn)
    levelstate.sampleRecord(rec.opened, t)
    npcmoves.sampleRecord(rec.npc, t) -- wanderers' requested moves (lib/npcmoves.lua)
    rec.frames = rec.frames + 1
    rec.lastT = t
end

-- ---------------------------------------------------------------- loading a take

local function newestTake(level)
    local file = io.open(INDEX, "r")
    if not file then return nil end
    local newest = nil
    for line in file:lines() do
        local lineLevel, id = util.stripBom(line):match("^(%S+)%s+(%S+)$")
        if lineLevel == level then newest = id end
    end
    file:close()
    return newest
end

local function loadTake(id)
    local path = string.format("%s\\replay_%s_inputs.csv", paths.modDir, id)
    local file = io.open(path, "r")
    if not file then
        log("replay: %s is missing", path)
        return nil
    end
    local header = file:read("l")
    local take = { id = id, rows = {} }
    for field in (header or ""):gmatch("([^|]+)") do
        local name, value = field:match("^%s*#?%s*(%w+)=(.*)$")
        if name == "level" then take.level = value end
        if name == "cap" then take.cap = tonumber(value) end
        if name == "origin" then take.originX, take.originY = value:match("^([%-%d%.]+),([%-%d%.]+)$") end
        if name == "start" then take.sx, take.sy, take.sz = value:match("^([%-%d%.]+),([%-%d%.]+),([%-%d%.]+)$") end
        if name == "rot" then take.pitch, take.yaw, take.roll = value:match("^([%-%d%.]+),([%-%d%.]+),([%-%d%.]+)$") end
        if name == "ctrl" then take.ctrlPitch, take.ctrlYaw = value:match("^([%-%d%.]+),([%-%d%.]+)$") end
        if name == "char" then take.char = value end -- who was playing; older takes have none
    end
    file:read("l") -- the column line
    for line in file:lines() do
        local fields = {}
        for field in line:gmatch("[^,]+") do fields[#fields + 1] = field end
        if #fields >= 7 + #BUTTON_ORDER then
            local row = {
                t = tonumber(fields[1]),
                lx = tonumber(fields[2]), ly = tonumber(fields[3]),
                rx = tonumber(fields[4]), ry = tonumber(fields[5]),
                tl = tonumber(fields[6]), tr = tonumber(fields[7]),
            }
            for i, key in ipairs(BUTTON_ORDER) do row[key] = fields[7 + i] == "1" end
            -- Old takes have no raw columns and replay from the stored values.
            row.rlx, row.rly = tonumber(fields[8 + #BUTTON_ORDER]), tonumber(fields[9 + #BUTTON_ORDER])
            -- Old takes have no camera: the game's own runs free.
            row.cpitch, row.cyaw = tonumber(fields[10 + #BUTTON_ORDER]), tonumber(fields[11 + #BUTTON_ORDER])
            if row.t then take.rows[#take.rows + 1] = row end
        end
    end
    file:close()
    -- Rows are one per frame at the take's cap, so the times come from the frame count (old takes' clock ran slow).
    if take.cap and take.cap > 0 and #take.rows > 1 then
        local frame = 0
        local prevRecorded = take.rows[1].t
        take.rows[1].t = 0
        for i = 2, #take.rows do
            local gap = take.rows[i].t - prevRecorded
            prevRecorded = take.rows[i].t
            frame = frame + math.max(1, math.floor(gap * take.cap + 0.5))
            take.rows[i].t = frame / take.cap
        end
    end
    for _, name in ipairs({ "sx", "sy", "sz", "pitch", "yaw", "roll", "ctrlPitch", "ctrlYaw" }) do
        take[name] = tonumber(take[name])
        if not take[name] then
            log("replay: %s has a broken header (%s); not replaying it", id, name)
            return nil
        end
    end
    if #take.rows == 0 then
        log("replay: %s has no input rows; not replaying it", id)
        return nil
    end
    return take
end

-- ---------------------------------------------------------------- trimming (from= / to=)
-- Not restored at a trimmed start: kills, gems and chests taken, AI timers, the camera's follow state.
local function readRefTrace(id)
    local path = string.format("%s\\replay_%s_ref.csv", paths.modDir, id)
    local file = io.open(path, "r")
    if not file then return nil end
    file:read("l")
    local rows = {}
    for line in file:lines() do
        local c = {}
        for field in line:gmatch("([^,]*),?") do
            c[#c + 1] = field
            if #c >= 13 then break end
        end
        local t = tonumber(c[1])
        if t then
            rows[#rows + 1] = { t = t, x = tonumber(c[3]), y = tonumber(c[4]), z = tonumber(c[5]), yaw = tonumber(c[6]),
                vx = tonumber(c[7]), vy = tonumber(c[8]), vz = tonumber(c[9]), speed = tonumber(c[10]), mode = tonumber(c[11]),
                charging = c[13] == "true" }
        end
    end
    file:close()
    return rows
end

-- The input row in effect at the end of the frame that ended at t (the last row with row.t <= t).
local function inputRowAt(take, t)
    local found = nil
    for i, row in ipairs(take.rows) do
        if row.t <= t + 1e-6 then found = i else break end
    end
    return found
end

local function anyButton(row)
    for _, key in ipairs(BUTTON_ORDER) do if row[key] then return true end end
    return false
end

-- The latest quiet frame at or before `from`: { t, ref = trace row, input = input row index }, or nil and why.
local function trimStart(take, from)
    local ref = readRefTrace(take.id)
    if not ref or #ref == 0 then return nil, "the take has no recorded trace (replay_" .. take.id .. "_ref.csv)" end
    local best = nil
    for _, row in ipairs(ref) do
        if row.t > from + 1e-6 then break end
        local i = inputRowAt(take, row.t)
        if row.mode == 1 and not row.charging and i and not anyButton(take.rows[i]) and row.x and row.yaw then
            best = { t = row.t, ref = row, input = i }
        end
    end
    if not best then return nil, string.format("no quiet frame (walking, no button held) at or before %.2f s", from) end
    return best
end

-- ---------------------------------------------------------------- replaying

local function finishRun(pawn, pc, reason)
    local s = run
    run = nil
    injectAxes = nil
    if not s then return end
    skillpoints.release(false)
    levelreset.cancel() -- a boss-arena re-entry still running for this run calls back no more
    input.clear(pawn, pc)
    if s.spaceDown then realkeys.up(realkeys.SPACE) end -- never leave the player's Space held
    deferredStick, jumpPending = nil, false
    if s.file then s.file:close() end
    actortrace.close(s.actors)
    npcmoves.closePlay(s.npc)
    if s.phase == "play" then levelstate.finish(s.opened) end
    local summary = { id = s.take.id, cap = s.cap, reason = reason, path = s.path,
                      elapsed = s.elapsed or 0, frames = s.frames or 0, resetOnly = s.resetOnly,
                      length = math.min(s.take.rows[#s.take.rows].t, s.untilT or math.huge),
                      from = s.startAt and s.startAt.t or nil }
    for _, listener in ipairs(finishListeners) do
        local okListener, listenerErr = pcall(listener, summary)
        if not okListener then log("replay: finish listener failed: %s", tostring(listenerErr)) end
    end
    if s.resetOnly then
        log("replay: level reset, Spyro is on the start of %s (%s)", s.take.id, reason)
        return
    end
    log("replay: run of %s at %d FPS %s after %.1f s of %.1f (%s)",
        s.take.id, s.cap, reason, s.elapsed or 0, s.take.rows[#s.take.rows].t,
        s.path or "no trace written")
end

-- ---------------------------------------------------------------- divergence check (lib/divergence.lua)

local function readRefActors(id)
    local file = io.open(string.format("%s\\replay_%s_ref_actors.csv", paths.modDir, id), "r")
    if not file then return nil end
    local chars = divergence.readActors(file:lines())
    file:close()
    return chars
end

-- Read while Spyro settles: it takes most of a second, which as the first frame of play moved him 0.4 s on in one step.
local function readFiles(s)
    s.recorded = replayevents.read(s.take.id)
    s.div = divergence.new(readRefTrace(s.take.id) or {})
    if config.REPLAY_ACTORS and s.path then s.div.actors = readRefActors(s.take.id) end
    s.npcData, s.npcSource = npcmoves.read(s.take.id, config.REPLAY_NPC_MOVES)
end

local function openDivergence(s)
    local d = s.div
    if not s.actors then d.actors = nil end
    if s.recorded then divergence.setTalks(d, s.recorded.talks) end
    if s.startAt then divergence.skipBefore(d, s.startAt.t) end
    s.ev = replayevents.open(s.take.id, false)
    s.talks = config.REPLAY_CLOSE_TALKS ~= false and replaytalk.plans(s.recorded, s.take.rows) or nil
    local chars = 0
    for _ in pairs(d.actors or {}) do chars = chars + 1 end
    log("replay: divergence check: %d recorded frames, %d character(s)%s, %s", #d.ref, chars,
        s.actors and "" or " (REPLAY_ACTORS off: characters not checked)",
        s.recorded and string.format("%d text box(es), %d death(s)", #s.recorded.talks, #s.recorded.deaths)
        or "no events file (an older take: text boxes and deaths not checked)")
end

-- The first point the run parted from its recording: logged, written to replay_divergences.txt, kept on the overlay,
-- and the run stopped there (config REPLAY_STOP_ON_DIVERGENCE). True when it was stopped.
local function diverged(s, pawn, pc, e)
    if s.divergence then return false end
    s.divergence = e
    local text = divergence.describe(e)
    log("replay: DIVERGED %s at %d FPS: %s", s.take.id, s.cap, text)
    local file = io.open(DIVERGENCES, "a")
    if file then
        file:write(string.format("%s %s cap=%d %s\n", os.date("%Y-%m-%d %H:%M:%S"), s.take.id, s.cap, text))
        file:close()
    end
    lastDivergence = { text = string.format("%s @%d: %s", s.take.id, s.cap, text), untilClock = os.clock() + DIVERGENCE_SHOWN }
    if config.REPLAY_STOP_ON_DIVERGENCE ~= false and not s.keepGoing then
        finishRun(pawn, pc, "DIVERGED " .. text)
        return true
    end
    return false
end

-- Each played frame, after its trace row. True when the run was stopped.
local function checkDivergence(s, pawn, pc, r)
    local d = s.div
    if not d then return false end
    for _, e in ipairs(replayevents.frame(s.ev, s.elapsed, pawn) or {}) do
        if e.kind == "pause" then
            s.pauseMatch, s.pauseNoted = nil, nil
        elseif e.kind == "box" and e.started then
            s.boxMatch = divergence.talkStarted(d, "box", e.t)
        elseif e.kind == "death" and not replayevents.recordedDeath(s.recorded, e.t) then
            local what = s.recorded and "Spyro died where the recording did not"
                or "Spyro died (an older take: whether the recording did is unknown)"
            d.events[#d.events + 1] = { kind = "death", t = e.t, what = what }
        end
    end
    local boxFor = replayevents.boxFor(s.ev, s.elapsed)
    if boxFor then divergence.talkLasting(d, "box", s.ev.boxAt, boxFor, s.boxMatch) end
    if s.talks then replaytalk.step(s.talks, s.elapsed, r.dt, s.ev.box) end
    for _, e in ipairs(divergence.step(d, s.elapsed, r.x - s.origin.x, r.y - s.origin.y, r.z, r.speed or 0, r.mode or 0, r.dt) or {}) do
        if e.kind == "gap" then log("replay: %s", divergence.describe(e)) end
    end
    if s.actors then divergence.stepActors(d, s.elapsed, s.actors.byName) end
    divergence.stepTalks(d, s.elapsed)
    local first = divergence.first(d)
    return first ~= nil and diverged(s, pawn, pc, first)
end

-- Switches to the character the take was recorded as; true when the caller must stop (a switch started or failed).
local afterSwitch = nil -- { kind = "play" | "reset", id, level } while a switch runs for a replay
local function switchFirst(pawn, pc, take, level, kind)
    if not take.char or take.char == "nil" then return false end
    local playas = require("lib.playas")
    local want = playas.familyOf(take.char) or take.char
    if playas.current(pawn) == want then return false end
    log("replay: %s was recorded as %s and %s is playing; switching first", take.id, take.char,
        tostring(select(2, playas.current(pawn))))
    if not playas.start(pawn, pc, want) then
        log("replay: cannot switch to %s (%s); not replaying it", want, playas.result().text)
        return true
    end
    afterSwitch = { kind = kind, id = take.id, level = level }
    return true
end

local function openedOf(id)
    if not config.REPLAY_LEVEL_STATE then return nil end
    local opened = levelstate.load(id)
    if not opened then log("replay: %s has no saved level (replay_%s_level.txt); it plays in the level as reset", id, id) end
    return opened
end

local function originOf(pawn)
    local _, o = levels.current(pawn)
    return { x = o and o.X or 0, y = o and o.Y or 0 }
end

local function restoreOpened(s, pawn, level, when)
    if s.opened then levelstate.restoreAndLog(s.opened, level, originOf(pawn), when) end
end

local function startReplay(pawn, pc, r, setFpsCap, trim)
    if rec then
        log("replay: can't replay while recording (Home stops the recording)")
        return
    end
    local level, origin = levels.current(pawn)
    if not level then
        log("replay: the level name is unavailable")
        return
    end
    local id = nil
    if selected and selected.level == level and newestTake(level) then
        for _, take in ipairs(takesFor(level)) do
            if take.id == selected.id then id = selected.id break end
        end
    end
    id = id or newestTake(level)
    if not id then
        log("replay: no take recorded for %s yet (Home records one)", level)
        return
    end
    log("replay: End will play %s (%s)", id, (selected and selected.id == id) and "picked in the menu" or "the newest take")
    local take = loadTake(id)
    if not take then return end
    if switchFirst(pawn, pc, take, level, "play") then return end
    local startAt, untilT = nil, trim and trim.to or nil
    if trim and trim.from and trim.from > 0 then
        local why
        startAt, why = trimStart(take, trim.from)
        if not startAt then
            log("replay: can't start %s at %.2f s: %s; not replaying it", id, trim.from, why)
            for _, listener in ipairs(finishListeners) do
                pcall(listener, { id = id, reason = "can't trim: " .. why, failed = true })
            end
            return
        end
        log("replay: trimmed: starting %s at %.3f s (asked %.2f; the latest quiet frame) at %.1f,%.1f,%.1f yaw %.1f v %.0f,%.0f,%.0f",
            id, startAt.t, trim.from, startAt.ref.x, startAt.ref.y, startAt.ref.z, startAt.ref.yaw,
            startAt.ref.vx or 0, startAt.ref.vy or 0, startAt.ref.vz or 0)
    end
    if untilT then log("replay: trimmed: stopping %s after %.2f s", id, untilT) end
    local state = require("lib.state")
    local cap = state.fpsCap or take.cap
    if not cap then
        cap = 30
        log("replay: no cap set this session and none in the take; using 30")
    end
    origin = origin or { X = 0, Y = 0 }
    local stamp = os.date("%Y%m%d_%H%M%S")
    local path = string.format("%s\\replay_%s_run%d_%s.csv", paths.modDir, id, cap, stamp)
    realkeys.start()
    local file = io.open(path, "w")
    if not file then
        log("replay: could not open %s", path)
        return
    end
    file:write(TRACE_HEADER)
    run = {
        take = take, cap = cap, file = file, path = path,
        origin = { x = origin.X, y = origin.Y },
        phase = "reload", next = 1, elapsed = 0, settled = 0, progressAt = PROGRESS_EVERY,
        keepGoing = trim and trim.keepGoing or false,
        -- Who was alive at the start frame, and where; nil for older takes.
        start = config.REPLAY_ACTOR_START and actorstart.read(take.id, startAt and startAt.t) or nil,
        startAt = startAt, untilT = untilT,
        world = config.REPLAY_WORLD_STATE and replaystate.read(take.id) or nil, -- lib/replaystate.lua
        opened = openedOf(take.id),
    }
    setFpsCap(cap)
    log("replay: camera: %s", take.rows[1] and take.rows[1].cyaw
        and "driving the recorded camera" or "old take, no camera data; the game's camera runs free")
    log("replay: replaying %s at %d FPS (%d input rows, %.1f s); End aborts", id, cap,
        #take.rows, take.rows[#take.rows].t)
    if config.REPLAY_CHEST_RESET then chestreset.clearSpawned() end
    replaystate.applyAndLog(pawn, run.world, "before the reload") -- the reloaded gates read it
    if config.REPLAY_WORLD_STATE then skillpoints.hold(pawn, level) end
    if not levelreset.reload(pawn, level, function(fresh, failed)
        if failed then if run then run.failed, run.phase = failed, "place" end return end
        if run then replaystate.applyAndLog(pawn, run.world, "after the reload") end
        -- The reloaded dialogue selectors missed the level's player-ready event.
        if config.REPLAY_PLAYER_READY and not fresh then playerready.notifyAndLog(level) end
        if run and run.start and not fresh then actorstart.removeAndLog(run.start, pawn, level) end
        if config.REPLAY_CHEST_RESET and not fresh then
            local broken, hadFile = chestreset.read(id)
            chestreset.respawnAndLog(level, broken, hadFile, pawn)
        end
        if run and not fresh then restoreOpened(run, pawn, level, "after the reload") end
        if run and run.phase == "reload" then run.phase = "place" end
    end) then
        log("replay: no sublevels to reload; replaying against the level as it stands")
        run.phase = "place"
    end
end

-- PgUp: a run that ends after the settle (resetOnly), with no trace file and no cap change.
local function startReset(pawn, pc, r)
    if rec then
        log("replay: can't reset while recording (Home stops the recording)")
        return
    end
    local level = levels.current(pawn)
    if not level then
        log("replay: the level name is unavailable")
        return
    end
    local id = nil
    if selected and selected.level == level then
        for _, take in ipairs(takesFor(level)) do
            if take.id == selected.id then id = selected.id break end
        end
    end
    id = id or newestTake(level)
    if not id then
        log("replay: no take recorded for %s, so there is no start to reset to (Home records one)", level)
        return
    end
    local take = loadTake(id)
    if not take then return end
    if switchFirst(pawn, pc, take, level, "reset") then return end
    local _, origin = levels.current(pawn)
    origin = origin or { X = 0, Y = 0 }
    run = {
        take = take, cap = require("lib.state").fpsCap or take.cap or 30, resetOnly = true,
        origin = { x = origin.X, y = origin.Y },
        phase = "reload", next = 1, elapsed = 0, settled = 0, progressAt = PROGRESS_EVERY,
        start = config.REPLAY_ACTOR_START and actorstart.read(take.id) or nil,
        world = config.REPLAY_WORLD_STATE and replaystate.read(take.id) or nil,
        opened = openedOf(take.id),
    }
    log("replay: resetting %s to the start of %s", level, id)
    if config.REPLAY_CHEST_RESET then chestreset.clearSpawned() end
    replaystate.applyAndLog(pawn, run.world, "before the reload")
    if not levelreset.reload(pawn, level, function(fresh, failed)
        if failed then if run then run.failed, run.phase = failed, "place" end return end
        if run then replaystate.applyAndLog(pawn, run.world, "after the reload") end
        if config.REPLAY_PLAYER_READY and not fresh then playerready.notifyAndLog(level) end
        if run and run.start and not fresh then actorstart.removeAndLog(run.start, pawn, level) end
        if config.REPLAY_CHEST_RESET and not fresh then
            local broken, hadFile = chestreset.read(id)
            chestreset.respawnAndLog(level, broken, hadFile, pawn)
        end
        if run and not fresh then restoreOpened(run, pawn, level, "after the reload") end
        if run and run.phase == "reload" then run.phase = "place" end
    end) then
        log("replay: no sublevels to reload; only moving Spyro to the start")
        run.phase = "place"
    end
end

-- Inside a portal or airship trigger a reload can set off the trip to another level.
local function insideTransport(pawn)
    local trigger = levelreset.transportOverlap(pawn)
    if trigger then
        log("replay: Spyro is inside %s's trigger, which can take him to another level; step out of it first. Not recording", trigger)
    end
    return trigger ~= nil
end

-- Home: records the level as the player has it, saved with the take for its replays (lib/levelstate.lua).
local function startRecordAsIs(pawn, pc, r)
    if run or r.mode == 3 or not config.REPLAY_LEVEL_STATE then startRecord(pawn, pc, r) return end -- says why not
    if insideTransport(pawn) then return end
    local level = levels.current(pawn)
    local opened = level and levelstate.capture(level, originOf(pawn))
    recSoon = { frames = CAPTURE_FRAMES, opened = opened }
end

-- Home with REPLAY_RESET_BEFORE_RECORD, and in a boss arena: resets the level as a replay's start does, puts Spyro
-- back where he stood, then records.
local function startRecordAfterReset(pawn, pc, r)
    if run then
        log("replay: can't record while a replay is running (End aborts it)")
        return
    end
    local level, origin = levels.current(pawn)
    if not level then
        log("replay: the level name is unavailable; not recording")
        return
    end
    if r.mode == 3 then
        log("replay: start on the ground, not falling; not recording")
        return
    end
    if insideTransport(pawn) then return end
    origin = origin or { X = 0, Y = 0 }
    local rot, ctrl = pawn:K2_GetActorRotation(), pc:GetControlRotation()
    local here = {
        id = "(the spot Home was pressed on)", rows = { { t = 0 } },
        sx = r.x - origin.X, sy = r.y - origin.Y, sz = r.z,
        pitch = rot.Pitch, yaw = rot.Yaw, roll = rot.Roll, ctrlPitch = ctrl.Pitch, ctrlYaw = ctrl.Yaw,
    }
    run = {
        take = here, cap = require("lib.state").fpsCap or 30, resetOnly = true, recordAfter = true,
        origin = { x = origin.X, y = origin.Y },
        phase = "reload", next = 1, elapsed = 0, settled = 0, progressAt = PROGRESS_EVERY,
    }
    log("replay: resetting %s before recording, as a replay's start would", level)
    if config.REPLAY_CHEST_RESET then chestreset.clearSpawned() end
    if not levelreset.reload(pawn, level, function(fresh, failed)
        if failed then if run then run.failed, run.phase = failed, "place" end return end
        if config.REPLAY_PLAYER_READY and not fresh then playerready.notifyAndLog(level) end
        -- No take yet, so every broken chest counts as one to put back.
        if config.REPLAY_CHEST_RESET and not fresh then chestreset.respawnAndLog(level, {}, true, pawn) end
        if run and run.phase == "reload" then run.phase = "place" end
    end) then
        log("replay: no sublevels to reload; recording the level as it stands")
        run.phase = "place"
    end
end

local function setControlRotation(pc, take)
    pcall(function() pc:SetControlRotation({ Pitch = take.ctrlPitch, Yaw = take.ctrlYaw, Roll = 0 }) end)
end

-- SetControlRotation alone does not move the follow camera. Stops at the first setter that lands.
local function cameraYawNow(pawn)
    local ok, yaw = pcall(function() return pawn.FollowCamera:GetCameraYaw() end)
    return ok and type(yaw) == "number" and yaw or nil
end

local function setCameraHeading(pawn, take)
    local cam, camErr = nil, nil
    local okCam, got = pcall(function() return pawn.FollowCamera end)
    if okCam then cam = got else camErr = got end
    if not (cam and cam:IsValid()) then
        log("replay: no FollowCamera on the pawn (%s); the recorded camera heading was not restored", tostring(camErr or got))
        return
    end
    local tries = {
        { "SetCameraPitchYaw", function() cam:SetCameraPitchYaw(take.ctrlPitch, take.ctrlYaw) end },
        { "SetCameraYaw",      function() cam:SetCameraYaw(take.ctrlYaw) end },
    }
    local before = cameraYawNow(pawn)
    for _, try in ipairs(tries) do
        local ok, err = pcall(try[2])
        local now = cameraYawNow(pawn)
        log("replay: camera %s(%.2f) -> %s; GetCameraYaw %s -> %s (want %.2f)", try[1], take.ctrlYaw,
            ok and "ok" or tostring(err), tostring(before), tostring(now), take.ctrlYaw)
        if ok and now and math.abs((now - take.ctrlYaw + 180) % 360 - 180) < 0.5 then return end
    end
end

-- Mouse look is not in the recorded axes, so the recorded camera is driven; the game's own camera is then not tested.
local driveCameraFailed = false
local lastCamYaw = nil -- the yaw driveCamera last set, to tell whether the game moved the camera since
local function driveCamera(pawn, pc, row)
    if not (row and row.cyaw) then return end
    local ok = pcall(function()
        pawn.FollowCamera:SetCameraPitchYaw(row.cpitch or 0, row.cyaw)
        pc:SetControlRotation({ Pitch = row.cpitch or 0, Yaw = row.cyaw, Roll = 0 })
    end)
    if ok then lastCamYaw = row.cyaw end
    if not ok and not driveCameraFailed then
        driveCameraFailed = true
        log("replay: driving the recorded camera failed; the game's own camera runs this replay")
    end
end

-- After an outside set the walking camera stays put, but a charge's native centering still steps it.
local function gameTurnedCamera(pawn)
    if not lastCamYaw then return false end
    local ok, yaw = pcall(function() return pawn.FollowCamera:GetCameraYaw() end)
    if not (ok and type(yaw) == "number") then return false end
    return math.abs((yaw - lastCamYaw + 180) % 360 - 180) > 0.01
end

-- Where the run starts, level-relative, shaped like a take's header.
local function spotOf(s)
    if s.spot then return s.spot end
    local take, at = s.take, s.startAt
    if not at then
        s.spot = take
    else
        local row = take.rows[at.input]
        s.spot = { sx = at.ref.x, sy = at.ref.y, sz = at.ref.z, pitch = take.pitch, yaw = at.ref.yaw, roll = take.roll,
                   ctrlPitch = row.cpitch or take.ctrlPitch, ctrlYaw = row.cyaw or take.ctrlYaw }
    end
    return s.spot
end

local function place(pawn, pc, cmc)
    local s = run
    local spot = spotOf(s)
    local x = spot.sx + s.origin.x
    local y = spot.sy + s.origin.y
    pawn:K2_TeleportTo({ X = x, Y = y, Z = spot.sz },
        { Pitch = spot.pitch, Yaw = spot.yaw, Roll = spot.roll })
    cmc.Velocity = { X = 0, Y = 0, Z = 0 }
    lastCamYaw = nil -- a new run: nothing set yet
    if not pcall(function() pawn.FollowCamera:ResetBehind(true) end) then
        pcall(function() pawn.FollowCamera:SetCameraYaw(spot.ctrlYaw) end)
    end
    setControlRotation(pc, spot)
    setCameraHeading(pawn, spot)
end

local function updateReplay(pawn, pc, cmc, r)
    local s = run
    if s.phase == "reload" then levelreset.update(pawn, r) return end -- quicksave or levelreset does the work; its callback moves us on
    if s.failed then finishRun(pawn, pc, "aborted: " .. s.failed) return end
    if s.phase == "place" or s.phase == "settle" then
        local _, o = levels.current(pawn)
        if o then s.origin.x, s.origin.y = o.X, o.Y end
    end
    if s.phase == "place" then
        if not s.resetOnly then readFiles(s) end
        place(pawn, pc, cmc)
        s.phase, s.settled = "settle", 0
        return
    end
    if s.phase == "settle" then
        s.settled = s.settled + r.dt
        input.hold({})
        input.apply(pawn, pc)
        setControlRotation(pc, spotOf(s)) -- hold the recorded camera heading until play starts
        local dx, dy = r.x - (spotOf(s).sx + s.origin.x), r.y - (spotOf(s).sy + s.origin.y)
        local off = math.sqrt(dx * dx + dy * dy)
        if off > PLACE_TOLERANCE and s.settled < SETTLE_MAX then
            place(pawn, pc, cmc)
            return
        end
        if r.mode == 3 and s.settled < SETTLE_MAX then return end -- let him land first
        if s.settled >= SETTLE_MAX and (off > PLACE_TOLERANCE or r.mode == 3) then
            finishRun(pawn, pc, "aborted: never settled on the start spot")
            return
        end
        -- Again once the reloaded actors' own start-up has run; early enough that its long frame is over by the start.
        if s.opened and not s.openedAgain and s.settled >= SETTLE / 2 then
            s.openedAgain, s.settled = true, SETTLE / 2
            restoreOpened(s, pawn, levels.current(pawn), "before the start")
            return
        end
        if s.settled < SETTLE then return end
        if s.resetOnly then
            actorstart.placeAndLog(s.start, s.origin, pawn) -- every character where the take started it
            finishRun(pawn, pc, "done")
            if s.recordAfter then startRecord(pawn, pc, r) end
            return
        end
        -- A real Space needs the key helper, and the Jump hook that sends the stick held back for it.
        local realReady = realkeys.ready() and hooked.jump == true
        if not realReady and s.settled < SETTLE_MAX then return end
        s.realJump = realReady
        s.phase, s.elapsed = "play", 0
        if s.startAt then
            local row = s.take.rows[s.startAt.input]
            s.elapsed = s.startAt.t
            s.progressAt = s.startAt.t + PROGRESS_EVERY
            s.prevStickY = row.rly or row.ly or 0
            local ref = s.startAt.ref
            pcall(function() cmc.Velocity = { X = ref.vx or 0, Y = ref.vy or 0, Z = ref.vz or 0 } end)
        end
        -- Placed only now: during the settle they would have wandered off again.
        actorstart.placeAndLog(s.start, s.origin, pawn)
        if s.world and s.world.spirit then replaystate.logGates() end
        -- Wanderers walk the take's moves, not new random ones (lib/npcmoves.lua).
        s.npc = npcmoves.openPlay(s.npcData, s.npcSource, config.REPLAY_NPC_MOVES, config.REPLAY_RANDOM_AI)
        if config.REPLAY_ACTORS and s.path then
            local actorsPath = s.path:gsub("%.csv$", "_actors.csv") -- one value: gsub also returns a count
            s.actors = actortrace.open(actorsPath, s.origin, pawn)
        end
        openDivergence(s)
        for _, listener in ipairs(playListeners) do
            local okListener, listenerErr = pcall(listener, { id = s.take.id, cap = s.cap, path = s.path })
            if not okListener then log("replay: play listener failed: %s", tostring(listenerErr)) end
        end
        log("replay: playing (Jump as %s)", s.realJump and "a real Space key"
            or "an injected input event: the key helper or the Jump hook never got ready, so a conversation will not close")
        return
    end
    -- "play". Jump is a real Space key: injected it never reaches a text box, and calling the box's press function
    -- freezes the game. A death is checked by checkDivergence: one the recording also had plays on through the respawn.
    local rows = s.take.rows
    local endedRow = s.sent and rows[s.sent] or nil
    -- A row holds the input its own frame used; what is sent now is used by the next frame, so pick by that frame's middle.
    local mid = s.elapsed + r.dt * 0.5
    while s.next < #rows and rows[s.next].t < mid do
        -- At a lower cap than the take's, a press shorter than one replayed frame is lost.
        s.next = s.next + 1
    end
    if s.next <= #rows and s.next ~= s.sent then
        local row = rows[s.next]
        s.stickX, s.stickY = row.rlx or row.lx, row.rly or row.ly
        input.hold({ rightX = row.rx, rightY = row.ry, triggerL = row.tl, triggerR = row.tr })
        s.curLx, s.curLy, s.curRx = row.lx, row.ly, row.rx
        for _, key in ipairs(BUTTON_ORDER) do
            if not (key == "jump" and s.realJump) and row[key] ~= input.held(key) then
                if row[key] then input.press(key) else input.release(key) end
            end
        end
        s.sent = s.next
    end
    -- A posted key acts a frame later than an injected event, so it goes out a row ahead.
    local spaceChanges = false
    if s.realJump then
        local ahead, midNext = s.next, s.elapsed + r.dt * 1.5
        while ahead < #rows and rows[ahead].t < midNext do ahead = ahead + 1 end
        local want = rows[ahead] and rows[ahead].jump == true
        if want ~= (s.spaceDown == true) then
            s.spaceDown = want
            if want then realkeys.down(realkeys.SPACE) else realkeys.up(realkeys.SPACE) end
        end
        if want ~= (s.spaceWas == true) then
            s.spaceWas = want
            jumpPending, s.holdFrom, s.holdTicks = true, s.elapsed + r.dt * 0.5, JUMP_WAIT_TICKS
        end
    end
    -- The Jump did not run in its frame (a text box took the Space): its stick is dropped.
    if deferredStick then
        deferredStick = nil
        if not s.lateStickNoted then
            s.lateStickNoted = true
            log("replay: a Space press did not run Jump in time (a text box took it?); a frame's stick was dropped")
        end
    end
    if jumpPending and s.holdTicks and s.elapsed > s.holdFrom then
        spaceChanges = true
        s.holdTicks = s.holdTicks - 1
        if s.holdTicks <= 0 then jumpPending = false end
    end
    injectAxes = { InputAxisLeftStickX = s.curLx or 0, InputAxisLeftStickY = s.curLy or 0,
                   InputAxisRightStickX = s.curRx or 0 }
    -- The sticks are turned by the ended frame's camera. The next frame's is set after them, unless the game's charge
    -- centering steps the camera itself.
    local gameTurns = gameTurnedCamera(pawn)
    driveCamera(pawn, pc, endedRow)
    input.apply(pawn, pc, LEFT_STICK)
    if spaceChanges then
        -- The engine runs Jump before the axis events, so the Jump hook sends this stick.
        deferredStick = { pawn = pawn, pc = pc, x = s.stickX or 0, y = s.stickY or 0, prevY = s.prevStickY or 0 }
    else
        input.sendLeftStick(pawn, pc, s.stickX or 0, s.stickY or 0, s.prevStickY or 0)
    end
    -- The Y the engine's stored axis held when the next frame's X event runs (sendLeftStick's prevY).
    s.prevStickY = s.stickY or 0
    local nextRow = s.sent and rows[s.sent] or nil
    local chargePress = nextRow and nextRow.charge and not (endedRow and endedRow.charge)
    if not gameTurns and not chargePress then driveCamera(pawn, pc, nextRow) end
    writeTraceRow(s.file, s.elapsed, r, pawn, s.origin)
    actortrace.sample(s.actors, s.elapsed, r) -- every other character, and who died (config REPLAY_ACTORS)
    levelstate.hold(s.opened, s.elapsed)
    npcmoves.feed(s.npc, s.elapsed, r.dt) -- wanderers' next moves from the take (config REPLAY_NPC_MOVES)
    if checkDivergence(s, pawn, pc, r) then return end
    if s.elapsed >= s.progressAt then
        s.progressAt = s.progressAt + PROGRESS_EVERY
        log("replay: %.0f / %.0f s", s.elapsed, rows[#rows].t)
    end
    s.elapsed = s.elapsed + r.dt
    s.frames = (s.frames or 0) + 1
    if s.elapsed > rows[#rows].t + TAIL or (s.untilT and s.elapsed > s.untilT) then finishRun(pawn, pc, "completed") end
end

-- ---------------------------------------------------------------- wiring

function replay.requestRecord() pending = "record" end
function replay.requestReplay() pending = "end" end
function replay.requestReset() pending = "reset" end

-- Plays one take by id (nil: the newest) without the picker. trim = { from = s, to = s, keepGoing = past a divergence }, each may be nil.
function replay.requestPlay(id, trim)
    pending, pendingId, pendingTrim = "play", id, trim
end

-- True while a replay is driving (or waiting out a reload): main.lua answers paused prompts for it.
function replay.running()
    return run ~= nil or afterSwitch ~= nil -- a character switch for a replay counts (switchFirst)
end

-- main.lua calls this on every tick the game stands still. A text box's pause is recorded with a take and checked in
-- its runs: one the recording did not have, or one the run sits in for longer, stops the run (lib/divergence.lua).
function replay.paused(pawn, pc)
    if rec then replayevents.paused(rec.ev, rec.lastT or 0) end
    local s = run
    if not (s and s.phase == "play" and s.div) then return end
    local at, seconds, talk = replayevents.paused(s.ev, s.elapsed)
    if not talk then return end -- the pause menu
    if not s.pauseNoted then
        s.pauseNoted = true
        s.pauseMatch = divergence.talkStarted(s.div, "pause", at)
    end
    divergence.talkLasting(s.div, "pause", at, seconds, s.pauseMatch)
    local first = divergence.first(s.div)
    if first then
        local ok, err = pcall(diverged, s, pawn, pc, first)
        if not ok then log("replay: divergence report failed: %s", tostring(err)) end
    end
end

function replay.recording()
    return rec ~= nil
end

-- The take the last recording saved ({ id, frames, seconds }), or nil.
function replay.lastSaved()
    return lastSaved
end

-- Every take recorded for a level, newest first: { { id, when }, ... }.
function replay.takes(level)
    return takesFor(level)
end

-- fn({ id, cap, reason, path, elapsed, frames, length, from, resetOnly }) when a run or a reset ends; times are game seconds.
function replay.onFinish(fn)
    finishListeners[#finishListeners + 1] = fn
end

-- fn({ id, cap, path }) on the frame a run starts playing the take, after the reload and the settle.
function replay.onPlay(fn)
    playListeners[#playListeners + 1] = fn
end

-- Up / Down arrows: move the take-picker selection (only while it is open).
function replay.menuUp()   pendingMenu = "up" end
function replay.menuDown() pendingMenu = "down" end

-- F1: the list of keys on or off.
function replay.toggleKeys() keysShown = not keysShown end

-- The picker has #menuTakes entries plus a trailing cancel slot, so the count is one more.
local function menuCount() return #menuTakes + 1 end

local function selectIndex(i)
    menuIndex = i
    if menuTakes[menuIndex] then
        selected = { level = menuLevel, id = menuTakes[menuIndex].id }
        log("replay: selected %d/%d  %s (%s)%s", menuIndex, #menuTakes,
            menuTakes[menuIndex].id, menuTakes[menuIndex].when, menuIndex == 1 and "  [newest]" or "")
    else
        selected = nil -- the cancel slot
        log("replay: selected [ cancel ] (End closes the picker)")
    end
end

-- Open the picker for the level Spyro is in (End, when nothing is running and it is closed).
local function openMenu(pawn)
    local level = levels.current(pawn)
    menuOpen, menuLevel = true, level
    menuTakes = level and takesFor(level) or {}
    selectIndex(1)
    if #menuTakes == 0 then
        log("replay: no takes for %s yet (Home records one). End again closes this.", tostring(level))
    else
        log("replay: take picker open for %s (%d take%s); Up/Down choose, End plays, Home records",
            tostring(level), #menuTakes, #menuTakes == 1 and "" or "s")
    end
end

local function handleMenu(pawn)
    local kind = pendingMenu
    pendingMenu = nil
    if not kind or not menuOpen then return end
    local n = menuCount()
    if kind == "up" then
        selectIndex((menuIndex - 2) % n + 1)
    elseif kind == "down" then
        selectIndex(menuIndex % n + 1)
    end
end

local nextChestCheck = 0

function replay.update(pawn, pc, cmc, r, setFpsCap)
    -- A replay or reset waiting for a character switch (switchFirst) goes ahead once it is done.
    if afterSwitch and not require("lib.playas").running() then
        local waited = afterSwitch
        afterSwitch = nil
        local result = require("lib.playas").result()
        if result and result.ok then
            selected = { level = waited.level, id = waited.id }
            if waited.kind == "play" then pending, pendingId = "play", waited.id else pending = "reset" end
        else
            log("replay: the switch failed (%s); %s not started", result and result.text or "?", waited.id)
            for _, listener in ipairs(finishListeners) do
                pcall(listener, { id = waited.id, reason = "character switch failed", failed = true })
            end
        end
    end
    local kind = pending
    pending = nil
    local ok, err = pcall(function()
        if kind == "record" then
            menuOpen = false
            if rec then
                stopRecord("stopped with Home")
            elseif run and run.recordAfter then
                finishRun(pawn, pc, "recording cancelled with Home during its reset")
            elseif recSoon then
                recSoon = nil
                log("replay: recording cancelled with Home before it started")
            elseif config.REPLAY_RESET_BEFORE_RECORD == true
                or config.REPLAY_RESET_BEFORE_RECORD == "arenas" and levelreset.byTravel(levels.current(pawn)) then
                startRecordAfterReset(pawn, pc, r)
            else
                startRecordAsIs(pawn, pc, r)
            end
        elseif kind == "reset" then
            if run then finishRun(pawn, pc, "aborted by a reset") end
            menuOpen = false
            startReset(pawn, pc, r)
        elseif kind == "play" then
            local id, trim = pendingId, pendingTrim
            pendingId, pendingTrim = nil, nil
            if run then finishRun(pawn, pc, "aborted by a new replay") end
            menuOpen = false
            local level = levels.current(pawn)
            local known = id == nil
            for _, take in ipairs(level and takesFor(level) or {}) do
                if take.id == id then known = true end
            end
            if known then
                selected = id and { level = level, id = id } or nil
                startReplay(pawn, pc, r, setFpsCap, trim)
            else
                log("replay: %s is not a take for %s in replay_takes.txt; not replaying it", id, tostring(level))
                for _, listener in ipairs(finishListeners) do
                    pcall(listener, { id = id, reason = "unknown take", failed = true })
                end
            end
        elseif kind == "end" then
            if run then
                finishRun(pawn, pc, "aborted with End")
            elseif menuOpen then
                menuOpen = false
                if selected then
                    startReplay(pawn, pc, r, setFpsCap) -- plays `selected`
                else
                    log("replay: picker cancelled")
                end
            else
                openMenu(pawn)
            end
        end
        registerInjectHooks()
        handleMenu(pawn)
        holdStill(pawn, cmc)
        -- Chests spawned for a replay live in the persistent level: clear them once Spyro has left.
        if config.REPLAY_CHEST_RESET and os.clock() >= nextChestCheck then
            nextChestCheck = os.clock() + 1
            chestreset.update(levels.current(pawn))
        end
        if recSoon then
            recSoon.frames = recSoon.frames - 1
            if recSoon.frames <= 0 then
                local opened = recSoon.opened
                recSoon = nil
                startRecord(pawn, pc, r, opened)
            end
        end
        if rec then updateRecord(pawn, pc, r) end
        if run then
            registerHooks(pawn, pc) -- the Jump hook sends a stick held back for a real Space (updateReplay)
            updateReplay(pawn, pc, cmc, r)
        end
        drawOverlay(pc, pawn, r)
    end)
    if not ok then
        log("replay error: %s", tostring(err))
        recSoon = nil
        if rec then stopRecord("stopped by an error") end
        if run then
            local s = run
            run = nil
            if s.file then pcall(function() s.file:close() end) end
            pcall(function() input.clear(pawn, pc) end)
        end
    end
end

return replay
