-- Usage: the world tour (O, autotest.txt or review.txt): starts and stops a run and steps it from stop to stop; docs/probe.md.
-- autotest.txt options, space or line separated; an empty autotest.stop file stops a run:
--   restart                 start over instead of resuming autotest_progress.txt
--   caps=30,144             these framerate caps (0 is uncapped)
--   level=LS102,LS103       only these levels;  game=2  only that game's;  script=walk,enterPlay  only these scripts
--   stops=1083,1091         only these route ids;  part=2/3  the 2nd of 3 equal slices
--   nolead                  without Spyro's own abilities at the head of each level
--   kill, nohunt            kill mode (kill.lua);  without its hunt stops
--   review, all             one walk-in stop per spot, judged with F3/F4 (at 30 FPS);  every script at every spot
-- review.txt implies "review restart"; put "resume" in it to carry on.
local anim = require("lib.anim")
local igc = require("lib.igc")
local input = require("lib.input")
local invuln = require("lib.invuln")
local levels = require("lib.levels")
local log = require("lib.log")
local paths = require("lib.paths")
local arrive = require("tools.worldtour.arrive")
local plan = require("tools.worldtour.plan")
local play = require("tools.worldtour.play")
local review = require("tools.worldtour.review")
local samples = require("tools.worldtour.samples")

local worldtour = {}

local TRIGGER = paths.modDir .. "\\autotest.txt"
local STOP = paths.modDir .. "\\autotest.stop" -- an empty file that stops a run that is already going
local REVIEW_TRIGGER = paths.modDir .. "\\review.txt" -- a review run (options as in autotest.txt)

local requested = false
-- Shared with the other modules: options, caps, stops, plan, index, step (= plan[index]), phase, review.
local run = nil
local pendingRating = nil -- "fine" or "wrong", from F3/F4 in review mode, handled on the next update
local nextPoll = 0

local function readOptions()
    local path, text = TRIGGER, nil
    local file = io.open(TRIGGER, "r")
    if not file then
        path, file = REVIEW_TRIGGER, io.open(REVIEW_TRIGGER, "r")
        if not file then return nil end
    end
    text = file:read("a") or ""
    file:close()
    os.remove(path)
    if path == REVIEW_TRIGGER then text = text .. (text:find("resume") and " review" or " review restart") end
    local options = {}
    for word in text:gmatch("%S+") do
        local key, value = word:match("^(%w+)=(.*)$")
        if key then options[key] = value else options[word] = true end
    end
    return options
end

local function poll()
    if os.clock() < nextPoll then return end
    nextPoll = os.clock() + 1
    if run then
        local file = io.open(STOP, "r")
        if file then
            file:close()
            os.remove(STOP)
            requested = true
        end
    else
        local options = readOptions()
        if options then
            requested = true
            run = { options = options }
        end
    end
end

local function start(pawn, pc, cmc, options, setFpsCap)
    local stops = plan.stops(options)
    if #stops == 0 then
        log("autotest: no stops to run -- either routes.txt is empty (stand somewhere and press M) "
            .. "or this run's level=/script=/game= matched none of them")
        run = nil
        return
    end
    local index = 1
    plan.use(options) -- what the progress file's index has to belong to, before it is read
    if not options.restart then index = math.max(plan.savedIndex(), 1) end
    local caps = plan.caps(options)
    local steps = plan.build(stops, caps, options.review or options.nolead or options.kill)
    if index > #steps then index = 1 end
    run = { caps = caps, stops = stops, plan = steps, index = index, step = steps[index],
            phase = "start", started = os.clock(), review = options.review and { count = 0 } or nil }
    log("autotest: %d stops at %d framerates (%s), %d in all, starting at %d; each level is run at "
        .. "every framerate before the next one",
        #stops, #caps, table.concat(caps, "/"), #steps, run.index)
    setFpsCap(run.step.cap)
    arrive.start(run, pawn, pc, cmc)
end

local function givenUp(step)
    local level = step.entry.stop.level
    if run.skipLevel == level then return true end
    local game = tonumber(level:match("^LS(%d)"))
    return game ~= nil and run.skipGame == game
end

local function nextStop(pawn, pc, cmc, setFpsCap)
    local was = run.step
    run.index = run.index + 1
    run.step = run.plan[run.index]
    local dropped = 0
    while run.step and givenUp(run.step) do
        dropped = dropped + 1
        run.index = run.index + 1
        run.step = run.plan[run.index]
    end
    if dropped > 0 then
        log("autotest: skipped %d stop(s) of a level or game this run gave up on", dropped)
    end
    local now = run.step
    if not now then
        log("autotest: done, %d stops at %d framerates; %s", #run.stops, #run.caps, samples.CSV)
        if run.review then review.summary(run) end
        input.clear(pawn, pc)
        igc.close(pc, pawn, levels.current(pawn))
        igc.forget()
        invuln.clear()
        plan.forgetProgress()
        run = nil
        return
    end
    if not was or was.cap ~= now.cap or was.entry.stop.level ~= now.entry.stop.level then
        log("autotest: %s at %d FPS", now.entry.stop.level, now.cap)
        setFpsCap(now.cap)
    end
    plan.saveProgress(run.index)
    arrive.start(run, pawn, pc, cmc)
end

local function update(pawn, pc, cmc, r, setFpsCap)
    poll()
    if requested then
        requested = false
        if run and run.stops then
            log("autotest: stopped")
            input.clear(pawn, pc)
            anim.release(run.targetHeld)
            invuln.clear()
            run = nil
            return
        end
        start(pawn, pc, cmc, (run and run.options) or {}, setFpsCap)
        return
    end
    if not run or not run.stops then return end
    if pendingRating then
        local verdict = pendingRating
        pendingRating = nil
        review.rate(run, r, verdict)
    end
    if run.phase == "held" then return end
    invuln.update(pawn)
    -- Some phases hand straight on to the next in the same frame.
    if run.phase == "travel" and arrive.travel(run, pawn) then return end
    if run.phase == "switch" then arrive.switch(run, pawn); return end
    if run.phase == "grace" then arrive.grace(run, pawn, pc, cmc, r); return end
    if run.phase == "clearing" then arrive.start(run, pawn, pc, cmc); return end
    if run.phase == "refresh" then arrive.refresh(run, pawn, pc, cmc); return end
    if run.phase == "settle" then play.settle(run, r, pawn, pc, cmc); return end
    if run.phase == "approach" then play.approach(run, pawn, pc, cmc, r); return end
    if run.phase == "verify" then play.verify(run, pawn, pc, r); return end
    if run.phase == "dead" then play.dead(run, pawn, pc, r); return end
    if run.phase == "play" and play.step(run, pawn, pc, cmc, r) then return end
    if run.phase == "next" then nextStop(pawn, pc, cmc, setFpsCap) end
end

function worldtour.update(pawn, pc, cmc, r, setFpsCap)
    local ok, err = pcall(update, pawn, pc, cmc, r, setFpsCap)
    if not ok then
        log("autotest error: %s", tostring(err))
        input.clear(pawn, pc)
        if run then anim.release(run.targetHeld) end
        run = nil
    end
end

function worldtour.toggle()
    requested = true
end

function worldtour.reviewing()
    return run ~= nil and run.stops ~= nil and run.review ~= nil
end

function worldtour.rate(verdict)
    pendingRating = verdict
end

function worldtour.running()
    return run ~= nil and run.stops ~= nil
end

-- True during a level's lead stops, the ones the camera and jump trackers measure.
function worldtour.measuring()
    return run ~= nil and run.step ~= nil and run.step.measure == true
end

return worldtour
