-- The world tour's kill mode (autotest option `kill`): one stop per enemy class and level, attacked until it dies.
-- Methods come from the generated weakness.lua; docs/defeat-matrix.md, "Kill runs".
local log = require("lib.log")
local paths = require("lib.paths")

local kill = {}

local okTable, weakness = pcall(require, "tools.worldtour.weakness")
if not okTable then weakness = {} end

-- The scripts each method tries, one per attempt (scripts.lua).
local PLANS = {
    flame = { "killFlame", "killFlame", "killCharge" },
    flameBack = { "killFlameBack", "killFlameBack", "killFlameBack" },
    charge = { "killCharge", "killCharge", "killCharge" },
    none = { "killFlame", "killCharge", "killFlame" },
}
kill.MANUAL = { headbash = true, powerup = true, character = true, other = true, chase = true }
kill.SKIPPED = paths.modDir .. "\\autotest_killskip.txt"

-- A death state, as the defeat matrix reads one.
local DEATH = { "death", "dead", "instantdeath", "deathbyfire", "launchtodeath", "beastkilled", "shell_destroy" }

function kill.isDeath(state)
    state = tostring(state or ""):lower()
    for _, word in ipairs(DEATH) do
        if state:sub(1, #word) == word and (#state == #word or state:sub(#word + 1, #word + 1) == "_") then
            return true
        end
    end
    return false
end

local byNumber = nil
local function numberOf(class)
    return tostring(class):match("C[A-Z]S%d+%u?")
end

function kill.method(class)
    -- These run from him, which only a hand take can chase. Spyro 2's thieves fight.
    if tostring(class):match("CES[13]%d+_%a*Thief") then return "chase" end
    local m = weakness[class]
    if m then return m end
    if not byNumber then
        byNumber = {}
        for name, method in pairs(weakness) do
            local n = numberOf(name)
            -- The most hopeful method wins.
            if n and (not byNumber[n] or byNumber[n] == "none" or kill.MANUAL[byNumber[n]]) then byNumber[n] = method end
        end
    end
    local n = numberOf(class)
    return (n and byNumber[n]) or "none"
end

function kill.plan(method)
    return PLANS[method]
end

-- Enemies and fodder; not bosses or NPCs.
function kill.wanted(class)
    return tostring(class):match("^B?P?_?C[EF]S%d") ~= nil
end

kill.HUNT_MAX = 12      -- stops a marker may add per level, the nearest classes first
local HUNT_BESIDE = 250 -- how far from the target a hunt stop puts him

-- The step that closes a level: never played, expanded into stops at living classes the route has none for.
function kill.marker(level)
    return { level = level, x = 0, y = 0, z = 0, yaw = 0, ctrlPitch = 0, ctrlYaw = 0, originX = 0, originY = 0,
             script = "killHunt", note = "hunt", hunt = true }
end

-- Inserts the marker's stops right after it. Returns how many.
function kill.expand(run, pawn, levels, drive)
    local step = run.step
    local level = step.entry.stop.level
    local _, origin = levels.current(pawn)
    if not origin then return 0 end
    local tried = {}
    for _, s in ipairs(run.plan) do
        if s.entry.stop.level == level and s.pass == step.pass and not s.entry.stop.hunted then
            tried[tostring(s.entry.stop.note)] = true
        end
    end
    local me = pawn:K2_GetActorLocation()
    local nearest = {}
    for _, actor in ipairs(FindAllOf("PhasmidCharacter") or {}) do
        local ok = pcall(function() return actor:IsValid() end) and actor:IsValid()
        if ok and actor:GetAddress() ~= pawn:GetAddress() then
            local okClass, class = pcall(function() return actor:GetClass():GetFName():ToString() end)
            if okClass and kill.wanted(class) and not tried[class] and kill.plan(kill.method(class)) then
                local okState, state = pcall(function()
                    return actor.FalconEnemy:BP_GetCurrentStateName():ToString()
                end)
                if not (okState and kill.isDeath(state)) then
                    local loc = actor:K2_GetActorLocation()
                    local d = (loc.X - me.X) ^ 2 + (loc.Y - me.Y) ^ 2 + (loc.Z - me.Z) ^ 2
                    if not nearest[class] or d < nearest[class].d then
                        nearest[class] = { d = d, actor = actor, loc = loc }
                    end
                end
            end
        end
    end
    local list = {}
    for class, n in pairs(nearest) do list[#list + 1] = { class = class, d = n.d, actor = n.actor, loc = n.loc } end
    table.sort(list, function(a, b) return a.d < b.d end)
    local added = {}
    for i = 1, math.min(#list, kill.HUNT_MAX) do
        local t = list[i]
        local method = kill.method(t.class)
        local tries = kill.plan(method)
        local spot = drive.spotBeside(pawn, t.actor, { x = t.loc.X + 1, y = t.loc.Y, z = t.loc.Z }, HUNT_BESIDE)
            or { x = t.loc.X, y = t.loc.Y, z = t.loc.Z + 150, yaw = 0 }
        local stop = { level = level, x = spot.x, y = spot.y, z = spot.z, yaw = spot.yaw or 0, ctrlPitch = 0,
                       ctrlYaw = spot.yaw or 0, originX = origin.X, originY = origin.Y,
                       script = tries[1], note = t.class, killPlan = tries, killMethod = method, hunted = true }
        added[#added + 1] = { entry = { stop = stop, id = 90000 + i }, cap = step.cap, pass = step.pass }
    end
    for i = #added, 1, -1 do table.insert(run.plan, run.index + 1, added[i]) end
    log("autotest: kill hunt in %s: %d living class(es) with no route stop, %d stop(s) added",
        level, #list, #added)
    return #added
end

function kill.noteSkip(level, class, method)
    log("autotest: kill skips %s in %s: %s (a hand take)", class, level, method)
    local file = io.open(kill.SKIPPED, "a")
    if file then
        file:write(string.format("%s %s %s %s\n", os.date("%Y-%m-%d %H:%M:%S"), level, class, method))
        file:close()
    end
end

return kill
