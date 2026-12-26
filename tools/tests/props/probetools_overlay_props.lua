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

H.property {
    name = "a recording shows a red dot without the dark box; anything else the box without the dot; hidden shows neither",
    world = "probe", cases = 60,
    gen = function(r)
        local steps = {}
        for i = 1, r:int(2, 12) do steps[i] = r:pick { "rec", "text", "hide" } end
        return { steps = steps }
    end,
    check = function(w, c)
        w.stubs["lib.log"] = setmetatable({}, { __call = function() end })
        local made = {}
        local function object(class)
            local o = { class = class, vis = 0 }
            function o:IsValid() return true end
            function o:SetVisibility(v) self.vis = v end
            function o:SetText(t) self.text = t end
            function o:SetBrushColor(b) self.dark = b.A end
            function o:AddChildToCanvas() return object("slot") end
            return setmetatable(o, { __index = function() return function() end end })
        end
        w.env.StaticFindObject = function(path) return object(path) end
        w.env.StaticConstructObject = function(class)
            local o = object(class.class)
            made[#made + 1] = o
            return o
        end
        w.env.FText, w.env.FName = function(s) return s end, function(s) return s end
        local overlay = w.require("tools.overlay")
        local pc = { GetWorld = function() return object("world") end }
        for i, step in ipairs(c.steps) do
            if step == "hide" then overlay.hide() else overlay.set(pc, step .. i, step == "rec") end
            local widget, border, dot
            for _, o in ipairs(made) do
                if o.class == "/Script/UMG.UserWidget" then widget = o end
                if o.class == "/Script/UMG.Border" then border = o end
                if o.text == "\226\128\162" then dot = o end
            end
            if step == "hide" then
                assert(not widget or widget.vis == 1, "still on screen")
            else
                assert(widget.vis ~= 1, "hidden")
                assert((dot.vis ~= 1) == (step == "rec"), "dot wrong for " .. step)
                assert((border.dark == 0) == (step == "rec"), "box wrong for " .. step)
            end
        end
    end,
    breaks = {
        { file = "probe:tools/overlay.lua", old = "[true] = 0.0 } -- how", new = "[true] = 0.55 } -- how" },
        { file = "probe:tools/overlay.lua", old = "    if not shownNow then\n        shownNow = true", new = "    if false then\n        shownNow = true" },
    },
}
