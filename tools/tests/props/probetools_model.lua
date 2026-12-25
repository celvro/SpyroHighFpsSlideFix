-- Stand-ins for the probe's tools: files in memory, a clock driven by hand, and stubs that swallow any call.
local M = {}

-- A module whose every function does nothing, with `fields` on top.
function M.any(fields)
    return setmetatable(fields or {}, { __index = function() return function() end end })
end

-- w.files[path] = text; w.open counts the files being written; w.clock is os.clock().
function M.files(w)
    w.files, w.open, w.clock, w.logs = {}, 0, 0, {}
    local function handle(path, mode)
        local at, f = 1, {}
        if mode:find("w") then w.files[path] = "" end
        if not mode:find("r") then w.open = w.open + 1 end
        function f:write(...)
            for _, v in ipairs { ... } do w.files[path] = w.files[path] .. v end
            return self
        end
        function f:read(what)
            local text = w.files[path]
            if what == "a" then at = #text + 1 return text end
            if at > #text then return nil end
            local line, past = text:match("([^\n]*)\n?()", at)
            at = past
            return line
        end
        function f:lines() return function() return self:read("l") end end
        function f:seek() return #w.files[path] end
        function f:flush() return true end
        function f:close() if not mode:find("r") then w.open = w.open - 1 end end
        return f
    end
    w.env.io = setmetatable({
        open = function(path, mode)
            mode = mode or "r"
            if mode:find("r") and not w.files[path] then return nil end
            w.files[path] = w.files[path] or ""
            return handle(path, mode)
        end,
    }, { __index = io })
    w.env.os = setmetatable({
        clock = function() return w.clock end,
        date = function() return "20000101_000000" end,
        remove = function(path) w.files[path] = nil end,
        -- ticks at once, so a clock calibration costs the model no time
        time = function() w.ticks = (w.ticks or 0) + 1; return 1600000000 + w.ticks end,
        getenv = function() return nil end,
    }, { __index = os })
    w.stubs["lib.log"] = function(text, ...) w.logs[#w.logs + 1] = string.format(text, ...) end
    w.stubs["lib.paths"] = { modDir = "D:", stamp = "s", spots = "D:\\spots.txt" }
end

-- The only file whose name contains `part`.
function M.file(w, part)
    for path, text in pairs(w.files) do if path:find(part, 1, true) then return text, path end end
    error("no file like " .. part)
end

-- The rows of a CSV as tables keyed by the header's names, all values strings.
function M.csv(text)
    local names, rows = nil, {}
    for line in text:gmatch("[^\n]+") do
        local cells = {}
        for cell in (line .. ","):gmatch("([^,]*),") do cells[#cells + 1] = cell end
        if not names then
            if line:sub(1, 1) ~= "#" then names = cells end
        else
            local row = {}
            for i, name in ipairs(names) do row[name] = cells[i] end
            rows[#rows + 1] = row
        end
    end
    return rows
end

-- Frame lengths around 1 / fps whose ends stay within `noise` of a frame of the even grid.
function M.frames(r, fps, count, noise)
    local out, last = {}, 0
    for i = 1, count do
        local at = (i + (noise > 0 and r:float(-noise, noise) or 0)) / fps
        out[i], last = at - last, at
    end
    return out
end

return M
