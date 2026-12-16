-- Whether the level is ready for a test: nothing streaming, travelling, falling or playing for `quiet` seconds.
-- Cutscenes get Space only in the game's cutscene state, because Space is also Jump: docs/restart-loop.md.
local log = require("lib.log")

local settle = {}

local SETTLE_POLL = 0.2
local SKIP_EVERY = 1.0
local IGC_TRUST = 20

-- opts: level, quiet (1.5), skip (true). step(pawn, r) every frame returns the level once settled;
-- why says what it waits for, failed that it never will.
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
