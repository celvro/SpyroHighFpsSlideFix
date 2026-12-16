-- Presses through the title and game select as a player does: docs/restart-loop.md.
-- Never remove the container widget: after the load it is the gameplay HUD.
local log = require("lib.log")

local frontend = {}

local SCREENS = { "UI_Title_C", "UI_Main_C", "UI_SelectFile_C" }

local function valid(obj)
    local ok, yes = pcall(function() return obj:IsValid() end)
    if not (ok and yes) then return false end
    local name = ""
    pcall(function() name = obj:GetFName():ToString() end)
    return not name:match("^Default__")
end

local function shown(class)
    for _, widget in ipairs(FindAllOf(class) or {}) do
        if valid(widget) then
            local ok, drawn = pcall(function()
                local parent = widget:GetParent()
                return parent and parent:IsValid() and widget:IsVisible() == true
            end)
            if ok and drawn then return widget end
        end
    end
    return nil
end

function frontend.title() return shown("UI_Title_C") end

function frontend.main() return shown("UI_Main_C") end

-- Returns true once pressed; false until the title is ready.
function frontend.continue()
    local title = frontend.title()
    if not title then return false end
    local active = false
    pcall(function() active = title.active == true end)
    if not active then return false end
    local button
    pcall(function() button = title.VerticalBox_0:GetChildAt(0) end)
    if not (button and valid(button)) then return false end
    local ok, err = pcall(function() title["handle activate"](title, button) end)
    log("frontend: pressed Continue on the title (%s)", ok and "ok" or tostring(err))
    return ok
end

-- Returns true once the pick is made.
function frontend.pickGame(game)
    local main = frontend.main()
    if not main then return false end
    local active, chosen = false, false
    pcall(function() active = main.active == true end)
    pcall(function() chosen = main.GameChosen == true end)
    if chosen then return true end
    if not active then return false end
    local ok, err = pcall(function() main["handle activate"](main, game) end)
    pcall(function() chosen = main.GameChosen == true end)
    log("frontend: picked game %d (%s)%s", game, ok and "ok" or tostring(err), chosen and "" or ", not taken yet")
    return chosen
end

function frontend.open()
    for _, class in ipairs(SCREENS) do
        if shown(class) then return true end
    end
    return false
end

-- Which front-end screens are drawn now, with their `active` flags, for a log line ("" when none).
function frontend.describe()
    local parts = {}
    for _, class in ipairs(SCREENS) do
        local widget = shown(class)
        if widget then
            local active, chosen = "?", ""
            pcall(function() active = tostring(widget.active) end)
            if class == "UI_Main_C" then pcall(function() chosen = " chosen=" .. tostring(widget.GameChosen) end) end
            parts[#parts + 1] = string.format("%s(active=%s%s)", class, active, chosen)
        end
    end
    return table.concat(parts, " ")
end

return frontend
