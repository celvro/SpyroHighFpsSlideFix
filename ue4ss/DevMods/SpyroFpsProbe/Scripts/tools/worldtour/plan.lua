-- Which stops a world tour covers, in what order and at which framerates, and autotest_progress.txt.
local log = require("lib.log")
local paths = require("lib.paths")
local routes = require("tools.routes")
local scripts = require("tools.worldtour.scripts")
local kill = require("tools.worldtour.kill")

local plan = {}

local CAPS = { 30, 60, 144, 320 }
local REVIEW_CAPS = "30" -- a review is somebody watching, and what they judge is the spot, not the framerate
-- Spyro's own abilities, once each at the head of every level and pass, on the first stop's spot.
local LEAD_SCRIPTS = { "flame", "charge", "hop", "glide" }
local PROGRESS = paths.modDir .. "\\autotest_progress.txt"

-- "LS101,LS102" as a set.
local function wantedLevels(text)
    if not text then return nil end
    local set = {}
    for name in tostring(text):gmatch("[^,%s]+") do set[name:upper()] = true end
    return next(set) and set or nil
end

local function wantedScripts(text)
    if not text then return nil end
    local set = {}
    for name in tostring(text):gmatch("[^,]+") do set[(name:gsub("%s", ""))] = true end
    return set
end

-- Fodder, skipped: walk cycles and deaths only.
local FODDER = { "CFS", "GoatSheep" }

local function fodder(note)
    for _, name in ipairs(FODDER) do
        if tostring(note):find(name, 1, true) then return true end
    end
    return false
end

-- Minigame characters, whose walk stops are played as enterPlay: the only way into their subworlds.
local SUBWORLD_ENTRIES = { "Sheila", "SgtByrd", "Bentley", "Agent9" }

local function subworldEntry(note)
    for _, name in ipairs(SUBWORLD_ENTRIES) do
        if tostring(note):find(name, 1, true) then return true end
    end
    return false
end

-- Kill mode: one stop per enemy or fodder class per level, the route's flame one where it has both.
local function killStops(all, levels, game)
    local picked, seen, skipped = {}, {}, 0
    for index, stop in ipairs(all) do
        local wanted = (stop.script == "flame" or stop.script == "charge") and kill.wanted(stop.note)
            and (not levels or levels[stop.level:upper()])
            and (not game or stop.level:match("^LS(%d)") == tostring(game))
        local key = stop.level .. "|" .. tostring(stop.note)
        if wanted then
            local method = kill.method(stop.note)
            local tries = kill.plan(method)
            if not tries then
                if not seen[key] then kill.noteSkip(stop.level, stop.note, method) end
                seen[key] = "skip"
                skipped = skipped + 1
            elseif not seen[key] or (seen[key] ~= "skip" and stop.script == "flame" and seen[key].fromCharge) then
                local copy = {}
                for k, v in pairs(stop) do copy[k] = v end
                copy.script, copy.killPlan, copy.killMethod = tries[1], tries, method
                local entry = { stop = copy, id = index, fromCharge = stop.script == "charge" }
                if seen[key] then
                    for i, e in ipairs(picked) do if e == seen[key] then picked[i] = entry end end
                else
                    picked[#picked + 1] = entry
                end
                seen[key] = entry
            end
        end
    end
    log("autotest: kill mode, %d enemy class(es) to kill, %d left for a hand take", #picked, skipped)
    return picked
end

-- The stops this run covers, { stop, id } each, in level order. Reads routes.txt again.
function plan.stops(options)
    routes.load()
    if options.kill then
        local levels = wantedLevels(options.level)
        local picked = killStops(routes.all(), levels, tonumber(options.game))
        local markers = {}
        for _, e in ipairs(picked) do markers[e.stop.level] = true end
        for name in pairs(levels or {}) do markers[name] = true end
        if not options.nohunt then
            for name in pairs(markers) do picked[#picked + 1] = { stop = kill.marker(name), id = 0 } end
        end
        table.sort(picked, function(a, b)
            if a.stop.level ~= b.stop.level then return a.stop.level < b.stop.level end
            if (a.stop.hunt or false) ~= (b.stop.hunt or false) then return not a.stop.hunt end
            return a.id < b.id
        end)
        local k, n = tostring(options.part or ""):match("^(%d+)/(%d+)$")
        k, n = tonumber(k), tonumber(n)
        if k and n and n > 1 and k >= 1 and k <= n then
            local total, slice = #picked, {}
            for i = math.floor((k - 1) * total / n) + 1, math.floor(k * total / n) do slice[#slice + 1] = picked[i] end
            picked = slice
        end
        return picked
    end
    local all, picked, promoted, skipped = routes.all(), {}, 0, 0
    local only = wantedScripts(options.script)
    local levels = wantedLevels(options.level)
    local game = tonumber(options.game)
    -- enterPlay opens with the same walk-in, so a walk stop at the same character is dropped.
    local alsoTalks = {}
    for _, stop in ipairs(all) do
        if stop.script == "enterPlay" then alsoTalks[stop.level .. "|" .. stop.note] = true end
    end
    for index, stop in ipairs(all) do
        local duplicateWalk = stop.script == "walk" and alsoTalks[stop.level .. "|" .. stop.note]
            and not subworldEntry(stop.note)
        local script = stop.script
        if script == "walk" and subworldEntry(stop.note) then script = "enterPlay" end
        local wanted = (not levels or levels[stop.level:upper()])
            and (not game or stop.level:match("^LS(%d)") == tostring(game))
            and (not only or only[stop.script])
            and not duplicateWalk
        if wanted and fodder(stop.note) then
            wanted, skipped = false, skipped + 1
        end
        if wanted then
            if scripts.exists(script) then
                if script ~= stop.script then
                    local copy = {}
                    for key, value in pairs(stop) do copy[key] = value end
                    copy.script = script
                    stop = copy
                    promoted = promoted + 1
                end
                picked[#picked + 1] = { stop = stop, id = index }
            else
                log("autotest: stop %d (%s) has no script %q, skipped", index, stop.level, tostring(script))
            end
        end
    end
    if #picked == 0 and #all > 0 then
        log("autotest: none of the %d recorded stops match this run (level=%s script=%s game=%s)",
            #all, tostring(options.level), tostring(options.script), tostring(options.game))
    end
    if skipped > 0 then log("autotest: %d fodder stop(s) skipped", skipped) end
    if promoted > 0 then log("autotest: %d walk stop(s) in front of a minigame character played as enterPlay", promoted) end
    if options.review and not options.all then
        local rank = { enterPlay = 1, walk = 2, flame = 3, charge = 4 }
        local best, order = {}, {}
        for _, entry in ipairs(picked) do
            local s = entry.stop
            local key = string.format("%s|%.0f|%.0f|%s", s.level, s.x or 0, s.y or 0, tostring(s.note))
            local have = best[key]
            if not have then
                best[key] = entry
                order[#order + 1] = key
            elseif (rank[s.script] or 9) < (rank[have.stop.script] or 9) then
                best[key] = entry
            end
        end
        local before = #picked
        picked = {}
        for _, key in ipairs(order) do picked[#picked + 1] = best[key] end
        log("autotest: review keeps one stop per spot, %d of %d", #picked, before)
    end
    table.sort(picked, function(a, b)
        if a.stop.level ~= b.stop.level then return a.stop.level < b.stop.level end
        return a.id < b.id
    end)
    -- A lead stop has the id of its level's first picked stop.
    if options.stops then
        local wanted, kept = {}, {}
        for id in tostring(options.stops):gmatch("%d+") do wanted[tonumber(id)] = true end
        for _, entry in ipairs(picked) do
            if wanted[entry.id] then kept[#kept + 1] = entry end
        end
        log("autotest: stops= keeps %d of %d", #kept, #picked)
        picked = kept
    end
    local k, n = tostring(options.part or ""):match("^(%d+)/(%d+)$")
    k, n = tonumber(k), tonumber(n)
    if k and n and n > 1 and k >= 1 and k <= n then
        local total, slice = #picked, {}
        local first, last = math.floor((k - 1) * total / n) + 1, math.floor(k * total / n)
        for i = first, last do slice[#slice + 1] = picked[i] end
        log("autotest: part %d/%d keeps stops %d-%d of %d", k, n, first, last, total)
        picked = slice
    end
    return picked
end

-- 0 is uncapped.
function plan.caps(options)
    local caps = {}
    for value in tostring(options.caps or (options.review and REVIEW_CAPS or "")):gmatch("[^,]+") do
        local n = tonumber(value)
        if n then caps[#caps + 1] = n end
    end
    return #caps > 0 and caps or CAPS
end

-- Every (stop, cap) in run order: { entry = { stop, id }, cap, pass, measure }. `pass` tells repeats of one cap apart;
-- measure marks the lead stops.
function plan.build(stops, caps, noLead)
    local steps = {}
    local index = 1
    while index <= #stops do
        local level = stops[index].stop.level
        local last = index
        while last < #stops and stops[last + 1].stop.level == level do last = last + 1 end
        for pass, cap in ipairs(caps) do
            for _, script in ipairs(noLead and {} or LEAD_SCRIPTS) do
                local stop = {}
                for key, value in pairs(stops[index].stop) do stop[key] = value end
                stop.script = script
                stop.note = "Spyro " .. script
                steps[#steps + 1] = { entry = { stop = stop, id = stops[index].id }, cap = cap,
                                      pass = pass, measure = true }
            end
            for i = index, last do
                steps[#steps + 1] = { entry = stops[i], cap = cap, pass = pass }
            end
        end
        index = last + 1
    end
    return steps
end

local signature = nil

function plan.signature(options)
    options = options or {}
    return string.format("caps=%s|level=%s|script=%s|review=%s",
        tostring(options.caps or ""), tostring(options.level or ""),
        tostring(options.script or ""), tostring(options.review or false)
        .. (options.nolead and " nolead" or "")
        .. (options.kill and " kill" or "")
        .. (options.part and (" part=" .. tostring(options.part)) or "")
        .. (options.stops and (" stops=" .. tostring(options.stops)) or ""))
end

-- Called as a run starts, before savedIndex.
function plan.use(options)
    signature = plan.signature(options)
end

-- The first number is unused.
function plan.saveProgress(index)
    local file = io.open(PROGRESS, "w")
    if not file then return end
    file:write(string.format("%d %d %s\n", 1, index, signature or plan.signature(nil)))
    file:close()
end

function plan.savedIndex()
    local file = io.open(PROGRESS, "r")
    if not file then return 0 end
    local line = file:read("l") or ""
    file:close()
    local index = tonumber(line:match("^%d+%s+(%d+)")) or 0
    if index == 0 then return 0 end
    local saved = line:match("^%d+%s+%d+%s+(%S+)")
    local want = signature or plan.signature(nil)
    if saved ~= want then
        log("autotest: autotest_progress.txt is from a run with other options (%s, this run is %s); "
            .. "starting from the beginning", saved or "no options recorded", want)
        return 0
    end
    return index
end

function plan.forgetProgress()
    os.remove(PROGRESS)
end

return plan
