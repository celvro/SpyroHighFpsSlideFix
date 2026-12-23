-- What is being recorded: shown on the overlay, and a file for the pad filter, which is standard while it exists (docs/pad-standard.md).
local paths = require("lib.paths")

local recordflag = {}
local FILE = paths.modDir .. "\\recording.flag"
local current = nil

function recordflag.set(what)
    current = what
    if what then
        local file = io.open(FILE, "w")
        if file then file:write(what) file:close() end
    else
        os.remove(FILE)
    end
end

function recordflag.current() return current end

return recordflag
