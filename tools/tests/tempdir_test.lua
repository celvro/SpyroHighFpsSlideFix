-- tools/tests/tempdir.lua: every run gets its own folder, and it is gone afterwards however the run ended.
local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]tools[/\\]tests[/\\]") or "."
local helper = here .. "\\tools\\tests\\tempdir.lua"

local failures = 0
local function check(cond, what)
    if not cond then failures = failures + 1 print("FAIL: " .. what) end
end
local function exists(dir) return (os.rename(dir, dir)) end

-- Both runs draw the same number first.
local random, first = math.random, math.random(0, 0xffffffff)
local draws = { first, first }
math.random = function() return table.remove(draws, 1) or random(0, 0xffffffff) end
local a, b = dofile(helper), dofile(helper)
math.random = random
check(a ~= b, "two runs that draw the same name share " .. a)
check(exists(a) and exists(b), "a folder is missing")

for ending, code in pairs { ["os.exit"] = "os.exit(1)", ["an error"] = "error('x')", ["the last line"] = "" } do
    local lua = arg[-1]
    local script = a .. "\\child.lua"
    local f = assert(io.open(script, "w"))
    f:write(string.format("local d = dofile(%q)\nio.open(d .. '\\\\left', 'w'):write('x')\nprint(d)\nio.stdout:flush()\n%s\n", helper, code))
    f:close()
    local out = io.popen(string.format('""%s" "%s" 2>nul"', lua, script))
    local dir = out:read("l")
    out:close()
    check(dir and dir:find("spyrotest_", 1, true) and not exists(dir), "left behind after " .. ending .. ": " .. tostring(dir))
end

print(failures == 0 and "all passed" or (failures .. " failure(s)"))
os.exit(failures == 0 and 0 or 1)
