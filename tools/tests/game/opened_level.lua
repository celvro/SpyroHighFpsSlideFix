-- For opened_level.ps1: opens things in Colossus and samples them against a take's time, as global OPENED.
local levelstate = require("lib.levelstate")
local PILLAR, WHIRL, TRIGGER, GHOST = "SM_LS204_HeadPillar_Blueprint", "BP_Whirlwind_990", "204_WhirlwindTrigger_257",
    "BP_CNS2016_EvilSpirit_506"
local o = OPENED or { hold = levelstate.hold, sampleRecord = levelstate.sampleRecord }
OPENED = o

function o.find()
    o.actors = {}
    for _, a in ipairs(FindAllOf("Actor") or {}) do
        pcall(function()
            local n = a:GetFName():ToString()
            if (n == PILLAR or n == WHIRL or n == TRIGGER or n == GHOST) and a:IsValid() then o.actors[n] = a end
        end)
    end
end

local function get(name) local a = o.actors[name] return a and a:IsValid() and a or nil end

function o.sample(t)
    local p, w, g = get(PILLAR), get(WHIRL), get(GHOST)
    local z = p and string.format("%.1f", p:K2_GetActorLocation().Z) or "gone"
    local playing = p and tostring(p.Timeline_0:IsPlaying()) or "gone"
    local inactive = w and tostring(w.Inactive) or "gone"
    local particles = w and tostring(w.ParticleSystem:IsActive()) or "gone"
    local orbit, hidden = g and tostring(g.Orbit) or "gone", g and tostring(g.bHidden) or "gone"
    return string.format("%.4f,%s,%s,%s,%s,%s,%s", t, z, playing, inactive, particles, orbit, hidden)
end

local function wrap(name)
    levelstate[name] = function(x, t, ...)
        local r = o[name](x, t, ...)
        if o.file then
            if not o.found then o.find() o.found = true end
            local ok, line = pcall(o.sample, t)
            o.file:write(ok and line or ("error " .. tostring(line)), "\n")
        end
        return r
    end
end
wrap("hold")
wrap("sampleRecord")

function o.open(path)
    o.file, o.found = assert(io.open(path, "w")), false
    o.file:write("t,z,playing,inactive,particles,orbit,hidden\n")
    return "sampling to " .. path
end
function o.close() if o.file then o.file:close() o.file = nil end return "closed" end

function o.startPillar() o.find() get(PILLAR):MissionAlert(get(PILLAR), 0) return "alerted" end
function o.place(name)
    o.find()
    local a = get(name == "trigger" and TRIGGER or GHOST)
    if name == "ghost" then a = a.TriggerVolume end
    local l = a:K2_GetActorLocation()
    return string.format("%.1f %.1f %.1f", l.X, l.Y, l.Z)
end
-- Beside the pillar, or near the Professor, out of reach of his dialogue, with the ghost and the whirlwind in view; places from the level's origin.
local STANDS = { pillar = { 960, 1450, 330, 157 }, whirlwind = { 1800, 1260, 915, 41 } }
function o.stand(name, pawn)
    local s, _, origin = STANDS[name], require("lib.levels").current(pawn)
    local turn = { Pitch = 0, Yaw = s[4], Roll = 0 }
    pawn:K2_TeleportTo({ X = s[1] + origin.X, Y = s[2] + origin.Y, Z = s[3] }, turn)
    pawn.Controller:SetControlRotation(turn)
    pawn.FollowCamera:SetCameraPitchYaw(-5, s[4]) -- the control rotation alone does not turn it
    return name
end
return "loaded"
