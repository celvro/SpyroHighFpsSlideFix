-- Usage (through `eval`, from tools/tests/game/Sp3Char.ps1): a playable character's test setup at each cap.
--   who(pawn), enterRoom(pawn, pc), standing(pawn), saveHome(pawn, pc), home(pawn, pc), ready(pawn, family), leaveRoom(pawn)

local playas = require("lib.playas")
local testroom = require("tools.testroom")

local sp3char = {}

-- State kept in the module, never in eval globals: an eval chunk's globals are gone by the next command.
local room, spot = nil, nil

local function fmt(...) return string.format(...) end

-- The playing character's family (Spyro, Sheila, SgtByrd, Bentley, Agent9, Sparx) and class.
function sp3char.who(pawn)
    local family, class = playas.current(pawn)
    return fmt("%s %s", tostring(family), tostring(class))
end

local function animState(pawn)
    local ok, s = pcall(function() return pawn.Mesh:GetAnimInstance().BaseState:ToString() end)
    return ok and s or "?"
end

-- Builds the floor in the sky over his own X/Y (the level's float32 grid), puts him on it and records home.
function sp3char.enterRoom(pawn, pc)
    if room then testroom.leave(pawn, room) end
    room = testroom.build(pawn, pc)
    return fmt("test room top %.0f, at %.0f %.0f %.0f", room.top, room.spyro.X, room.spyro.Y, room.spyro.Z)
end

-- "standing" once he walks on the floor (movement mode 1), else why not.
function sp3char.standing(pawn)
    if not room then return "no room" end
    local mode = pawn.CharacterMovement.MovementMode
    if mode == 1 and testroom.standing(pawn, room) then return "standing" end
    local l = pawn:K2_GetActorLocation()
    return fmt("not standing: mode %d z %.1f floor top %.1f", mode, l.Z, room.top)
end

-- Records where he stands, facing and camera as the start of every move.
function sp3char.saveHome(pawn, pc)
    local l, a, c = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation(), pc:GetControlRotation()
    spot = { X = l.X, Y = l.Y, Z = l.Z, yaw = a.Yaw, cp = c.Pitch, cy = c.Yaw }
    return fmt("home %.2f %.2f %.2f yaw %.1f ctrl %.1f/%.1f", l.X, l.Y, l.Z, a.Yaw, c.Pitch, c.Yaw)
end

-- Back home at rest: position, facing, zero velocity, the camera behind him, then the control rotation
-- (without the camera, W points elsewhere at each cap).
function sp3char.home(pawn, pc)
    if not spot then return "no home" end
    pawn:K2_TeleportTo({ X = spot.X, Y = spot.Y, Z = spot.Z + 2 }, { Pitch = 0, Yaw = spot.yaw, Roll = 0 })
    pawn.CharacterMovement.Velocity = { X = 0, Y = 0, Z = 0 }
    pcall(function() pawn.FollowCamera:ResetBehind(true) end)
    pc:SetControlRotation({ Pitch = spot.cp, Yaw = spot.cy, Roll = 0 })
    return "home"
end

-- "ready" when `family` plays and is free to move; free look (F and LeftControl toggle it) or a hand-over back
-- to Spyro spoils every later move, so a caller stops or leaves free look on anything else.
function sp3char.ready(pawn, family)
    local current = playas.current(pawn)
    if family and family ~= "" and current ~= family then return fmt("not %s: %s", family, tostring(current)) end
    local s = animState(pawn)
    if s:find("FreeLook", 1, true) then return "free look" end
    return fmt("ready %s", s)
end

function sp3char.leaveRoom(pawn)
    if room then testroom.leave(pawn, room) end
    room, spot = nil, nil
    return "left the test room"
end

return sp3char
