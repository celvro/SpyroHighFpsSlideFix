-- Switching the playable character for a test: into Sheila's, Sgt Byrd's, Bentley's or Agent 9's minigame,
-- or back out to Spyro (tools/Invoke-Probe.ps1 play-as <name>; tools/replay.lua before a take recorded as
-- someone else).
--
-- Into a minigame: the route's entry stop for that character in this level (routes.txt notes the NPC's class,
-- e.g. BP_Sheila_SP3NPC_LS302_C), Spyro put on it as tools/minigame.lua does, then walked in with the world
-- tour's enterPlay inputs (stick forward; from 2.5 s also Jump tapped once a second, which closes the
-- conversation) until a pawn of that family holds the controller. Seashell Shore, 2026-11-20: Sheila
-- (BP_CPS3339_Sheila_LS305_C) took over 0.7 s into the walk.
-- Out again: lib/subworld.lua's Exit Area through the pause menu.
--
--   "play-as" lines  what it is switching to, and how it ended
local UEHelpers = require("UEHelpers")
local input = require("lib.input")
local levels = require("lib.levels")
local log = require("lib.log")
local routes = require("tools.routes")
local subworld = require("lib.subworld")

local playas = {}

-- Name families: the word in both the NPC's class (the route's note) and the playable pawn's class.
local FAMILIES = { "Sheila", "SgtByrd", "Byrd", "Bentley", "Agent9" }
local SPYRO = "CPS1999"           -- every Spyro pawn class (BP_CPS1999_Playable_C)
local WALK_TIMEOUT = 15           -- seconds of walking in before giving up
local SETTLE = 0.5                -- seconds standing on the spot before the walk

local state = nil -- { want, phase, t, ... } while a switch runs
local result = nil -- the last switch's outcome: { ok, text }

local function familyOf(name)
    name = tostring(name or "")
    if name:find(SPYRO, 1, true) or name:lower() == "spyro" then return "Spyro" end
    for _, family in ipairs(FAMILIES) do
        if name:lower():find(family:lower(), 1, true) then return family == "Byrd" and "SgtByrd" or family end
    end
    return nil
end
playas.familyOf = familyOf

-- The family of whoever holds the controller ("Spyro", "Sheila", ...), or the raw class name.
function playas.current(pawn)
    local class = subworld.character(pawn)
    return familyOf(class) or class, class
end

local function entryStop(level, family)
    routes.load()
    for _, stop in ipairs(routes.all()) do
        if stop.level == level and familyOf(stop.note) == family then return stop end
    end
    return nil
end

local function finish(ok, text, ...)
    local message = string.format(text, ...)
    result = { ok = ok, text = message }
    state = nil
    log("play-as: %s", message)
end

-- Starts switching to `name` (a family or a class name). Follow with update() every frame.
function playas.start(pawn, pc, name)
    local want = familyOf(name)
    if not want then
        result = { ok = false, text = string.format("no character called %s (Spyro, Sheila, SgtByrd, Bentley, Agent9)", tostring(name)) }
        log("play-as: %s", result.text)
        return false
    end
    result = nil
    if playas.current(pawn) == want then
        result = { ok = true, text = "already " .. want }
        return true
    end
    if want == "Spyro" then
        subworld.beginExit(pc)
        state = { want = want, phase = "exit", t = 0 }
        log("play-as: leaving the minigame for Spyro")
        return true
    end
    if playas.current(pawn) ~= "Spyro" then
        finish(false, "playing %s; switch to Spyro first", tostring(playas.current(pawn)))
        return false
    end
    local level, origin = levels.current(pawn)
    local stop = level and entryStop(level, want)
    if not (stop and origin) then
        finish(false, "no %s entry recorded for %s in routes.txt", want, tostring(level))
        return false
    end
    local x, y, z = routes.place(stop, origin)
    pawn:K2_TeleportTo({ X = x, Y = y, Z = z }, { Pitch = 0, Yaw = stop.yaw, Roll = 0 })
    pc:SetControlRotation({ Pitch = stop.ctrlPitch or 0, Yaw = stop.yaw, Roll = 0 })
    pcall(function() pawn.FollowCamera:ResetBehind(true) end)
    state = { want = want, phase = "settle", t = 0, pressed = false, note = stop.note }
    log("play-as: walking into %s (%s) to play as %s", stop.note, level, want)
    return true
end

function playas.running() return state ~= nil end
function playas.result() return result end

-- Every frame, paused or not (main.lua calls it before its pause check): leaving a minigame goes through
-- the pause menu, which stops game time, so the switch keeps its own clock.
function playas.update(pawn, pc, cmc)
    if not state then return end
    local now = os.clock()
    state.t = state.t + math.min(now - (state.clock or now), 0.1)
    state.clock = now
    if state.phase == "exit" then
        local outcome = subworld.updateExit(pc)
        if outcome == nil then return end
        if playas.current(pawn) == "Spyro" then finish(true, "back as Spyro") return end
        if state.t > 12 then finish(false, "still %s after leaving (%s)", tostring(playas.current(pawn)), outcome) end
        return
    end
    if playas.current(pawn) == state.want then
        pcall(function() input.clear(pawn, pc) end)
        finish(true, "%s took over after %.1f s", select(2, playas.current(pawn)), state.t)
        return
    end
    if state.phase == "settle" then
        input.hold({})
        input.apply(pawn, pc)
        if state.t >= SETTLE then state.phase, state.t = "walk", 0 end
        return
    end
    if state.t > WALK_TIMEOUT then
        pcall(function() input.clear(pawn, pc) end)
        finish(false, "%s never took over (walked into %s for %.0f s)", state.want, state.note, WALK_TIMEOUT)
        return
    end
    local tap = state.t > 2.5 and (state.t % 1.0) < 0.2
    input.hold({ leftY = 1 })
    if tap and not state.pressed then input.press("jump"); state.pressed = true end
    if not tap and state.pressed then input.release("jump"); state.pressed = false end
    input.apply(pawn, pc)
end

return playas
