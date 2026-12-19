-- The player's own switches: settings.txt in the mod folder, a "FIX_<switch> = on|off" line each, read once at load.
-- Releases never ship that file, so an update keeps it; settings.example.txt lists every switch.
local settings = {}

local VALUES = { on = true, off = false, ["true"] = true, ["false"] = false }

-- Returns the switches it set and the lines it could not use, as { line = n, text = ... }.
function settings.parse(text, config)
    local set, bad = {}, {}
    local n = 0
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        n = n + 1
        local body = line:gsub("#.*", ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^\239\187\191", "")
        if body ~= "" then
            local name, value = body:match("^([%w_]+)%s*=%s*(%a+)$")
            value = value and VALUES[value:lower()]
            if name and value ~= nil and type(config[name]) == "boolean" and name:find("^FIX_") then
                config[name] = value
                set[#set + 1] = name
            else
                bad[#bad + 1] = { line = n, text = line }
            end
        end
    end
    return set, bad
end

function settings.path()
    local source = debug.getinfo(1, "S").source
    return (source:match("^@(.*)[/\\]Scripts[/\\]") or ".") .. "\\settings.txt"
end

function settings.apply(config, log, path)
    path = path or settings.path()
    local f = io.open(path, "rb")
    if not f then return end
    local text = f:read("a"):gsub("\r", "")
    f:close()
    local set, bad = settings.parse(text, config)
    for _, name in ipairs(set) do log("settings.txt: %s %s", name, config[name] and "on" or "off") end
    for _, b in ipairs(bad) do log("settings.txt line %d ignored (want a FIX_ switch = on or off): %s", b.line, b.text) end
end

return settings
