-- Bentley's, Agent 9's and Sheila's held-jump boost, moved to the times and sizes it has at 30 FPS
-- (docs/findings/char-bentley.md).
local config = require("config")
local util = require("lib.util")
local log = require("lib.log")

local fix = { name = "sub-character held jump fix", enabled = config.FIX_SUBCHAR_HELD_JUMP }

local REF_FPS = util.REFERENCE_FPS
local EPS = 1e-4
local MIN_DZ = 0.01       -- smallest height correction worth a swept move
local BOOST_TOLERANCE = 0.3 -- of the native per-frame boost: a frame within this of gravity alone had no boost

local pawnAddress = nil
local params = nil -- { hold, x, y, heightMin } for an eligible pawn, else false
local lastMode = nil
local lastVz = nil
local j = nil        -- the jump being tracked
local VELOCITY = { X = 0, Y = 0, Z = 0 }
local SPOT = { X = 0, Y = 0, Z = 0 }
local HIT = {}
local JUMP_AXIS = "SP3_Char_FaceD" -- the sub-characters' jump button
local DEFAULT_JUMP_KEYS = { "SpaceBar", "Gamepad_FaceButton_Bottom" }
local jumpKeys = nil -- FKey tables for the keys mapped to JUMP_AXIS, read once per pawn
local buttonReadable = true -- false once reading the keys failed: then only the native boost tells a release

-- The pawn's native jump parameters, or false when it has no enabled Jump ability with a hold boost.
local function readParams(pawn)
    local ok, p = pcall(function()
        local sp3 = pawn.SP3_Character
        if not (sp3 and sp3:IsValid()) then return false end
        local enabled = false
        local abils = sp3.m_abilSet.m_abils
        for i = 1, #abils do
            local a = abils[i]
            if a.Name:ToString() == "Jump" then enabled = a.Enabled == true break end
        end
        if not enabled then return false end
        local mj = sp3.m_jump
        local hold, x, y = mj.m_holdForce, mj.m_holdRange.X, mj.m_holdRange.Y
        if type(hold) ~= "number" or hold <= 0 or not (y > x and x > 0) then return false end
        return { hold = hold, x = x, y = y, heightMin = mj.m_heightMin }
    end)
    return ok and p or false
end

local function checkPawn(pawn)
    local address = pawn:GetAddress()
    if address ~= pawnAddress then
        pawnAddress = address
        params = readParams(pawn)
        buttonReadable, jumpKeys = true, nil
        lastMode, lastVz, j = nil, nil, nil
    end
    return params
end

local function setVz(cmc, vel, vz)
    VELOCITY.X, VELOCITY.Y, VELOCITY.Z = vel.X, vel.Y, vz
    cmc.Velocity = VELOCITY
end

local function applyHeight(pawn)
    local dz = j.dz
    if math.abs(dz) < MIN_DZ then return end
    j.dz = 0
    local at = pawn:K2_GetActorLocation()
    SPOT.X, SPOT.Y, SPOT.Z = at.X, at.Y, at.Z + dz
    pawn:K2_SetActorLocation(SPOT, true, util.clearHit(HIT), false)
end

local function finish(pawn)
    if j and j.dz ~= 0 then applyHeight(pawn) end
    j = nil
end

local function readJumpKeys(pc)
    local keys = {}
    pcall(function()
        pc.PlayerInput.AxisMappings:ForEach(function(_, element)
            local m = element:get()
            if m.AxisName:ToString() == JUMP_AXIS and m.Scale > 0 then
                keys[#keys + 1] = { KeyName = FName(m.Key.KeyName:ToString()) }
            end
        end)
    end)
    local names = {}
    for i = 1, #keys do names[i] = keys[i].KeyName:ToString() end
    local from = "PlayerInput"
    if #keys == 0 then
        from = "defaults"
        for _, name in ipairs(DEFAULT_JUMP_KEYS) do keys[#keys + 1] = { KeyName = FName(name) } names[#names + 1] = name end
    end
    log("%s: jump keys from %s: %s", fix.name, from, table.concat(names, ", "))
    return keys
end

-- The controller's key state: the pawn's GetInputAxisValue reads 0 for these characters.
local function buttonDown(pc)
    if not buttonReadable then return nil end
    local ok, down = pcall(function()
        jumpKeys = jumpKeys or readJumpKeys(pc)
        for i = 1, #jumpKeys do
            if pc:IsInputKeyDown(jumpKeys[i]) then return true end
        end
        return false
    end)
    if ok then return down end
    buttonReadable = false
    return nil
end

-- Is the button known to be held at time t (since the launch frame's start)? true, false, or nil (not known yet).
local function heldAt(t)
    if j.button and j.letGo then return false end -- the button itself, read at or within a frame after t
    if j.releasedAt then return j.releasedAt > t + EPS end
    -- Only a jump that the native boost serves gets kicks, so a double jump gets none.
    if j.button then
        if j.boosting or j.completed then return true end
        return nil
    end
    if j.completed then return true end
    if j.lastBoostStart and j.lastBoostStart >= t - j.lastDt - EPS then return true end
    return nil
end

-- keysSeen: a mapped key was down at the launch; otherwise only the native boost tells a release.
local function startJump(p, dt, vz, keysSeen)
    local first = math.ceil(p.x * REF_FPS - EPS) + 1
    local count = math.ceil((p.y - p.x) * REF_FPS - EPS)
    j = {
        e = dt, lastDt = dt, gSum = 0, gTime = 0, g = nil, dz = 0,
        nextKick = first, lastKick = first + count - 1,
        boosting = false, lastBoostStart = nil, releasedAt = nil, completed = false,
        keysSeen = keysSeen,
    }
    lastVz = vz
end

function fix.update(ctx)
    local pawn, cmc, dt, mode, vel = ctx.pawn, ctx.cmc, ctx.dt, ctx.mode, ctx.vel
    local p = checkPawn(pawn)
    if not p then return end
    local vz = vel.Z
    local prevMode, prevVz = lastMode, lastVz
    lastMode, lastVz = mode, vz
    if not util.aboveReferenceFps(dt) or mode ~= util.MOVE_FALLING then
        if j then finish(pawn) end
        return
    end

    if not j then
        -- a launch: leaving the ground (or a late jump while already falling) at about sqrt(2 g heightMin)
        local g0 = -cmc:GetGravityZ()
        local v0 = math.sqrt(2 * math.max(g0, 1) * (p.heightMin or 0))
        local fromGround = prevMode ~= nil and prevMode ~= util.MOVE_FALLING and vz > 0.5 * v0
        local late = prevMode == util.MOVE_FALLING and prevVz ~= nil and vz - prevVz > 0.5 * v0
        if v0 > 1 and (fromGround or late) and vz < 1.3 * v0 then startJump(p, dt, vz, buttonDown(ctx.pc) == true) end
        return
    end

    j.e = j.e + dt
    j.lastDt = dt
    local down = nil
    if j.keysSeen then down = buttonDown(ctx.pc) end
    if down ~= nil then
        j.button = true
        if not down then j.letGo = true end -- once let go, the boost is over (as the native one is)
    end
    local frameStart = j.e - dt
    local newVz = vz
    if frameStart < p.x - EPS then
        -- before the window: gravity alone
        j.gSum = j.gSum + (prevVz - vz)
        j.gTime = j.gTime + dt
        j.g = j.gSum / j.gTime
    else
        local g = j.g or -cmc:GetGravityZ()
        local extra = vz - (prevVz - g * dt)
        local perFrame = 3 * p.hold * dt / (p.y - p.x)
        local tol = BOOST_TOLERANCE * perFrame
        if extra > tol then
            if j.completed or j.releasedAt or extra > 3 * p.hold + tol then finish(pawn) return end -- not the hold boost
            newVz = vz - extra
            j.dz = j.dz - extra * dt
            if not j.boosting then j.firstBoostStart = frameStart end
            j.boosting = true
            j.lastBoostStart = frameStart
        elseif extra < -tol then
            finish(pawn) -- something stopped him (a ceiling)
            return
        elseif not (j.releasedAt or j.completed) then
            if j.boosting then
                -- the native window runs (holdRange.Y - holdRange.X) from its first boost frame, rounded up to frames
                -- On uneven frames it can end one early; a button still down is no release.
                local held = j.button and not j.letGo
                if not held and frameStart < j.firstBoostStart + (p.y - p.x) - EPS then j.releasedAt = frameStart else j.completed = true end
            elseif frameStart >= p.x + 2 * dt - EPS then
                j.releasedAt = p.x -- let go before the boost began (a tap)
            end
        end
    end

    -- the 30 FPS kicks that are due, once it is known whether the button was held at their time
    while j.nextKick <= j.lastKick do
        local t = j.nextKick / REF_FPS
        if t > j.e + EPS then break end
        local held = heldAt(t)
        if held == nil then break end
        if not held then j.nextKick = j.lastKick + 1 break end
        newVz = newVz + p.hold
        j.dz = j.dz + p.hold * (j.e - t)
        j.nextKick = j.nextKick + 1
    end

    if newVz ~= vz then
        setVz(cmc, vel, newVz)
        lastVz = newVz
    end
    applyHeight(pawn)
    if j.nextKick > j.lastKick and (j.completed or j.releasedAt) then finish(pawn) end
end

function fix.reset()
    pawnAddress, params, lastMode, lastVz, j = nil, nil, nil, nil, nil
end

return fix
