-- Spyro as a state another game can take over, and putting him into it: docs/findings/mirror-sync.md.
local invuln = require("lib.invuln")
local util = require("lib.util")

local spyroplace = { landing = true } -- false: the mode is only copied, for the game test's control round

local JUMPING = "Character.MoveState.Jumping" -- also every fall: walking off a ledge starts the jump ability
local SWIMMING = "Character.MoveState.Swimming"
local SWIM_CANCEL = "Character.Event.Swim.Cancel"
local SKATING = "Character.MoveState.Skateboarding"
local WALKING, NAV_WALKING, FALLING, CUSTOM = 1, 2, 3, 6
local SKATEBOARD = 4 -- EPhasmidCustomMovementMode
local SKATE_VOLUME = "BP_SkateboardTriggerVolume_C"
local ASK_EVERY = 0.3 -- seconds between two tries to start skating: looking for the volumes is slow
local LAND_DROP = 8 -- units he falls in the frame that lands him; a walker floats about 2 above the floor

local tags = {}
local function tag(name)
    tags[name] = tags[name] or { TagName = FName(name) }
    return tags[name]
end
local function has(pawn, name)
    local ok, v = pcall(function() return pawn.AbilitySystem:HasMatchingGameplayTag(tag(name)) end)
    if ok then return v == true and 1 or 0 end
end
local function send(pawn, name)
    local library = StaticFindObject("/Script/GameplayAbilities.Default__AbilitySystemBlueprintLibrary")
    library:SendGameplayEventToActor(pawn, tag(name), { EventTag = tag(name), EventMagnitude = 0 })
end
-- The mode alone moves him without the board, its camera and its jump: those are the skateboard ability's.
local asked = -ASK_EVERY
local function startSkating(pawn)
    if os.clock() - asked < ASK_EVERY then return end
    asked = os.clock()
    local at, nearest, least = pawn:K2_GetActorLocation(), nil, math.huge
    for _, volume in ipairs(FindAllOf(SKATE_VOLUME) or {}) do
        pcall(function()
            if not volume:IsValid() or volume:GetFName():ToString():find("^Default__") then return end
            local v = volume:K2_GetActorLocation()
            local far = (v.X - at.X) ^ 2 + (v.Y - at.Y) ^ 2 + (v.Z - at.Z) ^ 2
            if far < least then nearest, least = volume, far end
        end)
    end
    -- The volume also gives him the level's board and speeds.
    if nearest then pcall(function() nearest:ForceEnterTrigger(pawn) end)
    else pcall(function() pawn:IDoSkateboard(false) end) end
end
-- What the game calls when the board's state machine ends: it ends the ability.
local function stopSkating(pawn) pcall(function() pawn:OnSetSkateboardState(FName("None")) end) end

-- Spyro 3's other characters keep their own facing, in radians and not reflected, and turn the actor to it each tick.
local SP3_CLASS = "/Script/Falcon.SP3_CharacterComponent"
local SP3_FACING = { SyncYawTarget = 0xEB0, SyncYawError = 0xEB4, SyncYawRate = 0xEB8, SyncYawNow = 0xEBC }
local OWN_FACING = 5 -- degrees the actor may be off its own facing: beyond it, the offsets or something else decide
local declared = false
local function turnSp3(pawn, yaw)
    local sp3 = pawn.SP3_Character
    if not (sp3 and sp3:IsValid()) then return end
    if not declared then
        for name, offset in pairs(SP3_FACING) do
            RegisterCustomProperty({ Name = name, Type = PropertyTypes.FloatProperty, BelongsToClass = SP3_CLASS, OffsetInternal = offset })
        end
        declared = true
    end
    if not (math.abs(util.angleDiff(math.deg(sp3.SyncYawNow), pawn:K2_GetActorRotation().Yaw)) <= OWN_FACING) then return end
    local facing = math.rad(yaw)
    sp3.SyncYawTarget, sp3.SyncYawNow, sp3.SyncYawError, sp3.SyncYawRate = facing, facing, 0, 0
end

local function walks(mode) return mode == WALKING or mode == NAV_WALKING end

-- Positions relative to the level's origin.
function spyroplace.read(pawn, pc, cmc, origin)
    local loc, rot, vel, ctrl = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation(), cmc.Velocity, pc:GetControlRotation()
    local spyro = { x = loc.X - origin.x, y = loc.Y - origin.y, z = loc.Z - origin.z, pitch = rot.Pitch, yaw = rot.Yaw, roll = rot.Roll,
                    vx = vel.X, vy = vel.Y, vz = vel.Z, mode = cmc.MovementMode, custom = cmc.CustomMovementMode,
                    ctrlPitch = ctrl.Pitch, ctrlYaw = ctrl.Yaw, jumping = has(pawn, JUMPING), swimming = has(pawn, SWIMMING),
                    skating = has(pawn, SKATING) }
    pcall(function() spyro.camYaw = pawn.FollowCamera:GetCameraYaw() end)
    spyro.health, spyro.healthMax = invuln.health(pawn)
    return spyro
end

-- Puts Spyro where `s` (spyroplace.read's) has him. dt: the frame's, for the landing.
function spyroplace.place(pawn, pc, cmc, s, origin, dt)
    if not s.x then return end
    local grounded = spyroplace.landing and walks(s.mode) and s.jumping ~= 1
    if spyroplace.landing and s.swimming == 0 and has(pawn, SWIMMING) == 1 then send(pawn, SWIM_CANCEL) end
    pcall(turnSp3, pawn, s.yaw or 0) -- before the actor turns: it is checked against the actor's facing
    pawn:K2_SetActorLocationAndRotation({ X = s.x + origin.x, Y = s.y + origin.y, Z = s.z + origin.z },
        { Pitch = s.pitch or 0, Yaw = s.yaw or 0, Roll = s.roll or 0 }, false, {}, true)
    -- After the move: it can put him into a skateboard volume, which starts him by itself.
    local skates = s.mode == CUSTOM and s.custom == SKATEBOARD
    if skates ~= (has(pawn, SKATING) == 1) then (skates and startSkating or stopSkating)(pawn) end
    local vz = s.vz or 0
    if grounded and (not walks(cmc.MovementMode) or has(pawn, JUMPING) == 1) then
        -- Only a touchdown ends a jump or fall: set to walking, he would stand there falling for good.
        if cmc.MovementMode ~= FALLING then cmc:SetMovementMode(FALLING, 0) end
        vz = -LAND_DROP / math.max(dt or 0, 0.001)
    elseif s.mode and (cmc.MovementMode ~= s.mode or cmc.CustomMovementMode ~= (s.custom or 0)) then
        cmc:SetMovementMode(math.floor(s.mode), math.floor(s.custom or 0))
    end
    cmc.Velocity = { X = s.vx or 0, Y = s.vy or 0, Z = vz }
    pcall(function() pc:SetControlRotation({ Pitch = s.ctrlPitch or 0, Yaw = s.ctrlYaw or 0, Roll = 0 }) end)
    -- Not SetCameraPitchYaw: it tilts the camera some 10 degrees off what it is asked for. The tilt levels by itself.
    if s.camYaw then pcall(function() pawn.FollowCamera:SetCameraYaw(s.camYaw) end) end
end

return spyroplace
