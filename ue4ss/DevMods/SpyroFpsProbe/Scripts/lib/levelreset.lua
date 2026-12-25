-- Puts a level back to a fresh entry: docs/findings/replay-world-state.md. Boss arenas are re-entered by travel,
-- because a sublevel reload never starts their fight again.
local log = require("lib.log")

local levelreset = {}

-- The levels where the trilogy's bosses are fought (folder names in Falcon/Plugins/Levels). The shared
-- throne room LS338 is not one.
levelreset.BOSS_ARENAS = {
    LS106 = "Toasty", LS112 = "Doctor Shemp", LS118 = "Blowhard", LS124 = "Metalhead",
    LS130 = "Jacques", LS134 = "Gnasty Gnorc",
    LS208 = "Crush", LS219 = "Gulp", LS227 = "Ripto",
    LS308 = "Buzz", LS317 = "Spike", LS326 = "Scorch", LS335 = "Sorceress",
}

-- Actors whose trigger takes Spyro to another level: the hubs' portals and Spyro 3's airships to its bosses.
local TRANSPORT_CLASSES = {
    "BasePortal_C", "PortalTransporter_C", "PortalTransporterTarget_C", "SparxPortalReturn_C",
    "BP_AirshipController_C",
}

local TRAVEL_TIMEOUT = 90 -- travel plus settle; the LS326 entry took 15.7 s

local active = nil -- a boss-arena re-entry in progress: { level, onDone, checker, started }

function levelreset.byTravel(level)
    return level ~= nil and levelreset.BOSS_ARENAS[level] ~= nil
end

-- Walks the object array once per class: call it on a key press, never per frame.
function levelreset.transportOverlap(pawn)
    for _, class in ipairs(TRANSPORT_CLASSES) do
        local actors = FindAllOf(class)
        for _, actor in ipairs(actors or {}) do
            local hit = false
            pcall(function() hit = actor:IsValid() and pawn:IsOverlappingActor(actor) end)
            if hit then
                local name = class
                pcall(function() name = actor:GetFName():ToString() end)
                return name
            end
        end
    end
    return nil
end

-- onDone(fresh, failed): fresh after a travel, when the level ran its own start; failed: why it is not in `level`.
-- Returns false when nothing could be reset.
function levelreset.reload(pawn, level, onDone)
    local quicksave = require("tools.quicksave")
    local levels = require("lib.levels")
    if not levelreset.byTravel(level) then
        require("lib.levelstate").keepClasses(level)
        return quicksave.reloadLevel(pawn, function()
            local now = nil
            pcall(function() now = levels.current(pawn) end)
            if now ~= level then
                log("levelreset: the game left %s for %s during the reload (a portal or an airship trigger?)",
                    tostring(level), tostring(now))
                onDone(false, string.format("the game left %s for %s during the reset", tostring(level), tostring(now)))
                return
            end
            onDone(false, nil)
        end)
    end
    if not quicksave.travel(pawn, level) then return false end
    active = { level = level, onDone = onDone, started = os.clock(),
               checker = require("lib.settle").new({ level = level }) }
    log("levelreset: %s is a boss arena (%s); re-entering it by travel instead of reloading its sublevels",
        level, levelreset.BOSS_ARENAS[level])
    return true
end

function levelreset.update(pawn, r)
    local s = active
    if not s then return end
    local elapsed = os.clock() - s.started
    local level = s.checker:step(pawn, r)
    local failed = nil
    if not level then
        if s.checker.failed then
            failed = string.format("%s re-entered but cannot settle: %s", s.level, s.checker.failed)
        elseif elapsed <= TRAVEL_TIMEOUT then return
        else failed = string.format("%s not re-entered and settled after %.0f s: %s", s.level, elapsed, s.checker.why) end
    end
    active = nil
    if failed then log("levelreset: %s", failed)
    else log("levelreset: re-entered %s and settled after %.1f s (%d skip press(es))", s.level, elapsed, s.checker.skips) end
    local ok, err = pcall(s.onDone, true, failed)
    if not ok then log("levelreset: onDone failed: %s", tostring(err)) end
end

-- The travel itself goes on; only the callback is forgotten.
function levelreset.cancel()
    active = nil
end

function levelreset.busy()
    return active ~= nil
end

return levelreset
