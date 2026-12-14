-- How a replay, a reset (PgUp) or a recording (Home) puts a level back to a fresh entry before it starts
-- (tools/replay.lua). There are three cases (docs/findings/replay-world-state.md, "Spyro 3 hubs and boss
-- arenas"):
--
-- * An ordinary level is reset by reloading its gameplay sublevels (quicksave.reloadLevel), as before.
-- * A boss arena cannot be reset that way. A reload put Scorch's Pit (LS326) back to its level-start
--   state, but nothing started the fight again: the fight starts from the level entry (intro, text boxes,
--   then the fight), and a sublevel reload never replays that (2026-12-13).
--   - Travelling into the arena Spyro already stands in does re-enter it. LS326 measured 2026-12-14: intro
--     cutscene, Bentley's five text boxes, Zoe and Scorch back, 10.5 s with the settle's skips.
--   - So a boss arena is reset by travel plus settle (lib/settle.lua).
--   - A replay of a take recorded after such a reset starts the same way.
-- * Home inside a transport trigger (a portal, the airship to a boss) is refused. In the Evening Lake hub
--   (LS319) a hand recording reset beside the airship to Scorch's Pit. The game travelled to LS326 while the
--   hub's sublevels were reloading, and dropped Spyro into a black void (2026-12-13). From the same spot in
--   a game whose airship was not active, the reset worked (1.7 s, 2026-12-14).
--   - A reset that ends in another level than it started in fails at once, with that said, instead of
--     waiting out the settle and logging "never settled on the start spot".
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

-- The transport actor Spyro is overlapping, by name, or nil. It walks the object array once per class, so
-- call it on a key press, never per frame.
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

-- Reset `level` and call onDone(fresh, failed) once it is back:
--   fresh   true after a re-entry by travel. The level ran its own start, so the caller skips what stands
--           in for that after a sublevel reload (the player-ready call, the chest respawn).
--   failed  a reason when the reset did not end in `level` (the caller aborts), else nil.
-- Returns false when nothing could be reset, as quicksave.reloadLevel does.
function levelreset.reload(pawn, level, onDone)
    local quicksave = require("tools.quicksave")
    local levels = require("lib.levels")
    if not levelreset.byTravel(level) then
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

-- Every frame while a reset may be running (tools/replay.lua, while its run waits in the reload phase).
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

-- Drop a re-entry whose run was aborted. The travel itself goes on; only the callback is forgotten.
function levelreset.cancel()
    active = nil
end

function levelreset.busy()
    return active ~= nil
end

return levelreset
