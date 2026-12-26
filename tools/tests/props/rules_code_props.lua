-- Rules that hold for the code's text: each was a bug or a lost session once. What a rule cannot see is in CLAUDE.md.
local H = require("harness")

local MOD = "^ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/"
local function isLua(path) return path:find("^ue4ss/.*%.lua$") ~= nil end
local function isMod(path) return path:find(MOD) ~= nil and path:find("%.lua$") ~= nil end
local function isScript(path) return path:find("^tools/.*%.ps1$") ~= nil end

-- Calls each(line number, code) with comments cut off.
local function code(text, mark, each)
    for n, line in H.eachLine(text) do
        if not line:find("^%s*" .. mark) then each(n, (line:gsub("%s" .. mark .. "%s.*$", ""))) end
    end
end

local function matchesAny(line, patterns)
    for _, p in ipairs(patterns or {}) do
        if line:find(p) then return true end
    end
    return false
end

-- A rule that flags every line of code one of `patterns` matches and none of `unless` does.
local function forbid(r)
    H.rule {
        name = r.name, files = r.files, bad = r.bad, good = r.good,
        find = function(text, report, path)
            if path and r.except and r.except[path] then return end
            code(text, r.mark or "%-%-", function(n, line)
                if matchesAny(line, r.patterns) and not matchesAny(line, r.unless) then report(n, line:sub(1, 110)) end
            end)
        end,
    }
end

-- The arguments of a call whose "(" is at `open`, split at top-level commas; nil when it does not close.
local function arguments(text, open)
    local depth, from, out = 0, open + 1, {}
    for i = open, #text do
        local c = text:sub(i, i)
        if c:find("[%(%{%[]") then depth = depth + 1
        elseif c:find("[%)%}%]]") then
            depth = depth - 1
            if depth == 0 then out[#out + 1] = text:sub(from, i - 1):match("^%s*(.-)%s*$") return out end
        elseif c == "," and depth == 1 then
            out[#out + 1] = text:sub(from, i - 1):match("^%s*(.-)%s*$")
            from = i + 1
        end
    end
end

-- Calls each(line number, arguments) for every call of a function whose name matches.
local function calls(text, name, each)
    local at = 1
    while true do
        local from, open = text:find(name .. "%(", at)
        if not from then return end
        local _, newlines = text:sub(1, from):gsub("\n", "")
        local args = arguments(text, open)
        if args then each(newlines + 1, args) end
        at = open + 1
    end
end

forbid {
    name = "Lua 5.4 has no math.pow, math.frexp, math.ldexp, unpack, table.getn or loadstring",
    files = isLua,
    patterns = { "math%.pow", "math%.frexp", "math%.ldexp", "table%.getn", "loadstring", "[^%.%w_:]unpack%(" },
    bad = { "local x = math.pow(2, 3)", "print( unpack(t))" },
    good = { "table.unpack(t)", "string.unpack('f', s)", "-- no math.frexp here" },
}

H.rule {
    name = "`local a, b = x and x:match(...)` keeps one value",
    files = function(path) return path:find("%.lua$") ~= nil end,
    find = function(text, report)
        code(text, "%-%-", function(n, line)
            local value = line:match("^%s*local%s+[%w_]+%s*,[%w_%s,]*=%s*(.+)$")
            if value and (value:find("%f[%w_]and%f[%W]") or value:find("%f[%w_]or%f[%W]")) then
                local args = arguments("(" .. value .. ")", 1)
                if args and #args == 1 and args[1]:gsub("%b()", ""):find("%f[%w_][ao][nr]d?%f[%W]") and value:find("[:%.]match%(") or
                    args and #args == 1 and args[1]:gsub("%b()", ""):find("%f[%w_][ao][nr]d?%f[%W]") and value:find("[:%.]find%(") then
                    report(n, line:sub(1, 110))
                end
            end
        end)
    end,
    bad = { "local a, b = x and x:match('(a)(b)')" },
    good = { "local a, b = tostring(x or ''):match('(a)(b)')", "local a, b = x and x:match('a'), 2", "local a = x and x:match('a')" },
}

H.rule {
    name = "a sweep's hit result goes in as an empty table: util.clearHit(...) or a new one",
    files = isLua,
    find = function(text, report)
        calls(text, "K2_[SA][ed][td]%w+", function(n, args)
            local hit = #args == 4 and args[3] or #args == 5 and args[4]
            if hit and hit ~= "{}" and not hit:find("clearHit%(") and not text:find("local " .. hit:gsub("%W", "%%%0") .. " = {}\n%s+[%w_]+:K2_") then
                report(n, "hit result " .. hit)
            end
        end)
    end,
    bad = { "pawn:K2_SetActorLocation(spot, false, HIT, true)", "a:K2_SetActorLocationAndRotation(\n  l, r, false, HIT, true)" },
    good = { "pawn:K2_SetActorLocation(spot, false, util.clearHit(HIT), true)", "a:K2_SetActorRotation({ Yaw = 1 }, false)",
        "a:K2_SetActorLocation(spot, false, {}, true)" },
}

forbid {
    name = "a sweep is judged by Time: bBlockingHit and bStartPenetrating read as the whole byte",
    files = isMod,
    patterns = { "bBlockingHit", "bStartPenetrating" },
    bad = { "if hit.bBlockingHit then" },
    good = { "if hit.Time < 1 then", "-- bBlockingHit reads wrong" },
}

H.rule {
    name = "the mod finds objects through lib.lookup: a search that finds nothing costs ~10 ms",
    files = function(path) return isMod(path) and not path:find("lib/lookup.lua", 1, true) and not path:find("fixes/rooflaser.lua", 1, true) end,
    find = function(text, report, path)
        calls(text, "StaticFindObject", function(n, args)
            if not args[1]:find('^"/Script/') then report(n, "StaticFindObject(" .. args[1] .. ")") end
        end)
        code(text, "%-%-", function(n, line)
            if line:find("FindAllOf%(") or line:find("FindFirstOf%(") then report(n, line:sub(1, 110)) end
            if line:find("GetPlayerController%(%)") and not line:find("engine%.") and path and not path:find("lib/engine.lua", 1, true) then
                report(n, "UEHelpers searches every object: engine.getPlayerController()")
            end
        end)
    end,
    bad = { "local o = StaticFindObject(PATH)", "local c = FindAllOf('Actor')", { "x/fixes/a.lua", "local pc = UEHelpers.GetPlayerController()" } },
    good = { 'StaticFindObject("/Script/Engine.Default__NavigationSystem")', "lookup.find(state, PATH)", "engine.getPlayerController()" },
}

H.rule {
    name = "a Blueprint hook is registered through lib.lookup, with one callback as pre and post",
    files = function(path) return isMod(path) and not path:find("lib/lookup.lua", 1, true) end,
    find = function(text, report)
        calls(text, "[^%w_]RegisterHook", function(n) report(n, "RegisterHook outside lib/lookup.lua") end)
        calls(text, "registerBlueprintHook", function(n, args)
            if args[3] ~= args[4] then report(n, "pre " .. args[3] .. ", post " .. args[4]) end
        end)
    end,
    bad = { "\nRegisterHook(path, f, f)", "lookup.registerBlueprintHook(s, p, f, nil, 'x')" },
    good = { "lookup.registerBlueprintHook(s, p, f, f, 'x')", "lookup.hookLevelFunction(t, f, 'x')" },
}

forbid {
    name = "a component moves through K2_Set*/K2_Add*: writing RelativeLocation does not update the transform",
    files = isLua,
    patterns = { "%.RelativeLocation[%.%w]*%s*=[^=]", "%.RelativeRotation[%.%w]*%s*=[^=]" },
    bad = { "mesh.RelativeRotation.Yaw = 3" },
    good = { "local yaw = mesh.RelativeRotation.Yaw", "if a.RelativeLocation == b then" },
}

H.rule {
    name = "hotkeys avoid the game's keys, F11, Ctrl+R and the numpad",
    files = isLua,
    find = function(text, report)
        for n, line in H.eachLine(text) do
            for key in line:gmatch("RegisterKeyBind%(Key%.([%w_]+)") do
                if key:find("^[WASDEFPQXZ]$") or key == "F11" or key:find("^NUM_") or key:find("^LEFT_CONTROL") or
                    ({ ZERO = 1, ONE = 1, TWO = 1, THREE = 1, FOUR = 1, FIVE = 1, SIX = 1, SEVEN = 1, EIGHT = 1, NINE = 1 })[key] or
                    (key == "R" and line:find("CONTROL")) then
                    report(n, key)
                end
            end
        end
    end,
    bad = { "RegisterKeyBind(Key.F11, f)", "RegisterKeyBind(Key.W, f)", "RegisterKeyBind(Key.R, { ModifierKey.CONTROL }, f)", "RegisterKeyBind(Key.NUM_ONE, f)" },
    good = { "RegisterKeyBind(Key.F5, f)", "RegisterKeyBind(Key.R, f)" },
}

forbid {
    name = "a text box is answered with a real key: calling its Blueprint functions froze the game for good",
    files = isLua,
    patterns = { "[:%.]OnMouseButtonDownFromGameInstance%(", "[:%.]OnKeyDownFromGameInstance%(" },
    bad = { "box:OnMouseButtonDownFromGameInstance({}, {}, out)" },
    good = { "realkeys.tap('Space')" },
}

forbid {
    name = "the game starts no program itself, as each opens a terminal window: lib/realkeys.lua's hidden helper does",
    files = function(path) return (isLua(path) or path:find("^tools/tests/game/.*%.lua$")) and not path:find("lib/realkeys.lua", 1, true) end,
    patterns = { "io%.popen", "os%.execute" },
    bad = { "io.popen('powershell -File x.ps1', 'w')", "pcall(io.popen, command, 'w')" },
    good = { "realkeys.startPad()" },
}

forbid {
    name = "nothing sends the RestartLevel command: it drops to the title screen",
    files = function(path) return isLua(path) or (isScript(path) and not path:find("%.props%.ps1$")) end,
    patterns = { "[\"' ]RestartLevel[\"' ]" },
    bad = { "pc:ConsoleCommand('RestartLevel')" },
    good = { "levelreset.start()" },
}

H.rule {
    name = "MaxSimulationTimeStep is only ever set back to its default: substeps bring the sliding bug to 30 FPS",
    files = isLua,
    find = function(text, report)
        code(text, "%-%-", function(n, line)
            local value = line:match("%.MaxSimulationTimeStep%s*=%s*([%w_%.]+)")
            if value and value ~= "DEFAULT_SIM_STEP" then report(n, line:sub(1, 110)) end
        end)
    end,
    bad = { "cmc.MaxSimulationTimeStep = 0.008" },
    good = { "cmc.MaxSimulationTimeStep = DEFAULT_SIM_STEP", "if cmc.MaxSimulationTimeStep == 1 then" },
}

H.rule {
    name = "profiling is off in a commit",
    files = function(path) return path:find("^ue4ss/.*/Scripts/config%.lua$") ~= nil end,
    find = function(text, report)
        if not text:find("\n%s*PROFILE = false,") then report(1, "PROFILE is not false") end
    end,
    bad = { "return {\n  PROFILE = true,\n}" },
    good = { "return {\n  PROFILE = false,\n}" },
}

H.rule {
    name = "the mod keeps its first folder name and log prefix: a renamed one would load beside an older install",
    files = function(path) return path:find("^ue4ss/Mods/.*/Scripts/lib/log%.lua$") ~= nil end,
    find = function(text, report, path)
        if not text:find('PREFIX = "[HighFpsSlidingAndJumpFix] "', 1, true) then report(1, "log prefix") end
        if path and not path:find(MOD) then report(1, "folder name") end
    end,
    bad = { 'local PREFIX = "[HighFpsGameplayFixes] "', { "ue4ss/Mods/New/Scripts/lib/log.lua", 'PREFIX = "[HighFpsSlidingAndJumpFix] "' } },
    good = { 'local PREFIX = "[HighFpsSlidingAndJumpFix] "' },
}

-- Takes without a name are deleted by tools/Clean-Takes.ps1.
local TAKE = "LS%d%d%d_%d%d%d%d%d%d%d%d_%d%d%d%d%d%d"
local namedTakes
local function isNamed(id)
    if not namedTakes then
        namedTakes = {}
        for _, line in H.eachLine(H.read("tools/takes/names.txt")) do
            local name, take, what = line:match("^(%l[%l%d%-]+)%s+(%S+)%s+(%S.*)$")
            if name then namedTakes[take] = what end
        end
    end
    return namedTakes[id] ~= nil
end
H.rule {
    name = "a take that a tool, a test or the repo uses has a name in tools/takes/names.txt",
    files = function(path)
        return path:find("^tools/") ~= nil and not path:find("^tools/tests/[Tt]est%-") and not path:find("^tools/tests/props/")
            and path ~= "tools/takes/names.txt" and (isScript(path) or path:find("%.lua$") ~= nil or path:find("%.json$") ~= nil or path:find("^tools/takes/") ~= nil)
    end,
    find = function(text, report, path)
        local id = path and path:match("^tools/takes/.-(" .. TAKE .. ")")
        if path and path:find("^tools/takes/") then
            if id and not isNamed(id) then report(1, "no name for " .. id) end
            return
        end
        for n, line in H.eachLine(text) do
            for take in line:gmatch(TAKE) do if not isNamed(take) then report(n, "no name for " .. take) end end
        end
    end,
    bad = { '"take": "LS102_20991231_235959"', { "tools/takes/replay_LS102_20991231_235959_inputs.csv", "t,lx" } },
    good = { '"take": "LS102_20261116_233040"', "replay take=<id>" },
}
H.rule {
    name = "tools/takes/names.txt: every line is '<name> <id> <what for>', and no name or take comes twice",
    files = function(path) return path == "tools/takes/names.txt" end,
    find = function(text, report)
        local seen = {}
        for n, line in H.eachLine(text) do
            if line ~= "" and line:sub(1, 1) ~= "#" then
                local name, id = line:match("^(%l[%l%d%-]+)%s+(%S+)%s+%S")
                if not name or not (id:find("^" .. TAKE .. "$") or id:find("^S_%d+_%d+$") or id:find("^S_%u+$")) then
                    report(n, line:sub(1, 80))
                else
                    for _, k in ipairs { name, id } do
                        if seen[k] then report(n, k .. " again") end
                        seen[k] = true
                    end
                end
            end
        end
    end,
    bad = { "stonehill-ram LS102_20261116_233040", "Ram LS102_20261116_233040 a ram", "a-b S_SHEILA x\na-b S_OTHER y", "a-b S_SHEILA x\nc-d S_SHEILA y" },
    good = { "# a note\n\nstonehill-ram  LS102_20261116_233040  a ram walks\nsheila-session S_SHEILA new game" },
}

H.rule {
    name = "the Sparx test stops at once when its keys can't reach the game, instead of measuring nothing",
    files = function(path) return path == "tools/tests/game/char_sparx.ps1" end,
    find = function(text, report)
        if not text:find("if ($GameCopy)", 1, true) then report(1, "runs in a game copy, where no key reaches Sparx") end
        if not text:find("'window focused false'", 1, true) then report(1, "carries on when the window never came to the front") end
    end,
    bad = { "$out = Invoke-Run 'sparx run'", "if ($GameCopy) { exit 1 }" },
    good = { "if ($GameCopy) { exit 1 }\nif ($out -match 'window focused false') { exit 1 }" },
}

-- Windows PowerShell's utf8 starts a file with a BOM, which sticks to the first word the probe reads.
local TRIGGERS = { "resume%.txt", "cmd%.txt", "autotest%.txt", "animtest%.txt", "scansweep%.txt", "spawntest%.txt", "minigame%.txt",
    "dumpstate%.txt", "scan%.txt", "replay_takes%.txt" }
H.rule {
    name = "a file the probe reads is written without a BOM",
    files = isScript,
    find = function(text, report)
        code(text, "#", function(n, line)
            local writes = line:find("%-Encoding utf8") or line:find("Out%-File") and not line:find("%-Encoding ascii") or line:find("[^%-=2]>+ ")
            if not writes then return end
            for _, t in ipairs(TRIGGERS) do if line:find("%f[%w_%-]" .. t) then report(n, line:sub(1, 110)) return end end
        end)
    end,
    bad = { "Set-Content (Join-Path $p 'autotest.txt') 'game=2' -Encoding utf8", "'x' | Out-File \"$p\\cmd.txt\"", "'x' > \"$p\\animtest.txt\"" },
    good = { "Set-Content (Join-Path $p 'autotest.txt') 'game=2' -Encoding ascii", "Set-Content $report $x -Encoding utf8", "$x > compare-autotest.txt" },
}

forbid {
    name = "scripts make no GitHub requests: parallel sessions ran into the rate limit",
    files = isScript, mark = "#",
    patterns = { "%f[%w]git fetch", "%f[%w]git pull", "%f[%w]git push", "%f[%w]git ls%-remote", "^%s*&? ?gh %l", "[=|&;%(] *gh %l", "api%.github%.com" },
    bad = { "git fetch origin", "$x = gh pr list", "git push" },
    good = { "git rev-parse main", "# no git fetch here", "'through the list'" },
}

forbid {
    name = "the player's vsync setting is never written: tests set r.VSync in the running game",
    files = function(path) return isScript(path) and not path:find("^tools/tests/") end, mark = "#",
    patterns = { "bUseVSync%s*=" },
    bad = { "$ini = $ini -replace 'x', 'bUseVSync=False'" },
    good = { "Set-TestCvar 'r.VSync' 0" },
}

H.rule {
    name = "a script that closes the game leaves restart.stamp, or calls one that does: the watcher restarts it otherwise",
    files = function(path) return path:find("^tools/[^/]+%.ps1$") ~= nil end,
    find = function(text, report)
        local close = text:find("CloseMainWindow", 1, true)
        if close and not text:find("restart.stamp", 1, true) and not text:find("Restart-Game.ps1", 1, true) then
            report(select(2, text:sub(1, close):gsub("\n", "")) + 1, "closes a window, no restart.stamp")
        end
    end,
    bad = { "$p.CloseMainWindow()" },
    good = { "Set-Content restart.stamp x -Encoding ascii\n$p.CloseMainWindow()" },
}

H.rule {
    name = "every FIX_ switch is read by the mod, and every one the mod reads exists",
    files = function(path) return path == "ue4ss/Mods/HighFpsSlidingAndJumpFix/Scripts/config.lua" end,
    find = function(text, report, path)
        local used, switches = path and "" or "config.FIX_A", {}
        for _, p in ipairs(path and H.files() or {}) do if isMod(p) and p ~= path then used = used .. H.read(p) end end
        for n, line in H.eachLine(text) do
            local switch = line:match("^%s*(FIX_[%u%d_]+) = ")
            if switch then
                switches[switch] = true
                if not used:find(switch .. "%f[^%w_]") then report(n, switch .. " is not used") end
            end
        end
        for switch in used:gmatch("config%.(FIX_[%u%d_]+)") do
            if not switches[switch] then report(1, switch .. " is not in config.lua") end
        end
    end,
    bad = { "  FIX_A = true,\n  FIX_B = true,", "  FIX_C = true," },
    good = { "  FIX_A = true," },
}

forbid {
    name = "an offline test takes its folder from tools/tests/tempdir.lua: two runs at once delete each other's files in a fixed one",
    files = function(path) return path:find("^tools/tests/[^/]+_test%.lua$") ~= nil end,
    patterns = { "getenv%s*%(?%s*[\"']TE?MP[\"']", "os%.tmpname" },
    bad = { 'local tmp = os.getenv("TEMP") .. "\\\\cmdtest"', "local tmp = os.getenv('TMP') .. '/x'" },
    good = { 'local tmp = dofile(here .. "\\\\tools\\\\tests\\\\tempdir.lua")' },
}

forbid {
    name = "a temp path in a test has the process id or a random part in its name: two runs at once share a fixed one",
    files = function(path) return path:find("^tools/tests/.*%.ps1$") ~= nil end,
    mark = "#",
    patterns = { "Join%-Path .*%$env:TE?MP", "Join%-Path .*GetTempPath%(%)", "%$env:TE?MP[\\/]", "GetTempPath%(%)%)? *%+" },
    unless = { "%$PID", "NewGuid%(%)", "%(Get%-Random%)" },
    bad = { '$dir = Join-Path $env:TEMP "saveref_$($c.id)"', "$d = Join-Path ([IO.Path]::GetTempPath()) 'x'",
        '$dir = "$env:TEMP\\x"', "$dir = Join-Path -Path $env:TMP -ChildPath 'x'", "$dir = [IO.Path]::GetTempPath() + 'x'" },
    good = { '$dir = Join-Path $env:TEMP "x_$PID"', "$repo = $env:TEMP", "$d = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid())",
        "$d = Join-Path ([IO.Path]::GetTempPath()) ('x_{0}' -f (Get-Random))" },
}
