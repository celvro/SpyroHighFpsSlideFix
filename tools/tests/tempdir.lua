-- A new empty folder in %TEMP% for this run alone, deleted when the test ends: local tmp = dofile(here .. "\\tools\\tests\\tempdir.lua")
local execute, exit = os.execute, os.exit

local dir
for _ = 1, 100 do
    local try = string.format("%s\\spyrotest_%08x", os.getenv("TEMP"), math.random(0, 0xffffffff))
    -- mkdir fails on a folder that exists, so two runs never share one.
    if execute('mkdir "' .. try .. '" 2>nul') then dir = try break end
end
assert(dir, "no folder could be made in %TEMP%")

local guard = setmetatable({}, { __gc = function() execute('rmdir /s /q "' .. dir .. '" 2>nul') end })
-- Closing the Lua state collects the guard, also after an error. The default os.exit leaves it open.
os.exit = function(code) return guard and exit(code, true) end
return dir
