-- Stand-ins for the parts of UE 4.19 and UE4SS that the fixes touch.
local H = require("harness")
local M = {}

M.FAR = 300000 -- where levels sit: float32 positions are 1/32 unit apart
M.SPYRO = { MaxWalkSpeed = 268.5, MaxAcceleration = 1000, BrakingDecelerationWalking = 100 }
M.SHEILA = { MaxWalkSpeed = 315, MaxAcceleration = 650, BrakingDecelerationWalking = 150 }
M.TUB = { MaxWalkSpeed = 100, MaxAcceleration = 2048, BrakingDecelerationWalking = 2048 }

function M.vec(x, y, z) return { X = x or 0, Y = y or 0, Z = z or 0 } end

local addresses = 1000
function M.object(fields, class)
    addresses = addresses + 1
    local o, address = fields or {}, addresses
    o.valid = true
    o.name = class or "Object"
    function o:IsValid() return self.valid end
    function o:GetAddress() return address end
    function o:GetFName() return { ToString = function() return o.name end } end
    function o:GetClass()
        return { GetAddress = function() return class end, GetFName = function() return { ToString = function() return class end } end }
    end
    return o
end

-- The mod with its engine reached through stand-ins. w.dt is the frame's length, w.engine the mod's lib.engine.
function M.mod(w, switches)
    w.dt, w.time, w.logs, w.hooks, w.created = 1 / 320, 0, {}, {}, {}
    local statics = M.object {}
    function statics:GetWorldDeltaSeconds(context) return context and context.worldDelta or w.dt end
    function statics:GetTimeSeconds() return w.time end
    w.statics = statics
    w.stubs.UEHelpers = { GetGameplayStatics = function() return statics end,
        GetPlayerController = function() return w.pc or M.object {} end }
    w.env.print = function(text) w.logs[#w.logs + 1] = text end
    w.env.NotifyOnNewObject = function(class, callback) w.created[class] = callback end
    w.env.RegisterHook = function(path, pre) w.hooks[path] = pre end
    w.env.StaticFindObject = function(path) return M.object({ path = path }, path) end
    local config = w.require("config")
    for k, v in pairs(switches or {}) do config[k] = v end
    w.engine = w.require("lib.engine")
    function w.frame(dt)
        w.dt = dt or w.dt
        w.time = w.time + w.dt
        w.engine.frame = w.engine.frame + 1
        w.engine.dt = w.dt
    end
    -- Calls the only hook a fix registered, with self and its parameters.
    function w.callHook(self, ...)
        local _, callback = next(w.hooks)
        local function param(v) return { get = function() return v end } end
        local args = { ... }
        for i = 1, #args do args[i] = param(args[i]) end
        callback(param(self), table.unpack(args))
    end
    return w
end

-- A walking character whose moves land on the float32 lattice, with Velocity reset to the rounded move (PhysWalking).
-- body.accel is its input, cmc.RequestedVelocity a request (left over once body.idle is set).
function M.walker(w, params, origin, class)
    local movement = w.require("lib.movement")
    local cmc = M.object {
        MinAnalogWalkSpeed = 0, GroundFriction = 8, BrakingFrictionFactor = 2, bUseSeparateBrakingFriction = false,
        BrakingFriction = 0, WalkableFloorZ = 0.819, MovementMode = 1, Velocity = M.vec(), RequestedVelocity = M.vec(),
        bRequestedMoveUseAcceleration = true, bRequestedMoveWithMaxSpeed = false, GravityScale = 1,
    }
    for k, v in pairs(params) do cmc[k] = v end
    local body = M.object({ CharacterMovement = cmc, CustomTimeDilation = 1, pos = M.vec(origin, origin, 0), accel = M.vec(),
        rootMotion = false }, class)
    cmc.Acceleration = body.accel
    function cmc:GetCurrentAcceleration() return body.accel end
    function cmc:IsComponentTickEnabled() return true end
    function body:IsPlayingRootMotion() return self.rootMotion end
    function body:K2_GetActorLocation() return M.vec(self.pos.X, self.pos.Y, self.pos.Z) end
    body.K2_AddActorWorldOffset = M.mover(function(self, o)
        if self.blocks and self.blocks(self, o.X, o.Y) then return end
        self.pos = M.vec(H.f32(self.pos.X + o.X), H.f32(self.pos.Y + o.Y), self.pos.Z)
    end)
    function body:step(dt)
        dt = dt * self.CustomTimeDilation
        local v, r = cmc.Velocity, cmc.RequestedVelocity
        local vx, vy
        if (r.X ~= 0 or r.Y ~= 0) and not body.idle then vx, vy = movement.calcRequestedWalkingVelocity(cmc, v.X, v.Y, r, dt) end
        if not vx then vx, vy = movement.calcWalkingVelocity(cmc, v.X, v.Y, self.accel.X, self.accel.Y, dt) end
        local x, y = H.f32(self.pos.X + vx * dt), H.f32(self.pos.Y + vy * dt)
        if self.blocks and self.blocks(self, vx * dt, vy * dt) then x, y = self.pos.X, self.pos.Y end
        cmc.Velocity = M.vec((x - self.pos.X) / dt, (y - self.pos.Y) / dt, 0)
        self.pos = M.vec(x, y, self.pos.Z)
    end
    return body, cmc
end

-- A K2_Set*/K2_Add* function: the fix must hand it an empty sweep result, which comes back filled.
function M.mover(apply)
    return function(self, value, sweep, hit)
        assert(next(hit) == nil, "the sweep's out-param was not emptied")
        hit.Actor, hit.Time = "weak pointer", 1
        apply(self, value, sweep)
    end
end

function M.speed(cmc) return math.sqrt(cmc.Velocity.X ^ 2 + cmc.Velocity.Y ^ 2) end

return M
