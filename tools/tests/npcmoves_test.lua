-- Drives lib/npcmoves.lua's random-AI feed against a model of a fodder AI (the Seashell Shore diving duck):
-- states Idle and Idle_Alt (3.333 s) and Wander (1.701 s), each ending in a random draw of Idle 25, Idle_Alt 25,
-- Wander 50 (re-entering the same state included), Wander writing a request of walk speed / frame time.
-- A recording at 30 FPS with one random seed is fed back to replays at 30 and ~320 FPS (jittered frames) with
-- other seeds: every entry of the replay (its state and when) must match the recording's, and a Wander
-- request must change from frame to frame at the high cap (npcwalk's live-request test).
-- Also: a recorded change that is not a random sibling (Alert, the player coming close) is never forced.
--
--   lua tools\tests\npcmoves_test.lua
--
-- Exits non-zero on a failure.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
package.path = here .. "\\ue4ss\\DevMods\\SpyroFpsProbe\\Scripts\\?.lua;" .. package.path

local logged = {}
package.loaded["lib.log"] = setmetatable({}, { __call = function(_, fmt, ...) logged[#logged + 1] = string.format(fmt, ...) end })
package.loaded["lib.paths"] = { modDir = "." }
package.loaded["lib.randomstates"] = {
    random = { ["BP_Duck_C"] = { "Idle,Idle_Alt,Wander" } },
    sources = { ["BP_Duck_C"] = { "State_FodderIdle", "State_FodderIdle_Alt", "State_FodderWander" } },
    wander = {},
}
local npcmoves = require("lib.npcmoves")

local failures = 0
local function check(ok, fmt, ...)
    if not ok then
        failures = failures + 1
        print("FAIL " .. string.format(fmt, ...))
    end
end

-- ---------------------------------------------------------------- the model

local nextAddress = 0x1000
local function fname(n) return { ToString = function() return n end } end
local function newComp(name, short, mode, duration)
    nextAddress = nextAddress + 16
    local c = { addr = nextAddress, name = name, short = short, duration = duration, State = { MovementMode = mode } }
    function c:IsValid() return true end
    function c:GetAddress() return self.addr end
    function c:GetFName() return fname(self.name) end
    function c:GetStateName() return fname(self.short) end
    return c
end

-- rng: a small LCG per AI, so the recording and each replay draw differently
local function rng(seed)
    local s = seed
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

local SPEED = 66.7
local function newDuck(seed)
    local states = {
        Idle = newComp("State_FodderIdle", "Idle", 0, 3.333),
        Idle_Alt = newComp("State_FodderIdle_Alt", "Idle_Alt", 0, 3.333),
        Wander = newComp("State_FodderWander", "Wander", 10, 1.701),
        Alert = newComp("State_FodderAlert", "Alert", 5, 1e9),
    }
    local fe = { CurrentState = states.Idle, time = 0 }
    function fe:IsValid() return true end
    function fe:GetCurrentStateTime() return self.time end
    function fe:BP_ChangeState_StateComponent(c, _) self.CurrentState = c self.time = 0 return true end
    local cmc = { RequestedVelocity = { X = 0, Y = 0, Z = 0 }, bHasRequestedVelocity = false }
    function cmc:IsValid() return true end
    local actor = {}
    function actor:IsValid() return true end
    local duck = { fe = fe, cmc = cmc, actor = actor, states = states, draw = rng(seed), log = {} }
    -- the AI's tick: the state's timer, a draw when it runs out, a request while wandering
    function duck:tick(t, dt, alertAt)
        local f = self.fe
        f.time = f.time + dt
        if alertAt and t >= alertAt and f.CurrentState ~= self.states.Alert then
            f.CurrentState, f.time = self.states.Alert, 0
        elseif f.time >= f.CurrentState.duration then
            local r = self.draw()
            local pick = r < 0.25 and "Idle" or (r < 0.5 and "Idle_Alt" or "Wander")
            f.CurrentState, f.time = self.states[pick], 0
        end
        if f.CurrentState.short == "Wander" then
            self.cmc.RequestedVelocity = { X = SPEED / dt, Y = 0, Z = 0 }
            self.cmc.bHasRequestedVelocity = true
        else
            self.cmc.RequestedVelocity = { X = 0, Y = 0, Z = 0 }
            self.cmc.bHasRequestedVelocity = false
        end
    end
    return duck
end

local function entryOf(duck, e) return { t = 0, state = duck.fe.CurrentState.short } end

local info = { covered = true, sets = { { Idle = true, Idle_Alt = true, Wander = true } },
               sources = { State_FodderIdle = true, State_FodderIdle_Alt = true, State_FodderWander = true } }

-- frame times: 30 FPS exact, or ~320 with jitter
local function frames(fps, seconds, jitter, seed)
    local r, list, t = rng(seed or 7), {}, 0
    while t < seconds do
        local dt = 1 / fps
        if jitter then dt = dt * (1 + (r() - 0.5) * jitter) end
        list[#list + 1] = dt
        t = t + dt
    end
    return list
end

-- Records a take: returns the CSV lines and the entries (state, time) the AI made.
local function record(seed, seconds, alertAt)
    local duck = newDuck(seed)
    local lines = {}
    local file = { write = function(_, s) for l in s:gmatch("[^\n]+") do lines[#lines + 1] = l end end }
    local e = { actor = duck.actor, fe = duck.fe, cmc = duck.cmc, name = "Duck_02", info = info }
    local st = { file = file, list = { e } }
    local entries, last = {}, nil
    local t = 0
    for _, dt in ipairs(frames(30, seconds)) do
        t = t + dt
        local before = duck.fe.CurrentState
        local beforeTime = duck.fe.time
        duck:tick(t, dt, alertAt)
        if duck.fe.CurrentState ~= before or duck.fe.time < beforeTime then entries[#entries + 1] = { t = t, state = duck.fe.CurrentState.short } end
        npcmoves.sampleRecord(st, t)
    end
    return lines, entries
end

-- Replays a take at `fps`: returns the entries the replayed AI made (after the feed), the requests it was fed.
local function replay(lines, seed, fps, seconds, alertAt, offset, accel)
    local i = 0
    local data = npcmoves.parseRecorded(function() i = i + 1 return lines[i] end)
    local d = data["Duck_02"]
    local duck = newDuck(seed)
    duck.fe.time = offset or 0
    duck.cmc.MaxAcceleration = accel -- the replay's AI timers can start apart from the recording's
    local e = { actor = duck.actor, fe = duck.fe, cmc = duck.cmc, name = "Duck_02", info = info,
                rows = d.rows, i = 1, fed = 0, mismatch = 0, chosen = 0, changes = d.changes, initial = d.initial,
                states = duck.states }
    -- the replay's map is by state name
    e.states = { Idle = duck.states.Idle, Idle_Alt = duck.states.Idle_Alt, Wander = duck.states.Wander, Alert = duck.states.Alert }
    local st = { list = { e }, request = { X = 0, Y = 0, Z = 0 }, logged = 0 }
    local entries, requests = {}, {}
    local leaks = 0
    local t = 0
    for _, dt in ipairs(frames(fps, seconds, fps > 30 and 0.3 or nil, seed)) do
        t = t + dt
        local before, beforeTime = duck.fe.CurrentState, duck.fe.time
        duck:tick(t, dt, alertAt)
        npcmoves._feed(st, t, dt)
        if duck.fe.CurrentState ~= before or duck.fe.time < beforeTime then entries[#entries + 1] = { t = t, state = duck.fe.CurrentState.short } end
        if duck.fe.CurrentState.short == "Wander" then requests[#requests + 1] = duck.cmc.RequestedVelocity.X
        elseif duck.cmc.bHasRequestedVelocity then leaks = leaks + 1 end
    end
    return entries, requests, e, leaks
end

-- tol per entry: a 30 FPS timer ends on the frame after it runs out, so each state can end up to a frame
-- later at 30 than at a high cap, and that adds up (the game's own timing, which the feed leaves alone)
local function compare(label, rec, rep, tol, perEntry)
    check(#rec == #rep, "%s: %d entries recorded, %d replayed", label, #rec, #rep)
    for k = 1, math.min(#rec, #rep) do
        local a, b = rec[k], rep[k]
        if a.state ~= b.state or math.abs(a.t - b.t) > tol + (perEntry or 0) * k then
            check(false, "%s: entry %d recorded %s at %.3f, replayed %s at %.3f", label, k, a.state, a.t, b.state, b.t)
            return
        end
    end
end

-- ---------------------------------------------------------------- cases

local SECONDS = 40
for _, recSeed in ipairs({ 11, 12, 13 }) do
    local lines, rec = record(recSeed, SECONDS)
    local wanders = 0
    for _, en in ipairs(rec) do if en.state == "Wander" then wanders = wanders + 1 end end
    check(wanders > 0, "seed %d: the recording never wanders", recSeed)

    -- without the feed the replays part (sanity: the model is random)
    for _, repSeed in ipairs({ 101, 202, 303 }) do
        local rep30 = replay(lines, repSeed, 30, SECONDS)
        compare(string.format("seed %d->%d at 30", recSeed, repSeed), rec, rep30, 1 / 30 + 1e-6)
        local rep320, requests, e, leaks = replay(lines, repSeed, 320, SECONDS)
        check(leaks == 0, "seed %d->%d: %d frames kept a request after a fed choice", recSeed, repSeed, leaks)
        -- timers that start apart: the draws are still paired in order
        for _, off in ipairs({ -0.3, 0.3 }) do
            local repOff = replay(lines, repSeed, 30, SECONDS, nil, off)
            for k = 1, #repOff do repOff[k].t = repOff[k].t + off end
            compare(string.format("seed %d->%d at 30, timers %+.1f s", recSeed, repSeed, off), rec, repOff, 1 / 30 + 1e-6)
        end
        compare(string.format("seed %d->%d at 320", recSeed, repSeed), rec, rep320, 0.01, 1 / 30)
        -- requests change from frame to frame at the high cap
        local same, n = 0, 0
        for k = 2, #requests do
            n = n + 1
            if requests[k] == requests[k - 1] then same = same + 1 end
        end
        check(n == 0 or same / n < 0.2, "seed %d->%d: %d of %d fed requests held still at 320", recSeed, repSeed, same, n)
        -- and their length is the walk speed over the replay's frame time (~320 * 66.7)
        if #requests > 0 then
            local avg = 0
            for _, r in ipairs(requests) do avg = avg + r end
            avg = avg / #requests
            check(avg > SPEED * 250 and avg < SPEED * 400, "seed %d->%d: fed request %.0f, want ~%.0f", recSeed, repSeed, avg, SPEED * 320)
        end
    end
end

-- above npcwalk's cap (acceleration 100: 40 FPS) the wander is not fed at 320, the choices still are
do
    local lines, rec = record(31, 30)
    local rep, _, e = replay(lines, 77, 320, 30, nil, nil, 100)
    check(e.fed == 0, "cap: %d wander frames fed above npcwalk's cap", e.fed)
    compare("cap: choices at 320", rec, rep, 0.01, 1 / 30)
    local _, _, e30 = replay(lines, 77, 30, 30, nil, nil, 100)
    check(e30.fed > 0, "cap: no wander fed at 30 FPS")
end

-- an Alert (the player coming close: not a random choice) is the game's own: never undone, never forced
do
    local lines, rec = record(21, 12, 7.0)
    local rep = replay(lines, 99, 320, 12, 7.0)
    check(rep[#rep].state == "Alert", "alert: the replay ends in %s", rep[#rep].state)
    local repNo = replay(lines, 99, 320, 12, nil)
    check(repNo[#repNo].state ~= "Alert", "alert: the replay was forced into Alert")
end

if failures == 0 then
    print(string.format("npcmoves_test: all passed (%d log lines)", #logged))
else
    print(string.format("npcmoves_test: %d failure(s)", failures))
    os.exit(1)
end
