-- lib/input.lua, realkeys.lua, invuln.lua
local H = require("harness")
local P = require("probelib_model")
local INPUT, KEYS, INVULN = "probe:lib/input.lua", "probe:lib/realkeys.lua", "probe:lib/invuln.lua"

-- DefaultInput.ini's action for each face button.
local ACTIONS = { InputAction_FaceBottom = "jump", InputAction_FaceLeft = "charge", InputAction_FaceRight = "flame", InputAction_FaceTop = "look" }
local AXES = { leftX = "LeftStick_X", leftY = "LeftStick_Y", rightX = "RightStick_X", rightY = "RightStick_Y" }

-- Spyro's input component. As the engine does, an axis event leaves the stored value at zero.
local function driven(w)
    P.setup(w)
    w.pc = P.object(w, "PlayerController")
    local game = { down = {}, presses = {}, axis = {}, order = {} }
    local fields = { GetOuter = function() return w.pc end }
    for _, name in ipairs({ "FaceBottom", "FaceLeft", "FaceRight", "FaceTop", "ShoulderLeft", "ShoulderRight", "TriggerLeft",
        "TriggerRight", "LeftThumbstickButton", "RightThumbstickButton" }) do
        local action = "InputAction_" .. name
        fields[action] = function(_, down)
            action = ACTIONS[action] or action
            game.order[#game.order + 1] = action
            game.down[action] = down
            if down then game.presses[action] = (game.presses[action] or 0) + 1 end
        end
    end
    for _, name in ipairs({ "LeftStick_X", "LeftStick_Y", "RightStick_X", "RightStick_Y", "TriggerLeft", "TriggerRight" }) do
        fields["InputAxis_" .. name] = function(self, v)
            game.axis[name] = v
            game.order[#game.order + 1] = name
            self["InputAxis" .. name:gsub("_", "")] = 0
        end
    end
    game.component = P.add(w, "FalconCharacterInputComponent", P.object(w, "CharacterInputComponent_Spyro_C", fields))
    game.pawn = P.object(w, "BP_Spyro_C")
    return w.require("lib.input"), game
end

H.property {
    name = "a held axis reaches the event and the stored value every frame, except the skipped ones",
    world = "probe",
    gen = function(r) return { leftX = r:float(-1, 1), leftY = r:float(-1, 1), rightX = r:float(-1, 1), skip = r:pick { "none", "leftX", "leftY" } } end,
    check = function(w, c)
        local input, game = driven(w)
        input.hold({ leftX = c.leftX, leftY = c.leftY, rightX = c.rightX })
        for _ = 1, 3 do
            game.axis = {}
            for _, name in pairs(AXES) do game.component["InputAxis" .. name:gsub("_", "")] = 0.5 end
            input.apply(game.pawn, w.pc, { [c.skip] = true })
            for key, name in pairs(AXES) do
                local stored = game.component["InputAxis" .. name:gsub("_", "")]
                if key == c.skip then
                    assert(game.axis[name] == nil and stored == 0.5, "a skipped axis was sent")
                else
                    assert(game.axis[name] == (c[key] or 0), "the event did not get the axis")
                    assert(stored == (c[key] or 0), "the stored axis is " .. stored)
                end
            end
        end
    end,
    breaks = {
        { file = INPUT, old = "local ok = pcall(function() c[prop] = axes[key] or 0 end)", new = "local ok = true" },
        { file = INPUT, old = "if not (skip and skip[key]) then call(", new = "if true then call(" },
    },
}

H.property {
    name = "each press is one press of the right action, and clearing releases everything",
    world = "probe", cases = 60,
    gen = function(r)
        local steps = {}
        for i = 1, 40 do steps[i] = { button = r:pick { "jump", "charge", "flame" }, down = r:bool() } end
        return { steps = steps }
    end,
    check = function(w, c)
        local input, game = driven(w)
        local held, presses = {}, {}
        for _, s in ipairs(c.steps) do
            if s.down and not held[s.button] then presses[s.button] = (presses[s.button] or 0) + 1 end
            held[s.button] = s.down
            if s.down then input.press(s.button) else input.release(s.button) end
            input.apply(game.pawn, w.pc)
            for button, down in pairs(held) do assert((game.down[button] or false) == down, button .. " is not as held") end
        end
        for button, n in pairs(presses) do assert(game.presses[button] == n, button .. " pressed " .. tostring(game.presses[button]) .. " times, not " .. n) end
        input.clear(game.pawn, w.pc)
        for button, down in pairs(game.down) do assert(not down, button .. " is still down") end
        assert(not game.presses.look, "the camera button was pressed")
    end,
    breaks = {
        { file = INPUT, old = "if sent[key] ~= want then", new = "if true then" },
        { file = INPUT, old = "if pawn and pawn:IsValid() then input.apply(pawn, pc) end", new = "" },
        { file = INPUT, old = [[charge = "InputAction_FaceLeft", flame = "InputAction_FaceRight"]], new = [[charge = "InputAction_FaceRight", flame = "InputAction_FaceTop"]] },
    },
}

H.property {
    name = "the key helper is ready only once the running one says so, and a dead one is started again",
    world = "probe",
    check = function(w)
        P.setup(w)
        local readyFile, helper, keys, started = ".\\keypipe.ready", nil, 0, 0
        w.files[readyFile] = "left by an earlier game"
        w.env.io.popen = function()
            started = started + 1
            local mine = { alive = true }
            helper = mine
            function mine:write() if not self.alive then return nil, "broken pipe" end keys = keys + 1 return self end
            function mine:flush() return self end
            function mine:close() end
            return mine
        end
        local realkeys = w.require("lib.realkeys")
        for i = 1, 3 do
            assert(realkeys.start() and realkeys.start() and started == i, "not exactly one helper started")
            assert(not realkeys.ready(), "ready before the helper found the window")
            w.files[readyFile] = "ready"
            assert(realkeys.ready() and realkeys.tap(realkeys.ENTER) and keys == i, "no key sent")
            helper.alive = false
            assert(not realkeys.tap(realkeys.ENTER), "a key into a dead pipe counts as sent")
            assert(not realkeys.ready(), "a dead helper is ready")
        end
    end,
    breaks = {
        { file = KEYS, old = "os.remove(READY)", new = "" },
        { file = KEYS, old = "pipe, isReady = nil, false", new = "" },
    },
}

H.property {
    name = "keys go to the hidden helper when one listens for this folder, and no terminal is opened for another",
    world = "probe",
    check = function(w)
        P.setup(w)
        local real, lines = w.env.io.open, {}
        w.env.io.open = function(path, mode)
            if path ~= "\\\\.\\pipe\\spyroinput_" .. w.require("lib.paths").modDir:gsub("[^%w]+", "_"):lower() then return real(path, mode) end
            return { write = function(self, ...) lines[#lines + 1] = table.concat({ ... }) return self end,
                flush = function(self) return self end, close = function() end }
        end
        w.env.io.popen = function() error("a terminal window opened") end
        local realkeys = w.require("lib.realkeys")
        assert(realkeys.start() and not realkeys.ready(), "ready before the helper found the window")
        w.files[".\\keypipe.ready"] = "1 2"
        assert(realkeys.ready() and realkeys.tap(realkeys.ENTER) and lines[1] == "t 13\n", "the key did not reach the helper")
        realkeys.press(realkeys.LMB, true); realkeys.press(65, false)
        assert(lines[2] == "md\n" and lines[3] == "u 65\n", "pressed " .. tostring(lines[2]) .. tostring(lines[3]))
        for front, text in pairs { [true] = "1 2 1", [false] = "1 2 0" } do
            w.files[".\\keypipe.ready"] = text
            assert(realkeys.focused() == front, "in front: " .. tostring(realkeys.focused()) .. " for " .. text)
        end
        w.files[".\\keypipe.ready"] = ""
        assert(realkeys.focused() == nil, "an answer while the file is being written")
    end,
    breaks = { { file = KEYS, old = "if vk == realkeys.LMB then", new = "if false then" }, { file = KEYS, old = 'front and front == "1"', new = 'front ~= nil' }, { file = KEYS, old = 'pipe = io.open(SERVER, "r+")', new = "" } },
}

H.property {
    name = "topping up keeps health and lives full and leaves Sparx's pickup sphere alone",
    world = "probe", cases = 30,
    gen = function(r) return { max = r:int(1, 4), plain = r:bool(), minutes = r:int(1, 10), seed = r:int(1, 1e6) } end,
    check = function(w, c)
        P.setup(w)
        local r, pickup, lives = H.rng(c.seed), 100, 3
        local function attribute(v) return c.plain and v or { CurrentValue = v, BaseValue = v } end
        local health = c.max
        local pawn = P.object(w, "BP_Spyro_C")
        local set = P.object(w, "PhasmidHealthSystemAttributeSet", { HealthMax = attribute(c.max), GetOuter = function() return pawn end })
        local function setHealth(v) health = v set.HealthCurrent = attribute(v) end
        pawn.AbilitySystem = {
            MakeEffectContext = function() end,
            BP_ApplyGameplayEffectToSelf = function() setHealth(math.min(c.max, health + 1)) end,
        }
        setHealth(c.max)
        w.actors.PhasmidHealthSystemAttributeSet = { P.object(w, "PhasmidHealthSystemAttributeSet", { GetOuter = function() return w.pc end }), set }
        w.env.StaticFindObject = function() return P.object(w, "GE_BasicHeal_C") end
        local gs = P.object(w, "GameState", {
            ["get player inventory item count"] = function(_, _, _, out) out["item count"] = lives end,
            ["set player inventory item count"] = function(_, _, n, updateSettings)
                lives = n
                if updateSettings then pickup = pickup * 1.5 end
            end,
        })
        function w.statics:GetGameState() return gs end
        local invuln = w.require("lib.invuln")
        for _ = 1, c.minutes * 30 do
            if r:bool(0.3) then setHealth(r:int(0, c.max)) end
            if r:bool(0.2) then lives = lives - 1 end
            w.now = w.now + 2.01
            invuln.update(pawn)
            assert(health == c.max and lives == 99, "health " .. health .. ", lives " .. lives)
        end
        assert(pickup == 100, "the pickup sphere grew to " .. pickup)
    end,
    breaks = {
        { file = INVULN, old = "(gs, LIFE_ITEM, LIVES, false)", new = "(gs, LIFE_ITEM, LIVES, true)" },
        { file = INVULN, old = [[if type(v) == "number" then return v end]], new = "" },
    },
}

H.property {
    name = "a frame's buttons reach the game before its axes, as the engine sends them: a charge pressed with the stick never walks first",
    world = "probe",
    gen = function(r) return { button = r:pick { "jump", "charge", "flame" }, leftX = r:float(-1, 1), leftY = r:float(-1, 1) } end,
    check = function(w, c)
        local input, game = driven(w)
        input.hold({ leftX = c.leftX, leftY = c.leftY })
        input.press(c.button)
        input.apply(game.pawn, w.pc)
        local firstAxis
        for i, name in ipairs(game.order) do
            if name == c.button then assert(not firstAxis, c.button .. " arrived after an axis") end
            if not firstAxis and name:find("Stick") then firstAxis = i end
        end
        assert(game.down[c.button], c.button .. " was not pressed")
    end,
    breaks = {
        { file = INPUT, old = "    if not c then return false end\n    for key, event in pairs(input.BUTTONS) do",
            new = "    if not c then return false end\n    for _, event in pairs(input.AXES) do call(c, event, 0) end\n    for key, event in pairs(input.BUTTONS) do" },
    },
}
