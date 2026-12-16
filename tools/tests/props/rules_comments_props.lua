-- Comments state a present rule in a line or two. Why a value is what it is belongs in a property (its `breaks`) or docs/.
local H = require("harness")

local MAX_BLOCK, MAX_USAGE, MAX_SHARE = 2, 40, 0.2
local USAGE = { "^Usage", "^Log lines", "^Commands", "^Columns", "^Options", "^Keys" }
local HISTORY = {
    { "20%d%d%-%d%d", "a date" },
    { "[LS]S?%d*_20%d%d%d%d", "a take id" },
    { "used to ", "history" },
    { "[Tt]urned out", "history" },
    { "[Pp]reviously[^%w]*[%a]* [wih][ats]s? ", "history" },
    { "%f[%a][Mm]easured:? [%d%(]", "a measurement" },
    { "%f[%a][Mm]easured i[nt] LS", "a measurement" },
    { "%(measured", "a measurement" },
    { ", measured[%),]", "a measurement" },
}
local MARKS = { lua = "%-%-", ps1 = "#", py = "#", cs = "//", js = "//" }

local function source(path) return MARKS[path:match("%.(%w+)$") or ""] ~= nil end

-- Calls each(line, text, fullLine) for every comment line.
local function comments(text, path, each)
    local mark = MARKS[path and path:match("%.(%w+)$") or "lua"]
    local inHelp = false
    for n, line in H.eachLine(text) do
        if mark == "#" and line:find("^%s*<#") then inHelp = true end
        local full = line:match("^%s*" .. mark .. "+!?%s*(.*)$")
        if inHelp then
            each(n, line, "help")
        elseif full then
            each(n, full, true)
        else
            local trailing = line:match("%s" .. mark .. "%s+([^\"']*)$")
            if trailing then each(n, trailing, false) end
        end
        if inHelp and line:find("#>", 1, true) then inHelp = false end
    end
end

H.rule {
    name = "comments: at most " .. MAX_BLOCK .. " lines in a row (" .. MAX_USAGE .. " when the first says Usage, Log lines, Commands, Columns, Options or Keys)",
    files = source,
    find = function(text, report, path)
        local first, last, limit
        local function close()
            if first and last - first + 1 > limit then report(first, "a comment of " .. (last - first + 1) .. " lines") end
        end
        comments(text, path, function(n, body, kind)
            if kind ~= true then return end
            if last ~= n - 1 then
                close()
                first, limit = n, MAX_BLOCK
                for _, u in ipairs(USAGE) do if body:find(u) then limit = MAX_USAGE end end
            end
            last = n
        end)
        close()
    end,
    bad = { "-- a\n-- b\n-- c\nlocal x", { "x.ps1", "$a = 1\n# a\n# b\n# c" } },
    good = { "-- a\n-- b\nlocal x\n-- c", "-- Usage:\n--   a\n--   b\n--   c", { "x.cs", "// a\n// b\nint x;" } },
}

H.rule {
    name = "comments: no dates, take ids, measurements or history",
    files = source,
    find = function(text, report, path)
        comments(text, path, function(n, body)
            body = body:gsub("[%w_/%-]+%.md", "") -- a doc's name may carry a date
            for _, h in ipairs(HISTORY) do
                if body:find(h[1]) then report(n, h[2] .. ": " .. body:sub(1, 90)) return end
            end
        end)
    end,
    bad = { "local x = 1 -- 0.2 until 2026-11-16", "-- This used to be one frame late", "-- see LS102_20261116_230304",
        "-- (measured 0.334)", "-- previously it was 3", { "x.ps1", "<#\n.DESCRIPTION\nBuilt 2026-12-13.\n#>" } },
    good = { "local s = '2026-11-16'", "-- seconds between looks", "-- the axis steers him", "-- an unmeasured or measured one", "-- removes a previously deployed mod", "-- docs/findings/s3-reports-2026-11.md" },
}

H.rule {
    name = "comments: at most a fifth of a source file",
    files = function(path) return source(path) and not path:find("config.lua", 1, true) end,
    find = function(text, report, path)
        local lines, count, usage, last = 0, 0, false, nil
        for _ in H.eachLine(text) do lines = lines + 1 end
        comments(text, path, function(n, body, kind)
            if kind ~= true then return end
            if last ~= n - 1 then
                usage = false
                for _, u in ipairs(USAGE) do if body:find(u) then usage = true end end
            end
            last = n
            if not usage then count = count + 1 end
        end)
        if lines >= 40 and count > lines * MAX_SHARE then report(1, count .. " of " .. lines .. " lines are comments") end
    end,
    bad = { ("-- a\nlocal x\n"):rep(30) },
    good = { ("-- a\nlocal x\nlocal y\nlocal z\nlocal a\nlocal b\n"):rep(30), "-- a\nlocal x" },
}
