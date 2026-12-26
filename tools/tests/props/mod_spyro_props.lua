-- The fixes for Spyro and the other playable characters: docs/findings/jump-glide.md, charge-turn-camera.md, charge-dust.md,
-- char-agent9.md, char-sparx.md
local H = require("harness")
local M = require("engine_model")
local JUMP, GLIDE, CHARGE, CAMERA = "mod:fixes/jump.lua", "mod:fixes/glide.lua", "mod:fixes/charge.lua", "mod:fixes/camera.lua"
local GRAVITY = 980

local function highFps(r) return r:int(60, 500) end

-- A jump: gravity is off until the button is let go at `release`, or for the hold time plus one frame. Returns the apex.
local function jumpApex(w, fps, speed, release, interrupt)
    M.mod(w)
    local fix = w.require("fixes.jump")
    local dt, hold = 1 / fps, 0.233
    local cmc = M.object { GravityScale = 1, Velocity = M.vec(), MovementMode = 1 }
    function cmc:GetGravityZ() return -GRAVITY end
    local pawn = M.object { JumpMaxHoldTime = hold }
    local ctx = { pawn = pawn, cmc = cmc, dt = dt }
    local function update() ctx.mode, ctx.vel = cmc.MovementMode, cmc.Velocity fix.update(ctx) end
    update()
    cmc.MovementMode, cmc.Velocity, cmc.GravityScale = 3, M.vec(100, 0, speed), 0
    local floating = math.ceil(hold / dt - 1e-9) + 1
    if release then floating = math.min(floating, math.ceil(release / dt - 1e-9)) end
    local z, apex = 0, 0
    for frame = 1, 4 * fps do
        if release and frame == floating + 1 and cmc.GravityScale == 0 then cmc.GravityScale = 1 end
        local before = cmc.Velocity.Z
        local after = before - GRAVITY * cmc.GravityScale * dt
        z = z + (before + after) / 2 * dt
        apex = math.max(apex, z)
        cmc.Velocity = M.vec(100, 0, after)
        if frame == floating and not (release and floating < math.ceil(hold / dt - 1e-9) + 1) then cmc.GravityScale = 1 end
        if interrupt and frame == floating + 2 then cmc.MovementMode = 1 end
        update()
        if cmc.MovementMode == 1 then return apex, cmc.GravityScale end
        if z < 0 then break end
    end
    return apex, cmc.GravityScale
end

H.property {
    name = "a jump peaks where it does at 30 FPS, held to the end or let go at any time",
    world = "mod",
    gen = function(r) return { fps = highFps(r), speed = r:float(300, 600), release = r:bool(0.6) and r:float(0.02, 0.2) or nil } end,
    check = function(w, c)
        local dt = 1 / c.fps
        if 0.233 % dt < 2e-4 then return end -- the timer fires on a frame's edge
        local ref = c.release
        if c.release then -- 30 FPS floats for the whole frames nearest the hold
            local frames = c.release * 30
            if math.abs(frames % 1 - 0.5) < 0.1 then return end -- a tie: either frame is right
            ref = (math.max(1, math.floor(frames + 0.5)) - 0.5) / 30
        end
        local reference = jumpApex(H.world("mod"), 30, c.speed, ref)
        H.near(jumpApex(w, c.fps, c.speed, c.release), reference, 1.05 * c.speed * dt + 0.5, "apex")
    end,
    breaks = {
        { file = JUMP, old = "(math.ceil(holdTime * REFERENCE_FPS - 1e-4) + lagFrames)", new = "math.ceil(holdTime * REFERENCE_FPS - 1e-4)" },
        { file = JUMP, old = "local EMULATE_RELEASE_ROUNDING = true", new = "local EMULATE_RELEASE_ROUNDING = false" },
        { file = JUMP, old = "math.floor(releaseTime * REFERENCE_FPS + 0.5)", new = "math.ceil(releaseTime * REFERENCE_FPS - 1e-4)" },
        { file = JUMP, old = "local vz2 = vel.Z * vel.Z + 2 * g * j.vz * leftover", new = "local vz2 = vel.Z * vel.Z + 2 * g * leftover * 1000" },
    },
}

H.property {
    name = "a jump cut short by a landing gets its gravity back",
    world = "mod",
    gen = function(r) return { fps = r:int(200, 500), speed = r:float(300, 600) } end,
    check = function(w, c)
        local _, gravity = jumpApex(w, c.fps, c.speed, nil, true)
        assert(gravity == 1, "left without gravity")
    end,
    breaks = { { file = JUMP, old = "        cmc.GravityScale = jump.restoreGravity\n", new = "\n" } },
}

H.property {
    name = "an early-pressed glide starts when 30 FPS starts it, once, and never after landing",
    world = "mod",
    gen = function(r)
        return { fps = r:int(90, 500), wait = r:pick { 0.3, 0.75, 0.85 }, press = (r:int(2, 36) - r:float(0.3, 0.7)) / 30, lands = r:bool(0.2) }
    end,
    check = function(w, c)
        local dt, starts = 1 / c.fps, {}
        if math.abs(c.press - c.wait - dt) < 2 * dt then return end -- pressed in the frame the wait ends
        M.mod(w, { FIX_GLIDE_DISTANCE = false })
        local fix = w.require("fixes.glide")
        local pawn = M.object {}
        local cmc = M.object { MaxAcceleration = 1000, BrakingDecelerationFlying = 0 }
        local ability = M.object { OwnerCharacter = pawn, GlideRequested = false, WaitForGlideElapsed = false }
        function ability:OnGlideRequested()
            if self.WaitForGlideElapsed then starts[#starts + 1] = w.time else self.GlideRequested = true end
        end
        local ctx = { pawn = pawn, cmc = cmc, pc = M.object {}, mode = 3, vel = M.vec(), dt = dt }
        for _ = 1, 200 do w.frame(dt) fix.update(ctx) end
        w.frame(dt)
        local jumpStart, waitFrom = w.time - dt, w.time
        w.callHook(ability, c.wait)
        fix.update(ctx)
        local pressed, elapsed = false, false
        for _ = 1, 2 * c.fps do
            w.frame(dt)
            if not elapsed and w.time - waitFrom >= c.wait then
                elapsed, ability.WaitForGlideElapsed = true, true
                if ability.GlideRequested then ability:OnGlideRequested() end
            end
            if not pressed and w.time - dt - jumpStart >= c.press then pressed = true ability:OnGlideRequested() end
            if c.lands and w.time - jumpStart > 0.2 then ctx.mode = 1 end
            fix.update(ctx)
            if #starts > 0 then break end
        end
        if c.lands then
            assert(c.press <= 0.2 or #starts <= 1, "started more than once")
            return
        end
        local grid = function(t) return math.ceil(t * 30 - 1e-6) / 30 end
        H.near(starts[1] - jumpStart, math.max(1 / 30 + grid(c.wait), grid(c.press)), 1.5 * dt, "glide start")
    end,
    breaks = {
        { file = GLIDE, old = "waitEnd = jumpStart + REFERENCE_DT + math.ceil", new = "waitEnd = jumpStart + math.ceil" },
        { file = GLIDE, old = "g.pressedAt = g.pressedAt or onReferenceGrid(g.jumpStart, now - ctx.dt * 1.5)", new = "g.pressedAt = g.pressedAt or now" },
    },
}

-- A glide at constant velocity whose moves land on the float32 lattice.
local function glider(w, fps, vx, vy, blocked)
    M.mod(w, { FIX_GLIDE_START = false })
    local fix = w.require("fixes.glide")
    local pos, dt = M.vec(M.FAR, M.FAR, M.FAR), 1 / fps
    local pawn = M.object { IsPlayingRootMotion = function() return false end, K2_GetActorLocation = function() return M.vec(pos.X, pos.Y, pos.Z) end }
    local pushes = 0
    pawn.K2_AddActorWorldOffset = M.mover(function(_, o, sweep)
        assert(o.Z == 0 and sweep, "corrections are swept and level")
        pushes = pushes + 1
        if not blocked then pos.X, pos.Y = pos.X + o.X, pos.Y + o.Y end
    end)
    local cmc = M.object { MaxAcceleration = 850, BrakingDecelerationFlying = 1000 }
    local ctx = { pawn = pawn, cmc = cmc, dt = dt, mode = 5, vel = M.vec(vx, vy, -114) }
    local function frame()
        w.frame(dt)
        pos.X, pos.Y = H.f32(pos.X + vx * dt), H.f32(pos.Y + vy * dt)
        fix.update(ctx)
    end
    return frame, pos, function() return pushes end
end

H.property {
    name = "a glide covers its velocity's distance on every heading, and a move by something else is not undone",
    world = "mod",
    gen = function(r) return { fps = highFps(r), angle = r:float(0, 6.28), jolt = r:bool(0.3) and r:float(1, 50) or 0 } end,
    check = function(w, c)
        local vx, vy = 367.74 * math.cos(c.angle), 367.74 * math.sin(c.angle)
        local frame, pos = glider(w, c.fps, vx, vy)
        frame()
        local x, y = pos.X, pos.Y
        for _ = 1, c.fps do frame() end
        pos.X, x = H.f32(pos.X + c.jolt), x + c.jolt
        for _ = 1, c.fps do frame() end
        H.near(pos.X - x, 2 * vx, 0.1, "distance along X")
        H.near(pos.Y - y, 2 * vy, 0.1, "distance along Y")
    end,
    breaks = {
        { file = "mod:lib/lattice.lua", old = "if ox == 0 and oy == 0 then", new = "if true then" },
        { file = "mod:lib/lattice.lua", old = "if math.abs(rx) > sx * 1.01 or math.abs(ry) > sy * 1.01 then", new = "if false then" },
        { file = "mod:lib/lattice.lua", old = "util.clearHit(SWEEP_HIT)", new = "SWEEP_HIT" },
    },
}

H.property {
    name = "a glide correction stopped by a wall does not build up into pushing every frame",
    world = "mod",
    gen = function(r) return { fps = r:int(200, 500), angle = r:float(0, 6.28) } end,
    check = function(w, c)
        local frame, _, pushes = glider(w, c.fps, 367.74 * math.cos(c.angle), 367.74 * math.sin(c.angle), true)
        for _ = 1, 2 * c.fps do frame() end
        assert(pushes() < 1.9 * c.fps, "pushed into the wall " .. pushes() .. " times")
    end,
    breaks = { { file = "mod:lib/lattice.lua", old = "s.x, s.y, s.ex, s.ey = moved.X, moved.Y, 0, 0\n        return true", new = "" } },
}

-- A charge on the ground at full lock: returns how far the velocity trails the facing once steady.
local function chargeLag(w, fps, turn)
    M.mod(w, { FIX_MOUSE_CHARGE_STEERING = false })
    local fix = w.require("fixes.charge")
    local body, cmc = M.walker(w, { MaxWalkSpeed = 458.5, MaxAcceleration = 1000, BrakingDecelerationWalking = 100 }, 0)
    local charging = true
    function body:IGetIsCharging(out) out.IsCharging = charging end
    local movement, dt, yaw = w.require("lib.movement"), 1 / fps, 0
    cmc.Velocity = M.vec(458.5, 0)
    local function frame()
        yaw = yaw + turn * dt
        local v = cmc.Velocity
        local vx, vy = movement.calcWalkingVelocity(cmc, v.X, v.Y, 1000 * math.cos(yaw), 1000 * math.sin(yaw), dt)
        cmc.Velocity = M.vec(vx, vy)
        fix.update { pawn = body, cmc = cmc, dt = dt, mode = 1, vel = cmc.Velocity }
    end
    for _ = 1, 2 * fps do frame() end
    local lag = math.deg(yaw) - math.deg(math.atan(cmc.Velocity.Y, cmc.Velocity.X))
    return (lag + 180) % 360 - 180, cmc, function() charging = false frame() end
end

H.property {
    name = "a charging Spyro slips as far behind his facing as at 30 FPS, and keeps his friction afterwards",
    world = "mod", cases = 40,
    gen = function(r) return { fps = highFps(r), turn = math.rad(r:float(40, 131)) } end,
    check = function(w, c)
        local reference = chargeLag(H.world("mod"), 30, c.turn)
        local lag, cmc, stop = chargeLag(w, c.fps, c.turn)
        H.near(lag, reference, 0.25, "degrees behind")
        stop()
        assert(cmc.GroundFriction == 8, "friction left at " .. cmc.GroundFriction)
    end,
    breaks = {
        { file = CHARGE, old = "math.max(base, referenceFriction(base, cmc.MaxAcceleration, speed, dt))", new = "base" },
        { file = CHARGE, old = "if slip then cmc.GroundFriction = slip.base end\n        slip = nil\n        return", new = "slip = nil\n        return" },
        { file = CHARGE, old = "local base = slip and slip.base or cmc.GroundFriction", new = "local base = cmc.GroundFriction" },
    },
}

H.property {
    name = "a hand movement steers a mouse charge the same at every framerate, and a value the game held back stays",
    world = "mod",
    gen = function(r) return { fps = highFps(r), speed = r:float(5, 60), disabled = r:bool(0.2), other = r:bool(0.2) } end,
    check = function(w, c)
        M.mod(w, { FIX_CHARGE_TURN_SLIP = false })
        local fix = w.require("fixes.charge")
        local input = M.object { InputAxisRightStickX = 0 }
        function input:IsKeyboardMouseAndUsingMouseCheckingXAxis(out) out["Is Using"] = not c.other end
        local pawn = M.object { IGetIsCharging = function(_, out) out.IsCharging = true end }
        local cmc, dt = M.object { MaxWalkSpeed = 458.5 }, 1 / c.fps
        local ctx = { pawn = pawn, cmc = cmc, dt = dt, mode = 1, vel = M.vec(458.5, 0) }
        fix.update(ctx)
        for _ = 1, c.fps do
            w.frame(dt)
            local raw = c.speed * dt
            input.InputAxisRightStickX = c.disabled and 0 or raw
            w.callHook(input, raw)
            w.callHook(input, raw)
            fix.update(ctx)
        end
        H.near(input.InputAxisRightStickX, c.disabled and 0 or c.other and c.speed * dt or c.speed / 30, 1e-9, "stored mouse X")
    end,
    breaks = {
        { file = CHARGE, old = "component.InputAxisRightStickX = mouseReferenceValue()", new = "" },
        { file = CHARGE, old = "if component.InputAxisRightStickX == raw then", new = "if true then" },
        { file = CHARGE, old = "local MOUSE_HISTORY = 64", new = "local MOUSE_HISTORY = 8" },
    },
}

local function cameraCtx(w, fields)
    M.mod(w)
    local camera = M.object(fields)
    camera.transition = false
    function camera:IsTransitioning() return self.transition end
    local pawn = M.object { FollowCamera = camera, yaw = 0 }
    function pawn:K2_GetActorRotation() return { Yaw = self.yaw } end
    function pawn:IGetIsCharging(out) out.IsCharging = true end
    local pc = M.object { yaw = 0 }
    function pc:GetControlRotation() return { Yaw = self.yaw } end
    return { pawn = pawn, pc = pc, dt = 1 / 320 }, camera, w.require("fixes.camera")
end

H.property {
    name = "the camera trails a turning Spyro as far as at 30 FPS, and a settings blend is left alone",
    world = "mod",
    gen = function(r) return { fps = highFps(r), speed = r:pick { 3.5, 5 }, next = r:float(2, 8) } end,
    check = function(w, c)
        local ctx, camera, fix = cameraCtx(w, { m_ctrInterp = c.speed })
        local function trail(fps, update)
            local gap = 0
            for _ = 1, 4 * fps do
                gap = gap + 131 / fps
                gap = gap * (1 - math.min(camera.m_ctrInterp / fps, 1))
                if update then ctx.dt = 1 / fps fix.centering.update(ctx) end
            end
            return gap
        end
        local reference = trail(30, false)
        trail(c.fps, true)
        H.near(trail(c.fps, true), reference, 0.05, "degrees behind")
        camera.transition, camera.m_ctrInterp = true, c.next
        fix.centering.update(ctx)
        assert(camera.m_ctrInterp == c.next, "wrote over a blend")
        camera.transition = false
        fix.centering.update(ctx)
        ctx.dt = 1 / 30
        fix.centering.update(ctx)
        H.near(camera.m_ctrInterp, c.next, 1e-6, "the game's own speed at 30 FPS")
    end,
    breaks = {
        { file = CAMERA, old = "component.m_ctrInterp = util.referenceInterpSpeed(camera.base, ctx.dt)", new = "component.m_ctrInterp = camera.base" },
        { file = CAMERA, old = "if camera and current ~= camera.written then", new = "if false then" },
        { file = CAMERA, old = "if component:IsTransitioning() then", new = "if false then" },
    },
}

H.property {
    name = "centering switches at the 30 FPS gap, and a camera Spyro outturns is let go for one frame only",
    world = "mod",
    gen = function(r) return { fps = highFps(r), start = r:float(3, 12), turn = r:float(60, 131) } end,
    check = function(w, c)
        local ctx, camera, fix = cameraCtx(w, { m_ctrDecelAngleTurnModifier = 5 })
        ctx.dt = 1 / c.fps
        ctx.pawn.yaw = c.start
        fix.switch.update(ctx)
        H.near(camera.m_ctrDecelAngleTurnModifier * c.turn * ctx.dt, 5 * c.turn / 30, 1e-6, "switch gap")
        local releases = 0
        for _ = 1, math.ceil(0.5 * c.fps) do
            ctx.pawn.yaw = ctx.pawn.yaw + c.turn * ctx.dt
            fix.switch.update(ctx)
            if camera.m_ctrDecelAngleTurnModifier > 1000 then releases = releases + 1 end
        end
        local expected = math.floor(c.turn * 0.5 / 8)
        assert(releases >= 1, "the camera stays stuck")
        assert(releases <= expected + 1, "let go " .. releases .. " times")
    end,
    breaks = {
        { file = CAMERA, old = "value = switch.base / (util.REFERENCE_FPS * dt)", new = "value = switch.base" },
        { file = CAMERA, old = "            value = STUCK_CAMERA_RELEASE\n", new = "\n" },
        { file = CAMERA, old = "            minGap = gap\n        end\n    end", new = "        end\n    end" },
    },
}

H.property {
    name = "a camera that comes back after a cutscene, or after another character's, still has the game's own speeds",
    world = "mod",
    gen = function(r)
        local steps = {}
        for i = 1, r:int(1, 6) do steps[i] = r:pick { "no pawn", "no camera", "other pawn" } end
        return { fps = highFps(r), speed = r:pick { 3.5, 5 }, steps = steps }
    end,
    check = function(w, c)
        local ctx, camera, fix = cameraCtx(w, { m_ctrInterp = c.speed, m_ctrDecelAngleTurnModifier = 5 })
        local _, otherCamera = cameraCtx(w, { m_ctrInterp = 5, m_ctrDecelAngleTurnModifier = 5 })
        local spyro = ctx.pawn
        local function pawnWith(followCamera)
            return M.object { FollowCamera = followCamera, K2_GetActorRotation = function() return { Yaw = 0 } end }
        end
        local other, none = pawnWith(otherCamera), pawnWith(nil)
        local function frame(pawn)
            ctx.pawn = pawn
            fix.centering.update(ctx)
            fix.switch.update(ctx)
        end
        ctx.dt = 1 / c.fps
        frame(spyro)
        local interp, modifier = camera.m_ctrInterp, camera.m_ctrDecelAngleTurnModifier
        for _, step in ipairs(c.steps) do
            if step == "no pawn" then
                for _, f in pairs(fix) do if f.reset then f.reset() end end
            else
                frame(step == "other pawn" and other or none)
            end
            frame(spyro)
            H.near(camera.m_ctrInterp, interp, 1e-6, "centering speed after " .. step)
            H.near(camera.m_ctrDecelAngleTurnModifier, modifier, 1e-6, "turn modifier after " .. step)
        end
        ctx.dt = 1 / 30
        frame(spyro)
        H.near(camera.m_ctrInterp, c.speed, 1e-6, "centering speed at 30 FPS")
        H.near(camera.m_ctrDecelAngleTurnModifier, 5, 1e-6, "turn modifier at 30 FPS")
    end,
    breaks = {
        { file = CAMERA, old = "function switchFix.reset()\n    gapCamera = nil", new = "function switchFix.reset()\n    interps = {}" },
        { file = CAMERA, old = "function switchFix.reset()\n    gapCamera = nil", new = "function switchFix.reset()\n    turns = {}" },
        { file = CAMERA, old = "if gapCamera ~= address then gapCamera, minGap = address, nil end", new = "if gapCamera ~= address then gapCamera, minGap, interps, turns = address, nil, {}, {} end" },
    },
}

H.property {
    name = "charge dust emits what 30 effects a second do, and every effect gets its normal time back",
    world = "mod",
    gen = function(r) return { fps = highFps(r) } end,
    check = function(w, c)
        M.mod(w)
        local fix = w.require("fixes.dust")
        local pawn = M.object { Charge_GroundEffects = M.object { CustomTimeDilation = 1 } }
        local ctx = { pawn = pawn, cmc = { MaxWalkSpeed = 268.5 } }
        local dt, emitted, effects = 1 / c.fps, 0, {}
        fix.update(ctx)
        for frame = 1, c.fps do
            w.frame(dt)
            ctx.cmc.MaxWalkSpeed = frame == 1 and 268.5 or 458.5
            fix.update(ctx)
            local effect = M.object { CustomTimeDilation = 1 }
            pawn.Charge_GroundEffects = effect
            w.callHook(pawn)
            w.callHook(pawn)
            effects[#effects + 1] = effect
            emitted = emitted + math.floor(60 * dt * effect.CustomTimeDilation * 0.5 + 1e-6)
            assert(frame > 1 or emitted == 1, "no dust on the charge's first frame")
        end
        H.near(emitted, 30, 1, "particles a side in a second")
        for _ = 1, 3 do w.frame(dt) fix.update(ctx) end
        for _, e in ipairs(effects) do assert(e.CustomTimeDilation == 1, "an effect left on a changed time scale") end
    end,
    breaks = {
        { file = "mod:fixes/dust.lua", old = "current.CustomTimeDilation = period / dt", new = "" },
        { file = "mod:fixes/dust.lua", old = "current.CustomTimeDilation = DUST_SILENT_DILATION", new = "current.CustomTimeDilation = period / dt" },
        { file = "mod:fixes/dust.lua", old = "if dust.frame < engine.frame - 1 and #dust.dilated > 0 then resetDustDilations() end", new = "" },
    },
}

-- The native guns wait a delay in whole frames, then one frame more.
local function spacing(delay, dt) return (math.ceil(delay / dt - 1e-4) + 1) * dt end

H.property {
    name = "a held blaster and Sparx's shot fire at their 30 FPS spacing, and the gun's own delay is back at 30 FPS",
    world = "mod",
    gen = function(r) return { fps = highFps(r), delay = r:pick { 0.12, 0.33, 0.5, r:float(0.05, 1) }, sparx = r:bool() } end,
    check = function(w, c)
        M.mod(w)
        local fix, pawn, delay
        if c.sparx then
            fix = w.require("fixes.sparxshot")
            local levels = { { m_cycleDelay = c.delay }, GetArrayNum = function() return 1 end }
            pawn = M.object({ SP3_Sparx = M.object { m_attack = { m_level = levels } } }, "BP_CPS3344_Sparx_C")
            delay = function() return levels[1].m_cycleDelay end
        else
            fix = w.require("fixes.sp3gun")
            local launcher = M.object { DelayTimes = M.vec(1, 2, c.delay) }
            pawn = M.object { Weapon = M.object { ChildActor = M.object { ProjLauncher = launcher } } }
            delay = function() assert(launcher.DelayTimes.X == 1) return launcher.DelayTimes.Z end
        end
        local function frames(n, dt) for _ = 1, n do w.frame(dt) fix.update { pawn = pawn, dt = dt } end end
        frames(70, 1 / c.fps)
        H.near(spacing(delay(), 1 / c.fps), spacing(c.delay, 1 / 30), 0.51 / c.fps, "seconds between shots")
        frames(70, 1 / 30)
        H.near(delay(), c.delay, 1e-9, "delay at 30 FPS")
        frames(70, 1 / c.fps)
        H.near(spacing(delay(), 1 / c.fps), spacing(c.delay, 1 / 30), 0.51 / c.fps, "seconds between shots, again")
    end,
    breaks = {
        { file = "mod:lib/util.lua", old = "return math.max(0, gap - 1.5 * dt)", new = "return math.max(0, gap - dt)" },
        { file = "mod:lib/util.lua", old = "return (math.ceil(d * util.REFERENCE_FPS - 1e-4) + 1) * util.REFERENCE_DT", new = "return d" },
        { file = "mod:fixes/sp3gun.lua", old = "        setDelay(current, current.base)", new = "" },
        { file = "mod:fixes/sparxshot.lua", old = "        restore(c, state)\n        return", new = "        return" },
    },
}

-- How far the walking camera turns in `time` s after he starts to walk across its view: the game's own steps.
local function followTurn(w, fps, time, accel, speedUp, fixed)
    local ctx, camera, fix = cameraCtx(w, { ActiveCamAcceleration = accel })
    ctx.dt = 1 / fps
    local level, turned, speed = 0, 0, 0
    for i = 1, math.floor(time * fps + 0.5) do
        ctx.vel = { X = speed, Y = 0, Z = 0 }
        if fixed then fix.follow.update(ctx) end
        speed = math.min(268, speedUp * i / fps)
        level = math.min(speed, level + camera.ActiveCamAcceleration / fps)
        turned = turned + 80 * math.max(0, math.min(1, level * 2 / 300 - 0.1)) / fps
    end
    return turned
end

H.property {
    name = "the camera turns as far as at 30 FPS when Spyro starts to walk across its view",
    world = "mod", cases = 60,
    gen = function(r) return { fps = r:int(90, 400), frames = r:int(9, 40) } end,
    check = function(w, c)
        local at30 = followTurn(w, 30, c.frames / 30, 500, 1000, false)
        H.near(followTurn(w, c.fps, c.frames / 30, 500, 1000, true), at30, 0.35, "degrees turned at " .. c.fps)
    end,
    breaks = {
        { file = CAMERA, old = "local ahead = state.base * (util.REFERENCE_DT - dt) / 2", new = "local ahead = 0" },
    },
}

H.property {
    name = "at rest the camera levels out as fast as at 30 FPS, and gets the game's own speed back there",
    world = "mod", cases = 60,
    gen = function(r) return { fps = r:int(40, 500), speed = r:float(3, 15) } end,
    check = function(w, c)
        local ctx, camera, fix = cameraCtx(w, { m_centerIdleParams = { X = c.speed, Y = 1, Z = 180 } })
        local function gapAfter(fps) -- one second; the spring starts from rest in every frame
            local x = camera.m_centerIdleParams.X / fps
            return ((1 + x) * math.exp(-x)) ^ fps
        end
        local at30 = gapAfter(30)
        ctx.dt = 1 / c.fps
        fix.level.update(ctx)
        fix.level.update(ctx)
        H.near(gapAfter(c.fps), at30, 0.002, "share of the tilt left after a second")
        ctx.dt = 1 / 30
        fix.level.update(ctx)
        H.near(camera.m_centerIdleParams.X, c.speed, 1e-6, "the game's own speed at 30 FPS")
    end,
    breaks = {
        { file = CAMERA, old = "params.X = referenceSpringSpeed(state.base, ctx.dt)", new = "params.X = state.base" },
        { file = CAMERA, old = "if state then params.X = state.base end", new = "" },
    },
}
