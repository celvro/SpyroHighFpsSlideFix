-- A UMG text overlay for tools/replay.lua: a Shipping build compiles PrintString out, so this builds a real widget.
-- A failed build is logged step by step and not retried.
local log = require("lib.log")

local overlay = {}

local widget, textBlock = nil, nil
local built, failed = false, false
local lastText = nil

-- ESlateVisibility
local VIS_VISIBLE, VIS_COLLAPSED, VIS_HITTEST_INVISIBLE = 0, 1, 3

local function findClass(path)
    local c = StaticFindObject(path)
    if not (c and c:IsValid()) then error("class not found: " .. path) end
    return c
end

-- An FText from a Lua string: FText() global if this build has it, else KismetTextLibrary.
local function ftext(s)
    local ok, t = pcall(function() return FText(s) end)
    if ok and t then return t end
    local lib = StaticFindObject("/Script/Engine.Default__KismetTextLibrary")
    return lib:Conv_StringToText(s)
end

local function build(pc)
    if built then return true end
    if failed then return false end
    local ok, err = pcall(function()
        local world = pc:GetWorld()
        if not (world and world:IsValid()) then error("no world") end
        local UserWidget = findClass("/Script/UMG.UserWidget")
        local WidgetTree = findClass("/Script/UMG.WidgetTree")
        local CanvasPanel = findClass("/Script/UMG.CanvasPanel")
        local TextBlock = findClass("/Script/UMG.TextBlock")

        widget = StaticConstructObject(UserWidget, world)
        if not (widget and widget:IsValid()) then error("UserWidget construct failed") end
        local tree = StaticConstructObject(WidgetTree, widget)
        widget.WidgetTree = tree
        local canvas = StaticConstructObject(CanvasPanel, tree)
        tree.RootWidget = canvas
        textBlock = StaticConstructObject(TextBlock, tree)

        -- A dark Border behind the text; without it the text goes straight on the canvas.
        local placed = false
        pcall(function()
            local border = StaticConstructObject(findClass("/Script/UMG.Border"), tree)
            border:SetBrushColor({ R = 0.0, G = 0.0, B = 0.0, A = 0.55 })
            local bslot = canvas:AddChildToCanvas(border)
            bslot:SetAutoSize(true)
            bslot:SetPosition({ X = 40.0, Y = 130.0 })
            border:SetPadding({ Left = 12.0, Top = 6.0, Right = 12.0, Bottom = 6.0 })
            border:AddChild(textBlock)
            placed = true
        end)
        if not placed then
            log("overlay: Border unavailable, text on canvas with no background")
            local slot = canvas:AddChildToCanvas(textBlock)
            pcall(function() slot:SetAutoSize(true) end)
            pcall(function() slot:SetPosition({ X = 48.0, Y = 140.0 }) end)
        end

        -- A hand-built TextBlock has no font set and draws nothing without one.
        pcall(function()
            local font = StaticFindObject("/Engine/EngineFonts/Roboto.Roboto")
            if font and font:IsValid() then
                textBlock:SetFont({ FontObject = font, TypefaceFontName = FName("Regular"), Size = 18 })
            end
        end)
        pcall(function()
            textBlock:SetColorAndOpacity({ SpecifiedColor = { R = 0.75, G = 0.95, B = 1.0, A = 1.0 }, ColorUseRule = 0 })
        end)
        textBlock:SetText(ftext("[replay] overlay ready"))

        widget:AddToViewport(10000)
        widget:SetVisibility(VIS_HITTEST_INVISIBLE)
    end)
    if not ok then
        failed = true
        log("overlay: UMG build failed (%s); the menu stays in the console log", tostring(err))
        return false
    end
    built = true
    log("overlay: UMG overlay created and added to the viewport")
    return true
end

-- Characters a line holds inside a 640-wide game window at the overlay's font.
overlay.WIDTH = 70

-- Each line of `text` longer than `width` broken at spaces (continued lines indented two spaces, a longer word cut);
-- shorter lines are left as they are, spacing and all.
function overlay.wrap(text, width)
    width = width or overlay.WIDTH
    local out = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if #line <= width then out[#out + 1] = line goto next end
        local cur, started = "", false
        for word in line:gmatch("%S+") do
            while word ~= "" do
                local lead = cur ~= "" and (cur .. " ") or (started and "  " or "")
                if #lead + #word <= width then
                    cur, word = lead .. word, ""
                elseif cur ~= "" then
                    out[#out + 1], cur, started = cur, "", true
                else
                    local n = width - #lead
                    out[#out + 1], started = lead .. word:sub(1, n), true
                    word = word:sub(n + 1)
                end
            end
        end
        if cur ~= "" then out[#out + 1] = cur end
        ::next::
    end
    return table.concat(out, "\n")
end

-- Show `text` (multi-line, \\n), wrapped to the window. Builds the widget on first use.
function overlay.set(pc, text)
    if failed then return end
    if not built and not build(pc) then return end
    if not (textBlock and textBlock:IsValid() and widget and widget:IsValid()) then return end
    pcall(function() widget:SetVisibility(VIS_HITTEST_INVISIBLE) end)
    if text ~= lastText then
        lastText = text
        local shown = overlay.wrap(text)
        pcall(function() textBlock:SetText(ftext(shown)) end)
    end
end

function overlay.hide()
    lastText = nil
    if widget and widget:IsValid() then pcall(function() widget:SetVisibility(VIS_COLLAPSED) end) end
end

return overlay
