-- One-shot diagnostic for a text box that settle cannot close (LS229 Dragon Shores, 2026-12-14): every
-- dialogue widget the object system holds, what it says, its state flags, and whether it is drawn at all:
-- its parent chain up through each enclosing UserWidget (UI_Dialogue_C -> UI_DialogueFrame_C -> the HUD's
-- container), each step's visibility and render opacity, and whether the top one is in the viewport.
--
--   .\tools\Invoke-Probe.ps1 "eval require('tools.dialoguediag').dump('tag')"
--
--   "dialoguediag" lines  one per widget, one per step of its chain
-- Read-only: only getters are called (IsVisible, GetParent, IsInViewport, GetText).
local UEHelpers = require("UEHelpers")
local log = require("lib.log")

local diag = {}

local CLASSES = { "UI_Dialogue_C", "UI_DialogueQuestions_C", "UI_DialogueFrame_C", "UI_BalloonistDestinations_C" }
local FLAGS = { "closed", "open", "question shown", "returned reply", "should show question", "text skipped",
                "notified hud" }

local function try(fn)
    local ok, v = pcall(fn)
    if not ok then return "err" end
    return v
end

local function alive(obj)
    return obj ~= nil and try(function() return obj:IsValid() end) == true
end

local function cls(obj)
    return tostring(try(function() return obj:GetClass():GetFName():ToString() end))
end

local function nm(obj)
    return tostring(try(function() return obj:GetFName():ToString() end))
end

local function addr(obj)
    local a = try(function() return obj:GetAddress() end)
    return type(a) == "number" and string.format("%X", a) or tostring(a)
end

local function text(v)
    if v == nil then return "nil" end
    local s = try(function() return v:ToString() end)
    s = tostring(s):gsub("[\r\n]+", " ")
    if #s > 120 then s = s:sub(1, 117) .. "..." end
    return '"' .. s .. '"'
end

local function widgetLine(w)
    local parts = { cls(w) .. " " .. nm(w) .. " @" .. addr(w) }
    parts[#parts + 1] = "vis=" .. tostring(try(function() return w.Visibility end))
    parts[#parts + 1] = "IsVisible=" .. tostring(try(function() return w:IsVisible() end))
    parts[#parts + 1] = "opacity=" .. tostring(try(function() return w.RenderOpacity end))
    local vp = try(function() return w:IsInViewport() end)
    if vp ~= "err" then parts[#parts + 1] = "inViewport=" .. tostring(vp) end
    return table.concat(parts, " ")
end

-- The widget's chain: GetParent while there is one; at a tree's root, out through its WidgetTree to the
-- UserWidget that owns it; at the top, whether that is in the viewport and what its outer is.
local function chain(w)
    local steps, drawn = {}, true
    for _ = 1, 30 do
        steps[#steps + 1] = widgetLine(w)
        if try(function() return w:IsVisible() end) ~= true then drawn = false end
        local parent = try(function() return w:GetParent() end)
        if alive(parent) then
            w = parent
        else
            local tree = try(function() return w:GetOuter() end)
            if alive(tree) and cls(tree) == "WidgetTree" then
                local owner = try(function() return tree:GetOuter() end)
                if not alive(owner) then
                    steps[#steps + 1] = "(tree with no live owner)"
                    drawn = false
                    break
                end
                w = owner
            else
                local vp = try(function() return w:IsInViewport() end)
                steps[#steps + 1] = string.format("TOP outer=%s inViewport=%s",
                    alive(tree) and (cls(tree) .. " " .. nm(tree)) or "none", tostring(vp))
                if vp ~= true then drawn = false end
                break
            end
        end
    end
    return steps, drawn
end

local function describe(w, tag, i)
    local head = { string.format("dialoguediag %s: %s #%d %s", tag, cls(w), i, widgetLine(w)) }
    for _, flag in ipairs(FLAGS) do
        local v = try(function() return w[flag] end)
        if v ~= nil and v ~= "err" and type(v) ~= "userdata" then head[#head + 1] = flag .. "=" .. tostring(v) end
    end
    log("%s", table.concat(head, " "))
    local cb = try(function() return w["callback actor"] end)
    if cb ~= "err" and cb ~= nil then
        log("dialoguediag %s:   callback actor: %s", tag,
            alive(cb) and (cls(cb) .. " " .. try(function() return cb:GetFullName() end)) or "not valid")
    end
    local fields = {}
    for _, f in ipairs({ "character name", "dialogText", "answer", "continue", "dialog string" }) do
        local v = try(function() return w[f] end)
        if v ~= nil and v ~= "err" then fields[#fields + 1] = f .. "=" .. text(v) end
    end
    for _, f in ipairs({ "display time", "text update time", "default answer index", "number of selectable answers" }) do
        local v = try(function() return w[f] end)
        if type(v) == "number" then fields[#fields + 1] = string.format("%s=%.2f", f, v) end
    end
    if #fields > 0 then log("dialoguediag %s:   %s", tag, table.concat(fields, " ")) end
    -- The frame's name plate: who is speaking.
    for _, f in ipairs({ "NameLeftSide", "NameRightSide" }) do
        local tb = try(function() return w[f] end)
        if alive(tb) then log("dialoguediag %s:   %s text=%s", tag, f, text(try(function() return tb:GetText() end))) end
    end
    local rich = try(function() return w.PhasmidRichTextBox_0 end)
    if alive(rich) then log("dialoguediag %s:   rich text box %s", tag, widgetLine(rich)) end
    local outer = try(function() return w:GetOuter() end)
    log("dialoguediag %s:   outer %s", tag, alive(outer) and (cls(outer) .. " " .. nm(outer)) or "none")
    local steps, drawn = chain(w)
    for n, s in ipairs(steps) do log("dialoguediag %s:   chain %d: %s", tag, n, s) end
    return drawn
end

function diag.dump(tag)
    tag = tag or "dump"
    local summary = {}
    for _, class in ipairs(CLASSES) do
        local n, drawn = 0, 0
        for _, w in ipairs(FindAllOf(class) or {}) do
            if alive(w) and not nm(w):match("^Default__") then
                n = n + 1
                if describe(w, tag, n) then drawn = drawn + 1 end
            end
        end
        summary[#summary + 1] = string.format("%s %d (drawn %d)", class, n, drawn)
    end
    local pc = UEHelpers.GetPlayerController()
    if alive(pc) then
        local hud = try(function() return pc:GetHUD() end)
        if alive(hud) then
            local parts = { "HUD " .. cls(hud) .. " @" .. addr(hud) }
            for _, f in ipairs({ "dialog widget", "hud widget", "gameplay widget" }) do
                local v = try(function() return hud[f] end)
                parts[#parts + 1] = string.format("%s=%s", f, alive(v) and (cls(v) .. " @" .. addr(v) .. " inViewport=" ..
                    tostring(try(function() return v:IsInViewport() end))) or "none")
            end
            log("dialoguediag %s: %s", tag, table.concat(parts, " "))
        end
        local gs = try(function() return UEHelpers.GetGameplayStatics():GetGameState(pc) end)
        if alive(gs) then
            summary[#summary + 1] = "game state " .. tostring(try(function() return gs.theCurrentGameState end))
        end
    end
    local line = table.concat(summary, "; ")
    log("dialoguediag %s: %s", tag, line)
    return line
end

return diag
