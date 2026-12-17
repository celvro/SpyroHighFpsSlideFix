-- Heals an anim Blueprint Speed that became NaN or infinite (docs/findings/gem-thief-anim.md).

local config = require("config")
local log = require("lib.log")

local PHASMID_CHARACTER = "/Script/Phasmid.PhasmidCharacter" -- every NPC and enemy derives from this
local CHECK_INTERVAL = 0.25  -- seconds between checks of one character
local CHECKS_PER_FRAME = 2   -- characters read per frame, round robin
local GRACE = 1              -- seconds before a newly constructed character is read
local MAX_LOGS = 3           -- heals logged per session, and as many failed reads; the rest are silent

local fix = {
    name = "NaN animation speed fix",
    enabled = config.FIX_NAN_ANIM_SPEED,
}

-- skip: the anim Blueprint has no Speed, or reading it failed.
local entries = {}
local order = {}
local cursor = 1
local pending = {}
local time = 0        -- seconds, accumulated from the tick's dt. Level fixes run before main reads dt,
local healed, failed = 0, 0

-- A NaN compares false against everything, so every test goes through this.
local function isFinite(v)
    return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function animInstance(actor)
    local mesh = actor.Mesh
    if not mesh or not mesh:IsValid() then return nil end
    local instance = mesh:GetAnimInstance()
    if not instance or not instance:IsValid() then return nil end
    return instance
end

-- Only queued: the engine is still building the actor.
local function onNewCharacter(object)
    pending[#pending + 1] = object
end

local function resolve()
    for i = #pending, 1, -1 do
        local actor = pending[i]
        pending[i] = nil
        if actor:IsValid() then
            local address = actor:GetAddress()
            -- A new character can get a freed one's address: start its entry over.
            if not entries[address] then order[#order + 1] = address end
            entries[address] = { actor = actor, nextCheck = time + GRACE }
        end
    end
end

-- Reads one character's anim Blueprint Speed and, if it has gone non-finite, writes its real speed back.
local function check(e)
    local actor = e.actor
    -- Asked for every time: a kept one can be freed and its address reused, which IsValid can't see.
    local instance = animInstance(actor)
    if not instance then return end
    local speed = instance.Speed
    if speed == nil then
        e.skip = true -- this Blueprint has no Speed; never worth reading again
        return
    end
    if isFinite(speed) then return end

    local cmc = actor.CharacterMovement
    if not cmc or not cmc:IsValid() then return end
    local v = cmc.Velocity
    local real = math.sqrt(v.X * v.X + v.Y * v.Y)
    if not isFinite(real) then return end -- the velocity is NaN too on the frame it lands; next time
    instance.Speed = real
    healed = healed + 1
    -- Rate limited in case a write ever fails to stick: this would otherwise log every CHECK_INTERVAL.
    if healed <= MAX_LOGS then
        log("%s: healed %s (animation speed was not a number)", fix.name,
            actor:GetClass():GetFName():ToString())
    end
end

function fix.update(ctx)
    time = time + (ctx.dt or 0)
    resolve()
    local checked, steps = 0, 0
    while checked < CHECKS_PER_FRAME and steps < #order do
        steps = steps + 1
        if cursor > #order then cursor = 1 end
        local address = order[cursor]
        local e = entries[address]
        if not e or not e.actor:IsValid() then
            entries[address] = nil
            table.remove(order, cursor)
        elseif e.skip then
            cursor = cursor + 1
        else
            cursor = cursor + 1
            if time >= e.nextCheck then
                e.nextCheck = time + CHECK_INTERVAL
                checked = checked + 1
                local ok, err = pcall(check, e)
                if not ok then -- only this character is dropped, not the fix
                    e.skip = true
                    failed = failed + 1
                    if failed <= MAX_LOGS then log("%s: skipped a character: %s", fix.name, tostring(err)) end
                end
            end
        end
    end
end

function fix.disable()
    entries, order, pending, cursor = {}, {}, {}, 1
end

if fix.enabled then
    NotifyOnNewObject(PHASMID_CHARACTER, onNewCharacter)
end

return fix
