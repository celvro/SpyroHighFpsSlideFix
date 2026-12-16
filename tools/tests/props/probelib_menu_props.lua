-- lib/resume.lua, frontend.lua, gameswap.lua, subworld.lua, settle.lua: docs/restart-loop.md
local H = require("harness")
local P = require("probelib_model")
local RESUME, MENU, SWAP = "probe:lib/resume.lua", "probe:lib/frontend.lua", "probe:lib/gameswap.lua"
local SUBWORLD, SETTLE = "probe:lib/subworld.lua", "probe:lib/settle.lua"
local BOM = "\239\187\191"

H.property {
    name = "an armed resume ends in the noted level with the menu gone, pressing only what each screen takes",
    world = "probe", cases = 60,
    gen = function(r)
        return { bom = r:bool(), titleAt = r:float(0.5, 5), menuStays = r:float(0.5, 9), intro = r:bool(), load = r:float(2, 12), pad = r:bool(0.2) }
    end,
    check = function(w, c)
        P.setup(w)
        w.files[".\\resume.go"] = ""
        w.files[".\\resume.txt"] = (c.bom and BOM or "") .. "LS305 2 1\n"
        local titleAt, continued, picked, pawnAt, spaces, bad = w.now + c.titleAt, nil, nil, nil, 0, nil
        local level, stuck, travelled = "LS301", false, false
        local pawn = P.object(w, "BP_Spyro_C")
        w.pc = P.object(w, "PlayerController", { Pawn = P.object(w, "Pawn") })
        P.free(w.pc.Pawn)
        local function menuUp() return stuck or not picked or w.now < picked + c.menuStays end
        w.stubs["lib.controller"] = { get = function() return w.pc end }
        w.stubs["lib.levels"] = { current = function() return level end, pending = function() return 0, 1 end }
        w.stubs["lib.frontend"] = {
            title = function() return not continued and w.now >= titleAt end,
            continue = function()
                if w.now < titleAt + 2.9 then stuck = true end
                continued = w.now
                return true
            end,
            pickGame = function(game)
                if not continued or w.now < continued + 0.5 then return false end
                assert(game == 2, "picked game " .. tostring(game))
                picked = w.now
                return true
            end,
            open = menuUp, describe = function() return "" end,
        }
        w.stubs["lib.realkeys"] = { SPACE = 32, start = function() end, ready = function() return true end, tap = function()
            spaces = spaces + 1
            if menuUp() then bad = "Space went to the menu" end
            if pawnAt then bad = "Space made Spyro jump" end
        end }
        w.stubs["tools.quicksave"] = { travelling = function() return false end, travel = function(_, to)
            travelled = true
            if not to:find("^LS%d+$") then return false end
            level = to
            return true
        end }
        w.stubs["tools.padtake"] = { playing = function() return c.pad end }
        w.env.StaticFindObject = function() return nil end
        local resume = w.require("lib.resume")
        for _ = 1, 90 * 30 do
            w.now = w.now + 1 / 30
            if picked and not pawnAt and w.now >= picked + c.load and (spaces > 0 or not c.intro) then
                pawnAt, w.pc.Pawn = w.now, pawn
            end
            resume.update()
            assert(not w.files[".\\resume.go"], "resume.go is still there: a crash now would loop")
        end
        assert(not bad, bad)
        assert(not resume.busy(), "still resuming after 90 s")
        if c.pad then
            assert(spaces == 0 and not travelled, "interfered with a pad session")
        else
            assert(level == "LS305", "ended in " .. level)
            assert(not menuUp(), "a front-end screen is left over the level")
        end
    end,
    breaks = {
        { file = RESUME, old = [[line = line:gsub("^\239\187\191", "")]], new = "" },
        { file = RESUME, old = "os.remove(FLAG)", new = "" },
        { file = RESUME, old = "if os.clock() - state.titleSeen < TITLE_HOLD then return end", new = "" },
        { file = RESUME, old = "if realkeys.ready() and not frontend.open() then", new = "if realkeys.ready() then" },
        { file = RESUME, old = "if okPad and pad.playing() then", new = "if false then" },
    },
}

H.property {
    name = "a swap from inside a level reaches the asked game, each button pressed once its screen is ready",
    world = "probe", cases = 60,
    gen = function(r) return { game = r:int(1, 3), ready = r:float(0.1, 4), drops = r:int(0, 2) } end,
    check = function(w, c)
        P.setup(w)
        local here, screen, since, drops = "LS211", "level", w.now, c.drops
        local function go(to) screen, since = to, w.now end
        local container = P.object(w, "UI_GenericFullScreenContainer_C")
        local function widget(class, name, fields)
            fields.GetParent = function() return container end
            fields.IsVisible = fields.IsVisible or function() return screen == name end
            return P.add(w, class, P.object(w, class, fields))
        end
        widget("UI_Title_C", "title", { active = true, IsVisible = function() return false end })
        local title = widget("UI_Title_C", "title", { VerticalBox_0 = { GetChildAt = function() return P.object(w, "Button") end } })
        local main = widget("UI_Main_C", "main", { GameChosen = false })
        P.fields(title)["handle activate"] = function(self) if self.active then go("main") end end
        P.fields(main)["handle activate"] = function(self, index)
            if not self.active or self.GameChosen then return end
            if drops > 0 then drops = drops - 1 return end
            self.GameChosen, here = true, ({ "LS101", "LS201", "LS301" })[index + 1]
            go("loading")
        end
        w.pc = P.object(w, "PlayerController", { Pawn = P.object(w, "BP_Spyro_C") })
        local gs = P.object(w, "GameState", {
            ReturnToTitle = function() go("title") end,
            ["start game"] = function() end, -- does nothing from inside a level
        })
        function w.statics:GetGameState() return gs end
        w.stubs["lib.levels"] = { current = function() return here end }
        local gameswap = w.require("lib.gameswap")
        gameswap.begin(c.game)
        for _ = 1, 320 * 10 do
            w.now = w.now + 0.1
            title.active = screen == "title" and w.now > since + c.ready
            main.active = screen == "main" and w.now > since + c.ready
            gameswap.update()
        end
        local result = gameswap.finished()
        assert(result == "done", "the swap ended with: " .. tostring(result))
        assert(here:find("^LS" .. c.game), "in " .. here)
    end,
    breaks = {
        { file = SWAP, old = "gs:ReturnToTitle(false)", new = [[gs["start game"](gs, state.game - 1, 0)]] },
        { file = SWAP, old = "frontend.pickGame(state.game - 1)", new = "frontend.pickGame(state.game)" },
        { file = MENU, old = "pcall(function() active = title.active == true end)", new = "active = true" },
        { file = MENU, old = "    return chosen\n", new = "    return true\n" },
        { file = MENU, old = "widget:IsVisible() == true", new = "true" },
    },
}

H.property {
    name = "Exit Area leaves a minigame whatever its HUD did to the pause menu",
    world = "probe",
    gen = function(r) return { visibility = r:pick { 0, 1, 4 }, build = r:float(0, 1.5) } end,
    check = function(w, c)
        P.setup(w)
        local visibility, shownAt, asked, exited, menu = c.visibility, nil, false, false, nil
        local host = P.object(w, "UI_PauseMenu_C", { ShowScreen = function() shownAt = shownAt or w.now end, GetParent = function() return nil end })
        local hud = P.object(w, "GameHud_C", {
            SetHudVisibility = function(_, on) visibility = on and 4 or 0 end,
            GetHudVisibility = function() return visibility == 4 end,
            ShowPauseMenu = function(_, on)
                if not on then w.actors = {} return end
                if visibility == 4 then w.actors.UI_PauseMenu_C = { host } end
            end,
        })
        menu = P.object(w, "UI_Pause_C", {
            ["exit area"] = 0,
            ["area quit"] = function() asked = true end,
            ["question menu - response"] = function(_, button) exited = asked and button == 0 end,
            GetParent = function() return hud end,
        })
        function w.statics:IsGamePaused() return false end
        function w.statics:GetGameState() return nil end
        w.pc = P.object(w, "PlayerController", { GetHUD = function() return hud end })
        local subworld = w.require("lib.subworld")
        subworld.beginExit(w.pc)
        local outcome
        for _ = 1, 100 do
            w.now = w.now + 0.1
            if shownAt and w.now >= shownAt + c.build and w.actors.UI_PauseMenu_C then w.actors.UI_Pause_C = { menu } end
            outcome = subworld.updateExit(w.pc)
            if outcome then break end
        end
        assert(outcome == "exited" and exited, "the exit ended with: " .. tostring(outcome))
        assert(not w.actors.UI_PauseMenu_C, "the menu is still up")
    end,
    breaks = {
        { file = SUBWORLD, old = "pcall(function() hud:SetHudVisibility(true) end)", new = "" },
        { file = SUBWORLD, old = "host:ShowScreen()", new = "" },
        { file = SUBWORLD, old = [[state.pressed = pcall(function() widget["area quit"](widget) end)]],
            new = [[if area == 0 then state = nil return "not a subworld" end state.pressed = pcall(function() widget["area quit"](widget) end)]] },
    },
}

H.property {
    name = "a level settles only after a quiet stretch with nothing streaming, travelling, falling or playing",
    world = "probe",
    gen = function(r)
        local stretches = {}
        for i = 1, 8 do stretches[i] = { what = r:pick { "quiet", "streaming", "falling", "travel", "swap", "resume", "cutscene", "box", "elsewhere", "noPawn" }, time = r:float(0.5, 1.4) } end
        stretches[9] = { what = "quiet", time = 4 }
        return { stretches = stretches, quiet = r:float(0.8, 2) }
    end,
    check = function(w, c)
        P.setup(w)
        local what
        local function is(name) return function() return what == name end end
        w.stubs["lib.levels"] = { current = function() return what == "elsewhere" and "LS101" or "LS213" end,
            pending = function() return what == "streaming" and 2 or 0 end }
        w.stubs["tools.quicksave"] = { travelling = is("travel") }
        w.stubs["lib.gameswap"] = { running = is("swap") }
        w.stubs["lib.resume"] = { busy = is("resume") }
        w.stubs["lib.igc"] = { active = is("cutscene") }
        w.stubs["lib.gamestate"] = { CUTSCENE = 5, current = function() return what == "cutscene" and 5 or 3 end }
        w.stubs["lib.dialogue"] = { open = is("box"), speakerGone = function() return false end, advance = function() end }
        w.stubs["lib.realkeys"] = { SPACE = 32, start = function() end, ready = function() return true end, tap = function() end }
        local checker = w.require("lib.settle").new({ level = "LS213", quiet = c.quiet })
        local pawn, quietSince = P.object(w, "BP_Spyro_C"), nil
        for _, stretch in ipairs(c.stretches) do
            what = stretch.what
            for _ = 1, math.ceil(stretch.time * 50) do
                w.now = w.now + 0.02
                if what == "quiet" then quietSince = quietSince or w.now else quietSince = nil end
                local level = checker:step(what ~= "noPawn" and pawn or nil, { mode = what == "falling" and 3 or 1 })
                if level then
                    assert(quietSince and w.now - quietSince >= c.quiet - 0.03, "settled during or just after: " .. what)
                    return
                end
            end
        end
        error("never settled: " .. tostring(checker.why))
    end,
    breaks = {
        { file = SETTLE, old = "if pending ~= 0 then", new = "if false then" },
        { file = SETTLE, old = "elseif r and r.mode == 3 then", new = "elseif false then" },
        { file = SETTLE, old = "stableSince = nil\n            return nil", new = "return nil" },
        { file = SETTLE, old = "if want and level ~= want", new = "if false" },
    },
}
