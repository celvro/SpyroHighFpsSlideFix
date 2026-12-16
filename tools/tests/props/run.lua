-- Runs every property in this folder: lua tools\tests\props\run.lua [part of a property or file name]
local here = arg[0]:gsub("\\", "/"):gsub("run%.lua$", "")
if here == "" then here = "./" end
package.path = here .. "?.lua;" .. package.path
local H = dofile(here .. "harness.lua")
package.loaded["harness"] = H

local listing = io.popen('dir /b "' .. here:gsub("/", "\\") .. '*_props.lua"')
for name in listing:lines() do
    local before, rulesBefore = #H.properties, #H.rules
    dofile(here .. name)
    for i = before + 1, #H.properties do H.properties[i].source = name end
    for i = rulesBefore + 1, #H.rules do H.rules[i].source = name end
end
listing:close()
os.exit(H.run(arg[1]) and 0 or 1)
