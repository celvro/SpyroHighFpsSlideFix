-- Taking over the other game's Spyro (lib/spyroplace.lua): docs/findings/mirror-sync.md.
local H = require("harness")

local FLOAT = 2.15 -- a walker's height over the floor
local FLOOR = 50

-- Spyro with the engine's rule: only a touchdown sends the land event, and only that ends the jump ability.
local function game(w, c)
    local g = { x = 0, y = 0, z = -480, mode = c.mode, jumping = c.jumping, swimming = c.swimming }
    w.stubs["lib.invuln"] = { health = function() return 4, 4 end }
    w.env.FName = function(name) return name end
    local cmc = { CustomMovementMode = 0, Velocity = { X = 0, Y = 0, Z = 0 }, MovementMode = c.mode }
    function cmc:SetMovementMode(mode, custom) self.MovementMode, self.CustomMovementMode = mode, custom or 0 end
    local pawn = { AbilitySystem = {}, FollowCamera = { pitch = -9, yaw = 0 } }
    function pawn.AbilitySystem:HasMatchingGameplayTag(tag)
        if tag.TagName:find("Jumping") then return g.jumping end
        if tag.TagName:find("Skateboarding") then return g.skating == true end
        return g.swimming
    end
    -- The skateboard ability sets the mode; its end puts him back to walking.
    function pawn:IDoSkateboard() g.skating = true cmc:SetMovementMode(6, 4) end
    function pawn:OnSetSkateboardState(state) if state == "None" and g.skating then g.skating = false cmc:SetMovementMode(1, 0) end end
    function pawn:K2_GetActorLocation() return { X = g.x, Y = g.y, Z = g.z } end
    w.env.FindAllOf = function() return g.volumes end
    w.env.os = setmetatable({ clock = function() return g.clock or 0 end }, { __index = os })
    function pawn.FollowCamera:SetCameraYaw(yaw) self.yaw = yaw end
    function pawn.FollowCamera:SetCameraPitchYaw(pitch, yaw) self.pitch, self.yaw = pitch + 10, yaw end -- as the game's
    function pawn:K2_SetActorLocationAndRotation(at) g.x, g.y, g.z = at.X, at.Y, at.Z end
    local library = {}
    function library:SendGameplayEventToActor(_, tag)
        if tag.TagName == "Character.Event.Swim.Cancel" and g.swimming then
            g.swimming, g.jumping, cmc.MovementMode = false, true, 3 -- the end of a swim is a fall
        end
    end
    w.env.StaticFindObject = function() return library end
    local pc = { SetControlRotation = function() end }
    function g.step(dt)
        if cmc.MovementMode ~= 3 then return end
        g.z = g.z + cmc.Velocity.Z * dt
        if g.z <= FLOOR then -- he touches down below where a walker floats
            g.z, g.jumping, cmc.MovementMode = FLOOR + FLOAT, false, 1 end
    end
    g.pawn, g.pc, g.cmc = pawn, pc, cmc
    return g
end

H.property {
    world = "probe",
    name = "a sync onto the ground leaves Spyro walking there with no jump, fall or swim still active",
    cases = 60,
    gen = function(r)
        local from = r:int(1, 4)
        return { up = r:int(-4, 4) * 1e5, dt = 1 / r:int(30, 400), frames = r:int(3, 100), mode = ({ 1, 3, 5, 1 })[from],
                 jumping = from == 2 or from == 4, swimming = from == 3 }
    end,
    check = function(w, c)
        local g = game(w, c)
        local place = w.require("lib.spyroplace").place
        local source = { x = 10, y = 20, z = FLOOR + FLOAT - c.up, mode = 1, custom = 0, jumping = 0, swimming = 0, vx = 0, vy = 0, vz = 0 }
        for _ = 1, c.frames do
            place(g.pawn, g.pc, g.cmc, source, { x = 0, y = 0, z = c.up }, c.dt)
            g.step(c.dt)
        end
        assert(g.cmc.MovementMode == 1, "movement mode " .. g.cmc.MovementMode)
        assert(not g.jumping, "the jump ability is still active: he stands there falling")
        assert(not g.swimming, "the swim ability is still active")
        assert(math.abs(g.z - FLOOR - FLOAT) < 1, "left at height " .. g.z)
    end,
    breaks = {
        { file = "probe:lib/spyroplace.lua", old = "local grounded = spyroplace.landing and walks(s.mode) and s.jumping ~= 1", new = "local grounded = false" },
        { file = "probe:lib/spyroplace.lua", old = "send(pawn, SWIM_CANCEL)", new = "" },
        { file = "probe:lib/spyroplace.lua", old = "Z = s.z + origin.z", new = "Z = s.z" },
        { file = "probe:lib/spyroplace.lua", old = "vz = -LAND_DROP / math.max(dt or 0, 0.001)", new = "vz = 0" },
    },
}

-- Sgt. Byrd's component: it turns the actor to its own facing every tick.
local function sp3(w, g, yaw, own)
    local offsets, names = {}, { [0xEB0] = "target", [0xEB4] = "error", [0xEB8] = "rate", [0xEBC] = "now" }
    local facing = { target = math.rad(own), now = math.rad(own), error = 0.3, rate = 2 }
    w.env.PropertyTypes = { FloatProperty = 1 }
    w.env.RegisterCustomProperty = function(p) offsets[p.Name] = names[p.OffsetInternal] end
    g.pawn.SP3_Character = setmetatable({}, {
        __index = function(_, k) if k == "IsValid" then return function() return true end end local at = offsets[k] return facing[at] end,
        __newindex = function(_, k, v) facing[assert(offsets[k], k)] = v end,
    })
    g.yaw = yaw
    function g.pawn:K2_GetActorRotation() return { Yaw = g.yaw } end
    function g.pawn:K2_SetActorLocationAndRotation(_, rot) g.yaw = rot.Yaw end
    function g.turn(dt) -- the interpolation keeps what is left to turn, and how fast
        facing.error = facing.error + facing.rate * dt
        facing.now = facing.target - facing.error
        facing.error, facing.rate = facing.error * 0.8, 0
        g.yaw = math.deg(facing.now)
    end
    return facing
end
local function apart(a, b) return math.abs((a - b + 180) % 360 - 180) end

H.property {
    world = "probe",
    name = "a sync turns a character that keeps its own facing, and leaves a facing it does not recognise alone",
    cases = 40,
    gen = function(r) return { mode = 1, jumping = false, swimming = false, from = r:float(-180, 180), to = r:float(-180, 180), strange = r:bool(0.3) } end,
    check = function(w, c)
        local g = game(w, c)
        local facing = sp3(w, g, c.from, c.strange and c.from + 40 or c.from)
        local before = facing.now
        w.require("lib.spyroplace").place(g.pawn, g.pc, g.cmc, { x = 0, y = 0, z = 0, yaw = c.to, mode = 1, jumping = 0, swimming = 0 },
            { x = 0, y = 0, z = 0 }, 1 / 300)
        if c.strange then assert(facing.now == before, "wrote into a facing that is not the actor's") return end
        for _ = 1, 3 do g.turn(1 / 300) end
        assert(apart(g.yaw, c.to) < 0.1, string.format("faces %.1f, want %.1f", g.yaw, c.to))
    end,
    breaks = {
        { file = "probe:lib/spyroplace.lua", old = "pcall(turnSp3, pawn, s.yaw or 0)", new = "" },
        { file = "probe:lib/spyroplace.lua", old = "= facing, facing, 0, 0", new = "= facing, facing, sp3.SyncYawError, sp3.SyncYawRate" },
        { file = "probe:lib/spyroplace.lua", old = "<= OWN_FACING) then return end", new = "<= 360) then return end" },
    },
}

H.property {
    world = "probe",
    name = "a sync into the air or water takes over the source's movement mode and velocity",
    cases = 30,
    gen = function(r) return { dt = 1 / r:int(30, 400), mode = 1, jumping = false, swimming = false, want = r:int(0, 1) == 0 and 3 or 5, vz = r:int(-400, 400) } end,
    check = function(w, c)
        local g = game(w, c)
        w.require("lib.spyroplace").place(g.pawn, g.pc, g.cmc,
            { x = 1, y = 2, z = 300, mode = c.want, custom = 0, jumping = c.want == 3 and 1 or 0, swimming = c.want == 5 and 1 or 0, vz = c.vz },
            { x = 0, y = 0, z = 0 }, c.dt)
        assert(g.cmc.MovementMode == c.want, "movement mode " .. g.cmc.MovementMode)
        assert(g.cmc.Velocity.Z == c.vz, "falling at " .. g.cmc.Velocity.Z)
    end,
    breaks = { { file = "probe:lib/spyroplace.lua", old = "cmc:SetMovementMode(math.floor(s.mode), math.floor(s.custom or 0))", new = "" } },
}

H.property {
    world = "probe",
    name = "a sync turns the camera to the source's heading and leaves its tilt alone",
    cases = 20,
    gen = function(r) return { yaw = r:float(-179, 179), pitch = r:float(-20, 20) } end,
    check = function(w, c)
        local g = game(w, { mode = 1, jumping = false, swimming = false })
        w.require("lib.spyroplace").place(g.pawn, g.pc, g.cmc, { x = 0, y = 0, z = 0, mode = 1, jumping = 0, swimming = 0,
            ctrlPitch = c.pitch, ctrlYaw = c.yaw, camYaw = c.yaw }, { x = 0, y = 0, z = 0 }, 1 / 300)
        H.near(g.pawn.FollowCamera.yaw, c.yaw, 0.01, "heading")
        H.near(g.pawn.FollowCamera.pitch, -9, 0.01, "tilt")
    end,
    breaks = {
        { file = "probe:lib/spyroplace.lua", old = "SetCameraYaw(s.camYaw)", new = "SetCameraPitchYaw(s.ctrlPitch, s.camYaw)" },
    },
}

H.property {
    world = "probe",
    name = "a sync onto a skating Spyro starts the skateboard ability by the nearest volume, one onto a walking Spyro ends it",
    cases = 40,
    gen = function(r) return { mode = 1, jumping = false, swimming = false, skates = r:bool(), before = r:bool(), volumes = r:int(0, 4), near = r:int(1, 4) } end,
    check = function(w, c)
        local g = game(w, c)
        g.volumes, g.used = {}, {}
        for i = 1, c.volumes do
            local volume = { IsValid = function() return true end, GetFName = function() return { ToString = function() return "Volume" .. i end } end }
            function volume:K2_GetActorLocation() return { X = 1000 + math.abs(i - c.near) * 500, Y = 0, Z = 0 } end
            function volume:ForceEnterTrigger(pawn) g.used[#g.used + 1] = i pawn:IDoSkateboard(false) end
            g.volumes[i] = volume
        end
        if c.before then g.pawn:IDoSkateboard(false) end
        local place = w.require("lib.spyroplace").place
        for i = 1, 20 do
            g.clock = i / 100
            place(g.pawn, g.pc, g.cmc, { x = 1000, y = 0, z = 0, mode = c.skates and 6 or 1, custom = c.skates and 4 or 0, jumping = 0,
                swimming = 0, vx = 300 }, { x = 0, y = 0, z = 0 }, 0.01)
        end
        assert((g.skating == true) == c.skates, "skateboard ability active: " .. tostring(g.skating))
        assert(g.cmc.MovementMode == (c.skates and 6 or 1), "movement mode " .. g.cmc.MovementMode)
        assert(g.cmc.Velocity.X == 300, "speed " .. g.cmc.Velocity.X)
        if c.skates and not c.before and c.volumes > 0 then
            assert(#g.used == 1 and g.used[1] == math.min(c.near, c.volumes), "started by volume " .. table.concat(g.used, ","))
        else assert(#g.used == 0, "started again") end
    end,
    breaks = {
        { file = "probe:lib/spyroplace.lua", old = "(skates and startSkating or stopSkating)(pawn)", new = "" },
        { file = "probe:lib/spyroplace.lua", old = "if far < least then", new = "if far > 1e9 or not nearest then" },
    },
}

H.property {
    world = "probe",
    name = "a skateboard ability that does not start is not asked for every frame",
    cases = 1,
    gen = function() return { mode = 1, jumping = false, swimming = false } end,
    check = function(w, c)
        local g = game(w, c)
        local asked = 0
        g.pawn.IDoSkateboard = function() asked = asked + 1 end
        for i = 1, 100 do
            g.clock = i / 100
            w.require("lib.spyroplace").place(g.pawn, g.pc, g.cmc, { x = 0, y = 0, z = 0, mode = 6, custom = 4 }, { x = 0, y = 0, z = 0 }, 0.01)
        end
        assert(asked >= 2 and asked <= 5, "asked " .. asked .. " times in a second")
    end,
    breaks = { { file = "probe:lib/spyroplace.lua", old = "if os.clock() - asked < ASK_EVERY then return end", new = "" } },
}

H.rule {
    name = "an origin handed to lib/spyroplace.lua has a height",
    files = function(path) return path:find("^tools/tests/game/") ~= nil or path:find("^ue4ss/DevMods/.*%.lua$") ~= nil end,
    find = function(text, report)
        if not text:find("lib.spyroplace", 1, true) then return end
        local n = 0
        for line in (text .. "\n"):gmatch("(.-)\r?\n") do
            n = n + 1
            if line:find("{%s*x%s*=[^,{}]+,%s*y%s*=[^,{}]+}") then report(n, "no z: " .. line:sub(1, 90)) end
        end
    end,
    bad = { "require('lib.spyroplace').read(pawn, pc, cmc, {x=0,y=0})", 'local p = require("lib.spyroplace")\nlocal origin = { x = at.X, y = at.Y }' },
    good = { "require('lib.spyroplace').read(pawn, pc, cmc, {x=o.X,y=o.Y,z=o.Z})", "local size = { x = 1, y = 2 }" },
}
