-- lib/util.lua, profile.lua, row.lua, trace.lua, anim.lua, config.lua
local H = require("harness")
local P = require("probelib_model")
local UTIL, PROFILE, TRACE = "probe:lib/util.lua", "probe:lib/profile.lua", "probe:lib/trace.lua"
local ANIM, CONFIG, ROW = "probe:lib/anim.lua", "probe:config.lua", "probe:lib/row.lua"

H.property {
    name = "an angle difference is the short way round",
    world = "probe",
    gen = function(r) return { a = r:float(-180, 180), turn = r:float(-179, 179), laps = r:int(-2, 2) } end,
    check = function(w, c)
        P.setup(w)
        H.near(w.require("lib.util").angleDiff(c.a + c.turn + 360 * c.laps, c.a), c.turn, 1e-9, "difference")
    end,
    breaks = { { file = UTIL, old = "return (a - b + 180) % 360 - 180", new = "return a - b" } },
}

H.property {
    name = "a game call that never worked is tried once, one that has worked is tried every time",
    world = "probe",
    gen = function(r)
        local works = {}
        for i = 1, 30 do works[i] = r:bool() end
        return { works = works }
    end,
    check = function(w, c)
        P.setup(w)
        local util, tries = w.require("lib.util"), 0
        for i, works in ipairs(c.works) do
            local value = util.tryCall("call", function() tries = tries + 1 return works and i or error("gone") end)
            assert(value == (works and c.works[1] and i or nil), "call " .. i .. " gave " .. tostring(value))
        end
        assert(tries == (c.works[1] and #c.works or 1), tries .. " tries")
    end,
    breaks = {
        { file = UTIL, old = "if known == false then return nil end", new = "" },
        { file = UTIL, old = "if known == nil then", new = "if true then" },
    },
}

H.property {
    name = "a vector out-param is found wherever UE4SS puts it, and a reused hit goes back in empty",
    world = "probe",
    gen = function(r) return { where = r:int(1, 3), x = r:float(-9, 9) } end,
    check = function(w, c)
        P.setup(w)
        local util = w.require("lib.util")
        local a, own, v = {}, {}, { X = c.x, Y = 1, Z = 2 }
        if c.where == 1 then a.Velocity = v elseif c.where == 2 then own.Velocity = v else own.X, own.Y, own.Z = c.x, 1, 2 end
        assert(util.outVector({ a, own }, own, "Velocity").X == c.x, "the wrong vector")
        local hit = {}
        for _ = 1, 3 do
            for k in pairs(util.clearHit(hit)) do error("handed back " .. k) end
            hit.Time, hit.PhysMaterial, hit.Actor, hit.Component = 1, {}, {}, {}
        end
    end,
    breaks = {
        { file = UTIL, old = [[if v ~= nil and type(v.X) == "number" then return v end]], new = "" },
        { file = UTIL, old = [[if type(own.X) == "number" then return own end]], new = "" },
        { file = UTIL, old = "hit[k] = nil", new = "" },
    },
}

H.property {
    name = "the profiler reports the trackers' time, not its own clock reads",
    world = "probe",
    gen = function(r) return { read = r:float(1e-6, 2e-5), one = r:float(1e-4, 1e-3), two = r:float(1e-4, 1e-3), swapped = r:bool() } end,
    check = function(w, c)
        P.setup(w)
        w.require("config").PROFILE = true
        local t = 1000.25
        function w.statics:GetAccurateRealTime(_, seconds, partial)
            t = t + c.read
            local a, b = seconds, c.swapped and seconds or partial
            if c.swapped then a = partial end
            a.Seconds, b.PartialSeconds = math.floor(t), t % 1
        end
        local profile = w.require("lib.profile")
        local one = profile.wrap("one", { CLASS = "x", update = function(...) t = t + c.one return ... end })
        local two = profile.wrap("two", { update = function() t = t + c.two end })
        assert(one.CLASS == "x", "a constant is gone")
        for _ = 1, 4000 do
            profile.beginFrame(w.pc, w.statics)
            local a, b = one.update(1, 2)
            assert(a == 1 and b == 2, "the result is lost")
            two.update()
            profile.endFrame(1 / 320)
            t = t + 1 / 320
        end
        local line = assert(P.logged(w, "probe avg"), "no summary")
        H.near(tonumber(line:match("probe avg ([%d.]+)")), (c.one + c.two) * 1000, 2e-3, "probe ms per frame")
        line = P.logged(w, "ms/frame: ")
        H.near(tonumber(line:match("one ([%d.]+)")), c.one * 1000, 2e-3, "tracker one")
        H.near(tonumber(line:match("two ([%d.]+)")), c.two * 1000, 2e-3, "tracker two")
    end,
    breaks = {
        { file = PROFILE, old = "clockCost * (framePairs * 2 + 1)", new = "0" },
        { file = PROFILE, old = "math.max(0, (t1 - t0) - clockCost)", new = "t1 - t0" },
        { file = PROFILE, old = "local whole = secondsOut.Seconds or partialOut.Seconds", new = "local whole = secondsOut.Seconds" },
        { file = PROFILE, old = "wrapped[key] = value\n", new = "" },
    },
}

-- The text that leads to the out-param in row.buildLite (row.build has the same lines elsewhere).
local LITE_TAG = "r.camYaw, r.camPitch = camRot.Yaw, camRot.Pitch\n    end\n    if config.ROW_CHARGE_TAG then\n"
    .. "        r.chargeTag = tryCall(\"IGetIsCharging\", function()\n            local out = "

H.property {
    name = "reading the charge tag every frame hands the game one out-param table",
    world = "probe", cases = 10,
    gen = function(r) return { frames = r:int(2, 50) } end,
    check = function(w, c)
        P.setup(w)
        w.stubs["lib.mouse"] = { raw = 0 }
        local config = w.require("config")
        config.ROW_CAMERA, config.ROW_STICKS, config.ROW_DUST, config.ROW_CHARGE_TAG = false, false, false, true
        local zero, tables, count = { X = 0, Y = 0, Z = 0 }, {}, 0
        local cmc = P.object(w, "CMC", { Velocity = zero, GetLastInputVector = function() return zero end, GetCurrentAcceleration = function() return zero end,
            CurrentFloor = { HitResult = { ImpactNormal = zero } }, MaxWalkSpeed = 268.5 })
        local charging = false
        local pawn = P.object(w, "BP_Spyro_C", {
            K2_GetActorLocation = function() return zero end, K2_GetActorRotation = function() return { Yaw = 0 } end, IsPlayingRootMotion = function() end,
            IGetIsCharging = function(_, out)
                if not tables[out] then tables[out], count = true, count + 1 end
                out.IsCharging = charging
            end,
        })
        function w.statics:GetWorldDeltaSeconds() return 1 / 30 end
        local camera = P.object(w, "PlayerCameraManager")
        P.free(camera)
        w.pc = P.object(w, "PlayerController", { GetControlRotation = function() return { Yaw = 0 } end, PlayerCameraManager = camera })
        local row = w.require("lib.row")
        for i = 1, c.frames do
            charging = i % 3 == 0
            assert(row.build(w.pc, pawn, cmc, w.statics, i).charging == charging, "charging is wrong")
            assert(row.buildLite(w.pc, pawn, cmc, w.statics, i).charging == charging, "the cut-down row disagrees")
        end
        assert(count == 1, count .. " tables")
    end,
    breaks = { { file = ROW, old = LITE_TAG .. "chargeOut", new = LITE_TAG .. "{}" } },
}

local READS = { "x", "y", "z", "yaw", "vx", "vy", "vz", "inputX", "inputY", "accelX", "accelY", "gravityScale", "simStep", "floorDist", "floorNz",
    "jumpHoldTime", "jumpMaxHoldTime", "jumpForceRemaining", "maxWalkSpeed", "maxAccel", "jumpZVelocity", "fallingLateralFriction", "groundFriction" }
local DERIVED = { "time", "dt", "mode", "customMode", "stickX", "stickY", "stickRX", "inputDt", "velYaw", "camYaw", "camPitch", "camOffset", "camRate",
    "ctrlYaw", "followCamYaw", "mouseRaw", "camCtrInterp", "camDist", "camHeight", "camFov", "camRadDefault" }

H.property {
    name = "a trace row has a value under every column, also when a property did not read as a number",
    world = "probe",
    gen = function(r) return { odd = r:pick(READS), as = r:int(1, 3) } end,
    check = function(w, c)
        P.setup(w)
        w.require("config").TRACE = true
        local r = {}
        for _, k in ipairs(READS) do r[k] = 1.5 end
        for _, k in ipairs(DERIVED) do r[k] = 1 end
        r[c.odd] = ({ [2] = {}, [3] = "None" })[c.as]
        w.require("lib.trace").writeRow(r)
        local header, row = w.files[w.require("lib.paths").trace]:match("^(.-)\n(.-)\n$")
        local _, columns = header:gsub(",", "")
        local _, values = row:gsub(",", "")
        assert(columns == values, values + 1 .. " values under " .. columns + 1 .. " columns")
    end,
    breaks = {
        { file = TRACE, old = "num(r.x), ", new = "r.x, " },
        { file = TRACE, old = "mouse_raw,cam_ctr_interp,", new = "mouse_raw," },
    },
}

H.property {
    name = "a held character animates whatever state the game left it in, and gets that state back",
    world = "probe",
    gen = function(r)
        return { MeshComponentUpdateFlag = r:int(0, 3), bEnableUpdateRateOptimizations = r:bool(), bPauseAnims = r:bool(), bNoSkeletonUpdate = r:bool(),
            GlobalAnimRateScale = r:pick { 0, 1, 0.5 }, ticking = r:bool(), dilation = r:pick { 0, 1, 0.5 }, freed = r:bool(0.2) }
    end,
    check = function(w, c)
        P.setup(w)
        local mesh = P.object(w, "Mesh", { IsComponentTickEnabled = function(self) return self.ticking end,
            SetComponentTickEnabled = function(self, on) self.ticking = on end })
        local actor = P.object(w, "Character", { Mesh = mesh, CustomTimeDilation = c.dilation })
        for k, v in pairs(c) do if k ~= "freed" and k ~= "dilation" then mesh[k] = v end end
        local anim = w.require("lib.anim")
        local held = anim.hold(actor)
        assert(mesh.MeshComponentUpdateFlag == 0 and not mesh.bEnableUpdateRateOptimizations and not mesh.bPauseAnims and not mesh.bNoSkeletonUpdate
            and mesh.GlobalAnimRateScale > 0 and mesh.ticking and actor.CustomTimeDilation > 0, "the animation would stand still or skip")
        if c.freed then P.free(mesh) P.free(actor) end
        anim.release(held)
        P.untouched(w)
        if c.freed then return end
        for k, v in pairs(c) do if k ~= "freed" and k ~= "dilation" then assert(mesh[k] == v, k .. " was not put back") end end
        assert(actor.CustomTimeDilation == c.dilation, "the time dilation was not put back")
    end,
    breaks = {
        { file = ANIM, old = "mesh.MeshComponentUpdateFlag = ALWAYS_TICK", new = "" },
        { file = ANIM, old = "mesh.bEnableUpdateRateOptimizations = false", new = "" },
        { file = ANIM, old = "if held.dilation == 0 then actor.CustomTimeDilation = 1 end", new = "" },
        { file = ANIM, old = "if not held.ticking then mesh:SetComponentTickEnabled(true) end", new = "" },
        { file = ANIM, old = "if held.uro ~= nil then mesh.bEnableUpdateRateOptimizations = held.uro end", new = "" },
        { file = ANIM, old = "or not held.mesh:IsValid() then return end", new = "then return end" },
    },
}

H.property {
    name = "the committed switches do not profile, and read what the trackers that are on need",
    world = "probe",
    check = function(w)
        P.setup(w)
        local config = w.require("config")
        assert(config.PROFILE == false, "PROFILE is on")
        assert(w.require("lib.mode").NAMES[config.MODE], "no such MODE")
        local needs = { camera = { "ROW_CAMERA", "ROW_STICKS" }, charge = { "ROW_CAMERA", "ROW_STICKS" }, supercharge = { "ROW_CAMERA" }, flight = { "ROW_STICKS" } }
        for tracker, rows in pairs(needs) do
            for _, row in ipairs(rows) do assert(not config.TRACKERS[tracker] or config[row], tracker .. " is on without " .. row) end
        end
    end,
    breaks = {
        { file = CONFIG, old = "PROFILE = false,", new = "PROFILE = true," },
        { file = CONFIG, old = "ROW_STICKS = true,", new = "ROW_STICKS = false," },
    },
}
