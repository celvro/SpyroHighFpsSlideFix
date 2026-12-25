-- Real key presses posted to the game window by KeyPipe.ps1, one helper kept running for the session.
local log = require("lib.log")
local paths = require("lib.paths")

local realkeys = {}

realkeys.SPACE = 32 -- Jump, UI_Confirm and SkipCutscene (DefaultInput.ini)
realkeys.ENTER = 13 -- UI_Confirm only

local SCRIPT = paths.modDir .. "\\KeyPipe.ps1"
local READY = paths.modDir .. "\\keypipe.ready"
local COMMAND = 'powershell -NoProfile -NonInteractive -WindowStyle Minimized -ExecutionPolicy Bypass -File "' .. SCRIPT .. '"'

-- The helper tools/Restart-Game.ps1 started hidden listens here. KeyPipe.ps1 makes the same name (Get-PipeName).
local SERVER = "\\\\.\\pipe\\spyrokeys_" .. paths.modDir:gsub("[^%w]+", "_"):lower()

local pipe = nil
local isReady = false

-- Returns true when the helper is running or was just started.
function realkeys.start()
    if pipe then return true end
    os.remove(READY)
    isReady = false
    pipe = io.open(SERVER, "r+")
    if pipe then
        log("realkeys: connected to the hidden key helper")
        return true
    end
    local ok, handle = pcall(io.popen, COMMAND, "w")
    if not ok or not handle then
        log("realkeys: could not start %s: %s", SCRIPT, tostring(handle))
        return false
    end
    pipe = handle
    log("realkeys: key helper started")
    return true
end

-- Whether the helper has found the game window.
function realkeys.ready()
    if not pipe then return false end
    if isReady then return true end
    local f = io.open(READY, "r")
    if not f then return false end
    f:close()
    isReady = true
    log("realkeys: key helper ready")
    return true
end

local function send(line)
    if not pipe then return false end
    local ok = pcall(function()
        assert(pipe:write(line, "\n"))
        assert(pipe:flush())
    end)
    if not ok then
        log("realkeys: key helper is gone; it starts again on the next start()")
        pcall(function() pipe:close() end)
        pipe, isReady = nil, false
    end
    return ok
end

function realkeys.down(vk) return send("d " .. vk) end
function realkeys.up(vk) return send("u " .. vk) end
function realkeys.tap(vk) return send("t " .. vk) end

return realkeys
