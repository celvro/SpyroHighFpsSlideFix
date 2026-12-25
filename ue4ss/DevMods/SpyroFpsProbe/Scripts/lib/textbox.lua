-- Follows the text box on screen: found by its Construct hook, or by a search a second, then read every frame.
-- Only reads the widget's properties; pressing is lib/realkeys.lua's (docs/probe.md, "Text boxes in a replay").
local dialogue = require("lib.dialogue")
local log = require("lib.log")

local textbox = {}

local LOOK_EVERY = 1.0 -- real seconds between searches: one that finds nothing costs ~10 ms
local CONSTRUCT = "/UserInterface/MenuScreens/UI_Dialogue.UI_Dialogue_C:Construct"

local hooked = false
local built = nil -- the box whose Construct ran since the last frame

-- Tried when a recording or a run starts and when a search finds a box (its class is loaded then), never per frame.
function textbox.hook()
    if hooked then return end
    local fn = StaticFindObject(CONSTRUCT)
    if not (fn and fn:IsValid()) then return end
    hooked = true
    local ok, err = pcall(RegisterHook, CONSTRUCT, function(context) built = context:get() end)
    if not ok then log("textbox: could not hook %s (%s); boxes are searched for once a second", CONSTRUCT, tostring(err)) end
end

function textbox.new()
    textbox.hook()
    built = nil
    return { up = false, nextLook = 0 }
end

local function follow(b, widget, exact)
    b.up, b.widget, b.address, b.exact, b.replied, b.shown = true, widget, widget:GetAddress(), exact, false, false
    b.serial = (b.serial or 0) + 1
end

local function read(b)
    if b.up then
        local ok, closed = pcall(function()
            if not b.widget:IsValid() then return true end
            b.shown, b.replied = b.widget["question shown"] == true, b.widget["returned reply"] == true
            return b.widget.closed == true
        end)
        if not ok or closed then b.up = false end
    end
    if not b.up then b.widget, b.address, b.shown = nil, nil, false end
    return b
end

-- Each frame at real time `now`. b.up: a box is on screen; b.shown: its next confirm closes it; b.replied: that confirm
-- came; b.exact: seen the frame it opened; b.serial: counts the boxes.
function textbox.frame(b, now)
    read(b) -- before the search, which drops a box that has just closed
    if built then
        local widget = built
        built = nil
        if widget:IsValid() then follow(b, widget, true) end
    elseif now >= b.nextLook then
        b.nextLook = now + LOOK_EVERY
        local widget = dialogue.up()
        if not widget then
            b.up = false
        elseif not (b.up and b.address == widget:GetAddress()) then
            textbox.hook()
            follow(b, widget, false)
        end
    end
    return read(b)
end

return textbox
