-- Keeps the tests, the steering files and the docs index up to date with the code.
local H = require("harness")

local function steering(path)
    return path == "CLAUDE.md" or path:find("^%.claude/skills/.*%.md$") ~= nil or path:find("^%.claude/agents/.*%.md$") ~= nil
end

local tests
local function allTests()
    if not tests then
        tests = ""
        for _, p in ipairs(H.files()) do
            if p:find("^tools/tests/[%w_]+_test%.lua$") or p:find("^tools/tests/props/.*_props%.lua$") and not p:find("/rules_", 1, true) then
                tests = tests .. H.read(p)
            end
        end
    end
    return tests
end

H.rule {
    name = "every fix module has a property that puts its bug back, or an offline test",
    files = function(path) return path:find("^ue4ss/Mods/.*/fixes/[%w_]+%.lua$") ~= nil end,
    find = function(_, report, path)
        local module = path:match("fixes/([%w_]+)%.lua$")
        local text = allTests()
        if not text:find('file = "mod:fixes/' .. module .. '.lua"', 1, true) and not text:find("%f[%w]fixes[%./]" .. module .. "%f[^%w_]") then
            report(1, "no test names mod:fixes/" .. module .. ".lua")
        end
    end,
    bad = { { "x/fixes/nosuchfix.lua", "return {}" } },
    good = { { "x/fixes/walking.lua", "return {}" } },
}

H.rule {
    name = "every fix module names its findings doc at the top",
    files = function(path) return path:find("^ue4ss/Mods/.*/fixes/[%w_]+%.lua$") ~= nil end,
    find = function(text, report)
        local doc = text:sub(1, 400):match("docs/findings/[%w%-]+%.md")
        if not doc then report(1, "no docs/findings/*.md in its first lines") end
    end,
    bad = { "local fix = {}" },
    good = { "-- Dust (docs/findings/charge-dust.md).\nlocal fix = {}" },
}

H.rule {
    name = "the files, docs and switches that code, CLAUDE.md, docs/index.md, the skills and the agents name exist",
    files = function(path) return steering(path) or path == "docs/index.md" or path:find("^ue4ss/.*%.lua$") ~= nil end,
    find = function(text, report)
        local known, switches = {}, H.read("ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/config.lua")
        for _, p in ipairs(H.files()) do known[p:lower()] = true end
        for n, line in H.eachLine(text) do
            for name in line:gsub("\\", "/"):gmatch("%f[%w_/%.]([td]o[co]l?s/[%w_%-/%.]+)") do
                name = name:gsub("%.$", "")
                local removed = line:find("restore `" .. name, 1, true)
                if name:find("%.%l%w*$") and not name:find("^tools/bin/") and not name:find("^docs/reports/") and not removed and not known[name:lower()] and
                    not known["ue4ss/devmods/spyrofpsprobe/scripts/" .. name:lower()] then
                    report(n, name .. " does not exist")
                end
            end
            for switch in line:gmatch("%f[%w_](FIX_[%u%d][%u%d_]+)") do
                if steering("CLAUDE.md") and not switches:find(switch .. " = ", 1, true) and not line:find(switch .. "*", 1, true) then
                    report(n, switch .. " is not in the mod's config.lua")
                end
            end
        end
    end,
    bad = { "see tools/No-Such.ps1", "see `docs/no-such.md`.", "set FIX_NO_SUCH" },
    good = { "run tools\\Check-Lua.ps1", "docs/probe.md, and FIX_STEP_UP", "`tools/padtake.lua` in the probe" },
}

H.rule {
    name = "every doc has a row in docs/index.md and a line in CLAUDE.md",
    files = function(path) return path:find("^docs/.*%.md$") ~= nil and path ~= "docs/index.md" end,
    find = function(_, report, path)
        if not H.read("docs/index.md"):find("| `" .. path .. "` |", 1, true) then report(1, "no row in docs/index.md") end
        if not H.read("CLAUDE.md"):find("- `" .. path .. "`: ", 1, true) then report(1, "no line in CLAUDE.md") end
    end,
    bad = { { "docs/no-such.md", "" } },
    good = { { "docs/probe.md", "" } },
}

H.rule {
    name = "CLAUDE.md, the skills and the agents hold rules, not history: no dates outside a table",
    files = steering,
    find = function(text, report)
        for n, line in H.eachLine(text) do
            if not line:find("^|") and line:gsub("docs/[%w_%-/]+%.md", ""):find("20%d%d%-%d%d") then report(n, line:sub(1, 100)) end
        end
    end,
    bad = { "- Never poll (2026-11-04)." },
    good = { "- Never poll.", "| `docs/x.md` | fixed 2026-11-04 |", "- `docs/findings/tour-2026-11.md`: first tour" },
}

local MAX_RULE, MAX_RULES = 520, 20
H.rule {
    name = "CLAUDE.md's untestable rules stay short: " .. MAX_RULES .. " at most, " .. MAX_RULE .. " characters each",
    files = function(path) return path == "CLAUDE.md" end,
    find = function(text, report)
        local inside, count = false, 0
        for n, line in H.eachLine(text) do
            if line:find("^## ") then inside = line:find("^## Rules only you can keep") ~= nil end
            if inside and line:find("^%- ") then
                count = count + 1
                if #line > MAX_RULE then report(n, #line .. " characters: " .. line:sub(1, 60)) end
                if count > MAX_RULES then report(n, "rule " .. count .. ": test it or drop one") end
            end
        end
        if count == 0 then report(1, "no section \"Rules only you can keep\"") end
    end,
    bad = { "## Rules only you can keep\n- " .. ("x"):rep(600), "## Rules only you can keep\n" .. ("- a\n"):rep(25), "## Other\n- a" },
    good = { "## Rules only you can keep\n- short\n## Other\n- " .. ("x"):rep(900) },
}

H.rule {
    name = "the commit hook runs the gate, and the gate runs every kind of test",
    files = function(path) return path == ".githooks/pre-commit" or path == "tools/Test-Rules.ps1" end,
    find = function(text, report, path)
        local needs = path == ".githooks/pre-commit" and { "Test%-Rules%.ps1" } or { "run%.lua", "%*%.props%.ps1", "%*_test%.lua", "Check%-Lua%.ps1" }
        for _, need in ipairs(needs) do if not text:find(need) then report(1, "does not run " .. need:gsub("%%", "")) end end
    end,
    bad = { { ".githooks/pre-commit", "exit 0" }, { "tools/Test-Rules.ps1", "lua run.lua" } },
    good = { { ".githooks/pre-commit", "powershell -File tools/Test-Rules.ps1" } },
}
