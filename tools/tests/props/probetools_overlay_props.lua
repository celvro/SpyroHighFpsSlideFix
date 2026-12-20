-- tools/overlay.lua: the replay overlay's text (docs/probe.md).
local H = require("harness")

local function words(s) local t = {} for w in s:gmatch("%S+") do t[#t + 1] = w end return table.concat(t, " ") end

H.property {
    name = "overlay text fits the game window: no line past its width, long lines keep every word, short lines untouched",
    world = "probe", cases = 200,
    gen = function(r)
        local lines = {}
        for i = 1, r:int(1, 4) do
            local ws = {}
            for k = 1, r:int(1, 30) do ws[k] = string.rep(string.char(96 + r:int(1, 26)), r:int(1, r:pick { 8, 12, 90 })) end
            lines[i] = (r:int(0, 1) == 1 and "F5      " or "") .. table.concat(ws, " ")
        end
        return { text = table.concat(lines, "\n"), width = r:pick { 40, 70 } }
    end,
    check = function(w, c)
        w.stubs["lib.log"] = setmetatable({}, { __call = function() end })
        local overlay = w.require("tools.overlay")
        local out = overlay.wrap(c.text, c.width)
        for line in (out .. "\n"):gmatch("(.-)\n") do
            assert(#line <= c.width, string.format("a %d-character line at width %d: %s", #line, c.width, line))
        end
        local joined = words(out):gsub(" ", "")
        assert(joined == words(c.text):gsub(" ", ""), "letters lost or reordered")
        for line in (c.text .. "\n"):gmatch("(.-)\n") do
            if #line <= c.width then assert(out:find(line, 1, true), "a short line changed: " .. line) end
        end
    end,
    breaks = {
        { file = "probe:tools/overlay.lua", old = "if #lead + #word <= width then", new = "if true then" },
        { file = "probe:tools/overlay.lua", old = "if #line <= width then out[#out + 1] = line goto next end", new = "" },
    },
}
