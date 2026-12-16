-- lib/: object-array walks stay rare, and freed objects are never touched
local H = require("harness")
local P = require("probelib_model")
local CONTROLLER, STATE, INPUT = "probe:lib/controller.lua", "probe:lib/gamestate.lua", "probe:lib/input.lua"

H.property {
    name = "the player controller is searched for only while there is none, and then not every frame",
    world = "probe", cases = 20,
    gen = function(r) return { fps = P.HIGH(r) } end,
    check = function(w, c)
        P.setup(w)
        local searches = 0
        w.pc = P.object(w, "PlayerController") P.free(w.pc)
        w.stubs.UEHelpers.GetPlayerController = function() searches = searches + 1 return w.pc end
        local controller = w.require("lib.controller")
        local function run(seconds)
            searches = 0
            for _ = 1, seconds * c.fps do
                w.now = w.now + 1 / c.fps
                controller.get()
            end
        end
        for _ = 1, 2 do
            run(3)
            assert(searches <= 13, searches .. " searches in 3 s without a controller")
            w.pc = P.object(w, "PlayerController")
            run(1)
            assert(controller.get() == w.pc, "the new controller was not found")
            run(1)
            assert(searches == 0, searches .. " searches with a good controller")
            P.free(w.pc)
        end
        P.untouched(w)
    end,
    breaks = {
        { file = CONTROLLER, old = "if cached and now < nextSearch then return cached end", new = "" },
        { file = CONTROLLER, old = "if cached and cached:IsValid() then return cached end", new = "" },
    },
}

H.property {
    name = "the game state follows a new world, at one lookup a second while there is none",
    world = "probe", cases = 20,
    gen = function(r) return { fps = P.HIGH(r), state = r:int(0, 9) } end,
    check = function(w, c)
        P.setup(w)
        local gs, lookups = nil, 0
        function w.statics:GetGameState() lookups = lookups + 1 return gs end
        local pawn = P.object(w, "Pawn")
        local gamestate = w.require("lib.gamestate")
        for i = 1, 3 do
            lookups = 0
            for _ = 1, 3 * c.fps do
                w.now = w.now + 1 / c.fps
                assert(gamestate.current(pawn) == nil, "a state without a world")
            end
            assert(lookups <= 4, lookups .. " lookups in 3 s")
            gs = P.object(w, "FalconGameState", { theCurrentGameState = c.state + i })
            w.now = w.now + 1.1
            assert(gamestate.current(pawn) == c.state + i, "the new world's state was not read")
            assert(gamestate.cutscene(pawn) == (c.state + i == 5), "cutscene() is not state 5")
            P.free(gs)
            gs = nil
        end
        P.untouched(w)
    end,
    breaks = {
        { file = STATE, old = "if now < nextLookup or not alive(context) then", new = "if not alive(context) then" },
        { file = STATE, old = "if not alive(cached) then", new = "if cached == nil then" },
    },
}

local function inputComponent(w, pc, name)
    local events = setmetatable({}, { __index = function(_, k)
        return type(k) == "string" and k:find("^Input") and function() end or nil
    end })
    local c = P.object(w, name, events)
    events.GetOuter = function() return pc end
    return c
end

H.property {
    name = "input driven or cleared every frame walks the object array once per character class",
    world = "probe", cases = 20,
    gen = function(r) return { frames = r:int(30, 400), clear = r:bool() } end,
    check = function(w, c)
        P.setup(w)
        w.pc = P.object(w, "PlayerController")
        local dying = inputComponent(w, w.pc, "CharacterInputComponent_Old_C")
        P.free(dying)
        local spyro = inputComponent(w, w.pc, "CharacterInputComponent_Spyro_C")
        w.actors.FalconCharacterInputComponent = { dying, spyro }
        local input = w.require("lib.input")
        local function run(pawn)
            for _ = 1, c.frames do
                w.now = w.now + 1 / 60
                if c.clear then input.clear(pawn, w.pc) else input.apply(pawn, w.pc) end
            end
        end
        run(P.object(w, "BP_Spyro_C"))
        run(P.object(w, "BP_Spyro_C")) -- respawned
        assert(w.walks == 1, w.walks .. " walks for one character class")
        local sheila = inputComponent(w, w.pc, "CharacterInputComponent_Sheila_C")
        w.actors.FalconCharacterInputComponent = { dying, sheila, spyro }
        local pawn = P.object(w, "BP_Sheila_C")
        run(pawn)
        assert(input.component(pawn, w.pc) == sheila, "another character is driven through the old component")
        P.untouched(w)
    end,
    breaks = {
        { file = INPUT, old = "if pawn and pawn:IsValid() then input.apply(pawn, pc) end", new = "if pawn and pawn:IsValid() then input.apply(pawn, pc) end component = nil" },
        { file = INPUT, old = "and component.classAddress == classAddress", new = "" },
        { file = INPUT, old = "if okValid and valid then", new = "if true then" },
    },
}

H.property {
    name = "a character without an input component is searched for once a second",
    world = "probe", cases = 20,
    gen = function(r) return { fps = P.HIGH(r) } end,
    check = function(w, c)
        P.setup(w)
        w.pc = P.object(w, "PlayerController")
        local input, pawn = w.require("lib.input"), P.object(w, "BP_Spyro_C")
        for _ = 1, 3 * c.fps do
            w.now = w.now + 1 / c.fps
            input.apply(pawn, w.pc)
        end
        assert(w.walks <= 4, w.walks .. " walks in 3 s")
    end,
    breaks = { { file = INPUT, old = "if searchedAt and os.clock() - searchedAt < SEARCH_AGAIN then return nil end", new = "" } },
}

H.property {
    name = "a hook whose Blueprint is not loaded is looked up once in 60 frames, and registered once",
    world = "probe", cases = 10,
    gen = function(r) return { missing = r:int(0, 600) } end,
    check = function(w, c)
        for _, module in ipairs({ "lib.mouse", "lib.enemyhits" }) do
            P.setup(w)
            local lookups, hooks, loaded = 0, 0, false
            w.env.StaticFindObject = function() lookups = lookups + 1 return loaded and P.object(w, "Function") or nil end
            w.env.RegisterHook = function() hooks = hooks + 1 end
            local m = w.require(module)
            for _ = 1, c.missing do m.register() end
            assert(lookups <= c.missing / 60 + 1, lookups .. " lookups in " .. c.missing .. " frames")
            loaded = true
            for _ = 1, 200 do m.register() end
            assert(hooks == 1, hooks .. " hooks registered by " .. module)
        end
    end,
    breaks = {
        { file = "probe:lib/mouse.lua", old = "retryIn = HOOK_RETRY_FRAMES", new = "retryIn = 0" },
        { file = "probe:lib/enemyhits.lua", old = "retryIn = HOOK_RETRY_FRAMES", new = "retryIn = 0" },
        { file = "probe:lib/enemyhits.lua", old = "registered = true", new = "" },
    },
}

H.property {
    name = "only the class chain makes a cinematic, also when a class takes over a freed one's address",
    world = "probe",
    check = function(w)
        P.setup(w)
        w.stubs["lib.dialogue"] = { advance = function() return false end }
        w.supers = { BP_Boxing_C = "Spyro_IGC_Base_C", Spyro_IGC_Base_C = "Actor", IGC_Selector_C = "Actor", HockeySetup_C = "Actor" }
        w.classAddress = { BP_Boxing_C = 77, HockeySetup_C = 77 }
        local igc = w.require("lib.igc")
        local talking = P.object(w, "BP_Boxing_C", { CurrentlyActiveIGC = false })
        w.actors.Actor = { talking, P.object(w, "IGC_Selector_C", { CurrentlyActiveIGC = true }) }
        assert(not igc.active("LS204"), "a selector is taken for a cinematic")
        talking.CurrentlyActiveIGC = true
        assert(igc.active("LS204"), "a running cinematic is missed")
        P.free(talking)
        w.actors.Actor = { P.object(w, "HockeySetup_C", { CurrentlyActiveIGC = true }) }
        w.now = w.now + 6
        assert(not igc.active("LS204"), "an actor at a reused class address is taken for a cinematic")
        P.untouched(w)
    end,
    breaks = {
        { file = "probe:lib/igc.lua", old = "if known and known.name == className then return known.answer end", new = "if known then return known.answer end" },
        { file = "probe:lib/igc.lua", old = "local answer, at = false, class", new = "local answer, at = className:find('IGC') and 'igc' or false, class" },
    },
}

H.property {
    name = "a character gets the loaded montages of its own skeleton, from one walk per level",
    world = "probe", cases = 30,
    gen = function(r) return { montages = r:int(1, 30), actors = r:int(2, 10), skeletons = r:int(1, 4), seed = r:int(1, 1e6) } end,
    check = function(w, c)
        P.setup(w)
        local r, skeletons, count = H.rng(c.seed), {}, {}
        for i = 1, c.skeletons do skeletons[i] = P.object(w, "Skeleton") end
        local function load()
            w.actors.AnimMontage, count = {}, {}
            for i = 1, c.montages do
                local s = r:int(1, c.skeletons)
                count[s] = (count[s] or 0) + 1
                P.add(w, "AnimMontage", P.object(w, "AnimMontage", { Skeleton = skeletons[s], SequenceLength = 1 }, "AM_" .. i))
            end
        end
        local anim = w.require("lib.anim")
        for _ = 1, 2 do
            load()
            w.walks = 0
            for i = 1, c.actors do
                local s = (i - 1) % c.skeletons + 1
                local mesh = P.object(w, "Mesh", { SkeletalMesh = { Skeleton = skeletons[s] } })
                local list = anim.montagesFor(P.object(w, "Character", { Mesh = mesh }))
                assert(#list == (count[s] or 0), "wrong montages for the skeleton")
                for _, e in ipairs(list) do assert(e.montage:IsValid(), "a montage of the last level") end
            end
            assert(w.walks == 1, w.walks .. " walks")
            for _, m in ipairs(w.actors.AnimMontage) do P.free(m) end
            anim.forget()
        end
    end,
    breaks = {
        { file = "probe:lib/anim.lua", old = "if not catalogue then buildCatalogue() end", new = "buildCatalogue()" },
        { file = "probe:lib/anim.lua", old = "function anim.forget()\n    catalogue = nil", new = "function anim.forget()" },
    },
}
