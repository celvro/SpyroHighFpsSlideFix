-- Settle: is the level really ready for a test? Judged frame by frame in the game. Used by the command channel's
-- `settle` (lib/cmd.lua) and by lib/levelreset.lua's re-entry into a boss arena.
--
-- Ready means all of the following, continuously for `quiet` seconds:
--   - the probe's resume, travel and game swap are all finished;
--   - Spyro is in an LS### level (the given one, if any);
--   - every sublevel the world wants loaded and shown is (levels.pending). The coordinator's settle exists
--     because a probe reload started while sublevels were still streaming in crashed the game;
--   - he is not falling;
--   - no cinematic or text box is up.
--
-- A cinematic that is up is moved along the way a player would (unless skip is false), one press every
-- SKIP_EVERY seconds:
--   - Enter on a text box (lib/dialogue.lua);
--   - on a cutscene, a real Space (the SkipCutscene binding) through the key helper (lib/realkeys.lua).
-- A first visit to a level plays its intro this way. Nothing is ended from Lua. A text box whose speaker is
-- gone never closes, so checker.failed is set at once and the caller ends with that error.
--
-- What counts as a cutscene is the game's own state first (lib/gamestate.lua: 5 is a cutscene or an intro
-- movie). Space is also Jump, so it is pressed only in state 5. When the state can't be read, lib/igc.lua
-- decides and Space is pressed on its word, as before. When the state can be read and is not 5 but igc
-- still reports a cinematic, settle waits without pressing anything for at most IGC_TRUST seconds, then
-- believes the game. igc once reported a cinematic for 30 s in LS204 while Spyro was in play, and settle's
-- 29 presses were 29 jumps (2026-12-13).
local log = require("lib.log")

local settle = {}

local SETTLE_POLL = 0.2
local SKIP_EVERY = 1.0
local IGC_TRUST = 20

-- settle.new{ level = "LS###" or nil, quiet = s (1.5), skip = bool (true) } returns a checker. Call
-- checker:step(pawn, r) every frame (pawn may be nil). It returns the level once the level has been ready
-- for `quiet` s, nil until then. checker.why says what it is waiting for, and checker.skips counts the
-- keys it pressed. checker.failed is set when the level can never settle (a text box whose speaker is gone).
function settle.new(opts)
    opts = opts or {}
    local levels = require("lib.levels")
    local quicksave = require("tools.quicksave")
    local gameswap = require("lib.gameswap")
    local resume = require("lib.resume")
    local igc = require("lib.igc")
    local dialogue = require("lib.dialogue")
    local realkeys = require("lib.realkeys")
    local gamestate = require("lib.gamestate")
    local want = opts.level and opts.level:upper() or nil
    local quiet = opts.quiet or 1.5
    local skip = opts.skip ~= false
    local nextCheck, stableSince, nextSkip = 0, nil, 0
    local igcSince, igcIgnored = nil, false
    if skip then realkeys.start() end
    local self = { why = "starting", skips = 0 }
    local function press(key)
        if not (skip and os.clock() >= nextSkip and realkeys.ready()) then return end
        nextSkip = os.clock() + SKIP_EVERY
        self.skips = self.skips + 1
        if key == "Enter" then dialogue.advance() else realkeys.tap(realkeys.SPACE) end
        log("settle: %s up; pressed %s", self.why, key == "Enter" and "Enter" or "Space (skip)")
    end
    function self.step(_, pawn, r)
        local clock = os.clock()
        if clock < nextCheck then return nil end
        nextCheck = clock + SETTLE_POLL
        local level = pawn and levels.current(pawn) or nil
        local ready = false
        if resume.busy() then self.why = "resuming"
        elseif quicksave.travelling() then self.why = "travelling"
        elseif gameswap.running() then self.why = "swapping games"
        elseif not pawn then self.why = "no Spyro"
        elseif not (level and level:match("^LS%d+$")) then self.why = "no level"
        elseif want and level ~= want then self.why = "in " .. level
        else
            local pending = levels.pending(pawn)
            local state = gamestate.current(pawn)
            local box = dialogue.open()
            local cinematic = igc.active(level)
            -- The game says it is not in a cutscene but igc says otherwise: wait without pressing (Space
            -- would be a jump), and after IGC_TRUST s believe the game.
            if cinematic and state ~= nil and state ~= gamestate.CUTSCENE then
                igcSince = igcSince or clock
                if clock - igcSince > IGC_TRUST then
                    if not igcIgnored then
                        igcIgnored = true
                        log("settle: igc reports a cinematic in %s for %.0f s while the game state is %d; ignoring it",
                            level, clock - igcSince, state)
                    end
                    cinematic = false
                end
            else
                igcSince = nil
            end
            if pending ~= 0 then self.why = string.format("%s sublevel(s) streaming", tostring(pending))
            elseif box then
                -- Its speaker is gone (a travel left it up): no key will ever close it (lib/dialogue.lua).
                if dialogue.speakerGone(box) then
                    self.failed = string.format("text box in %s will never close, its speaker is gone: %s", level,
                        dialogue.describe(box))
                    self.why = self.failed
                    return nil
                end
                self.why = "text box in " .. level
                press("Enter")
            elseif state == gamestate.CUTSCENE then
                self.why = "cutscene (game state 5) in " .. level
                press("Space")
            elseif cinematic then
                self.why = "cinematic in " .. level
                if state == nil then press("Space")
                else self.why = string.format("%s (game state %d: waiting, no Space)", self.why, state) end
            elseif r and r.mode == 3 then self.why = "falling"
            else ready = true end
        end
        if not ready then
            stableSince = nil
            return nil
        end
        stableSince = stableSince or clock
        if clock - stableSince < quiet then return nil end
        return level
    end
    return self
end

return settle
