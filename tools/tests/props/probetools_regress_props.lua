-- tools/regress.lua: docs/regressions.md, "Probe entries".
local H = require("harness")

local function object(fields)
    local o = fields or {}
    function o:IsValid() return true end
    function o:GetFName() local n = o.fname return { ToString = function() return n end } end
    return o
end

-- The laser measure against a clubber that already carries `before` laser hits and takes one every `every` frames.
local function laserTime(w, c)
    local measure
    w.stubs["lib.cmd"] = { register = function(name, fn) if name == "regress" then measure = fn end end }
    w.stubs["lib.log"] = setmetatable({}, { __call = function() end })
    w.stubs["lib.util"] = { clearHit = function(t) return t end }
    local target = object { fname = "BP_CES3354_ClubberRhynocMoby98", LaserDamage = c.before }
    function target:K2_GetActorLocation() return { X = 0, Y = 0, Z = 0 } end
    function target:GetActorTickInterval() return 0 end
    local aim = object {}
    function aim:K2_SetActorLocation() end
    local laser = object { fname = "BP_LS321_RoofLaser0", AimPoint = aim, LaserActive = false }
    function laser:GetActorTickInterval() return 0 end
    w.env.FindAllOf = function(class) return class:find("RoofLaser") and { laser } or { target } end
    w.require("tools.regress")
    local pawn = object {}
    function pawn:K2_TeleportTo() end
    function pawn:K2_GetActorRotation() return {} end
    local _, _, poll = measure({ pawn = pawn }, { "laser" })
    local dt, frame = 1 / c.fps, 0
    while true do
        frame = frame + 1
        if laser.LaserActive and frame % c.every == 0 then target.LaserDamage = target.LaserDamage + 1 end
        local status, text = poll({ r = { dt = dt } })
        if status then return status, tonumber(text:match("value=([%d.]+)")), text end
        assert(frame < 100000, "the measure never ended")
    end
end

H.property {
    name = "the laser measure times ten hits from wherever the target's count starts",
    world = "probe", cases = 30,
    gen = function(r) local fps = r:pick { 30, 60, 120, 320 } return { fps = fps, every = math.max(1, math.floor(fps / 30)), before = r:pick { 0, 0, 3, 10, 25 } } end,
    check = function(w, c)
        local status, value, text = laserTime(w, c)
        assert(status == "done", text)
        H.near(value, 9 * c.every / c.fps, 1 / c.fps + 1e-9, "seconds")
    end,
    breaks = { { file = "probe:tools/regress.lua", old = "if st.first and damage - st.startDamage >= hits then", new = "if st.first and damage >= hits then" } },
}
