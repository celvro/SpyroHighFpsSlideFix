-- Camera, pause and real-glide helpers for gallery captures (docs/nexus-page/README.md). In a step: Lua "return dofile('<checkout>/tools/nexus/gallery-rig.lua')"
-- Leaves a GAL global; restart the game afterwards.
local U = require("UEHelpers"); local rk = require("lib.realkeys")
local G = rawget(_G, "GAL") or {}; rawset(_G, "GAL", G)
local GS = U.GetGameplayStatics()
local function pc() return require("lib.controller").get() end
function G.cam(x, y, z, pitch, yaw, fov)
  local p = pc(); local w = p:GetWorld()
  if not (G.camera and G.camera:IsValid()) then
    G.camera = w:SpawnActor(StaticFindObject("/Script/Engine.CameraActor"), {X=x,Y=y,Z=z}, {Pitch=pitch,Yaw=yaw,Roll=0})
  end
  G.camera:K2_TeleportTo({X=x,Y=y,Z=z}, {Pitch=pitch,Yaw=yaw,Roll=0})
  G.camera.CameraComponent.bConstrainAspectRatio = false
  G.camera.CameraComponent:SetFieldOfView(fov or 50)
  p:SetViewTargetWithBlend(G.camera, 0, 0, 0, false)
  return G.camera:K2_GetActorLocation()
end
function G.uncam() local p = pc(); p:SetViewTargetWithBlend(p.Pawn, 0, 0, 0, false) end
function G.pause(on) return GS:SetGamePaused(pc(), on) end
function G.put(x, y, z, yaw) local p = pc(); p.Pawn:K2_TeleportTo({X=x,Y=y,Z=z}, {Pitch=0,Yaw=yaw,Roll=0}); p.Pawn.CharacterMovement.Velocity = {X=0,Y=0,Z=0}; p:SetControlRotation({Pitch=-9,Yaw=yaw,Roll=0}) end
function G.hide(on) pc().Pawn:SetActorHiddenInGame(on) end
-- one run and release: hold W, then pause at each time after release (stops[i], seconds) until G.go()
local function tick()
  local r = G.run; if not r then return end
  local p = pc(); local pawn = p.Pawn; local t = GS:GetTimeSeconds(pawn)
  if t == r.last then return end
  p:SetControlRotation({Pitch=-9,Yaw=r.yaw or -90,Roll=0})
  local dt = r.last and t - r.last or 0; r.last = t; r.frames = (r.frames or 0) + 1
  r.t0 = r.t0 or t
  local l = pawn:K2_GetActorLocation(); local v = pawn.CharacterMovement.Velocity
  if r.phase == "hold" then
    if not r.down then rk.down((r.key or 0x44)); r.down = true end
    if t - r.t0 >= r.hold then rk.up((r.key or 0x44)); r.phase = "slide"; r.rel = t; r.i = 1; r.log = {}; r.f0 = r.frames end
  elseif r.phase == "slide" then
    local s = t - r.rel
    if s >= (r.stops[r.i] or 1e9) then
      r.log[#r.log+1] = string.format("%.3f,%.2f,%.2f,%.2f,%.1f,fps=%.0f", s, l.X, l.Y, l.Z, (v.X^2+v.Y^2)^0.5, (r.frames-r.f0)/math.max(s,1e-3))
      r.i = r.i + 1; G.pause(true); r.phase = "shot"
      if r.i > #r.stops then r.final = true end
    end
  end
end
function G.start(hold, stops, key) G.run = { phase = "hold", hold = hold, stops = stops, key = key } return "go" end
function G.go() local r = G.run; if r.final then G.run = nil else r.phase = "slide" end G.pause(false) end
function G.status() local r = G.run; return r and (r.phase .. " " .. tostring(r.i) .. " | " .. table.concat(r.log or {}, " | ")) or "none" end
G.tick = tick
if not G.loop then G.loop = true; LoopInGameThreadAfterFrames(1, function() local ok, e = pcall(function() G.tick() end) if not ok then G.err = tostring(e) end end) end
rk.start()
-- a real glide: W held, jump, jump again at the top; the camera keeps an offset from Spyro; pauses after opts.at seconds of gliding
function G.glide(o) G.fl = o; o.phase = "run"; o.t0 = nil; pc().Pawn.CharacterMovement:SetMovementMode(1, 0); G.put(o.x, o.y, o.z, o.yaw); return "glide" end
local function follow(o, l)
  local a = math.rad(o.yaw + o.side)
  local x, y, z = l.X + o.dist * math.cos(a), l.Y + o.dist * math.sin(a), l.Z + o.up
  G.cam(x, y, z, o.pitch, o.yaw + o.side + 180 + (o.turn or 0), o.fov)
end
local base = G.tick
G.tick = function()
  base()
  local o = G.fl; if not o or o.phase == "shot" then return end
  local p = pc(); local pawn = p.Pawn; local t = GS:GetTimeSeconds(pawn); o.t0 = o.t0 or t; local s = t - o.t0
  p:SetControlRotation({Pitch=-9, Yaw=o.yaw, Roll=0})
  if o.phase == "run" and s > 0.4 then rk.down(0x57); o.phase = "jump"; o.t1 = t
  elseif o.phase == "jump" and t - o.t1 > (o.run or 0.5) then rk.down(32); o.phase = "rise"; o.t1 = t
  elseif o.phase == "rise" and t - o.t1 > 0.25 then rk.up(32); o.phase = "again"; o.t1 = t
  elseif o.phase == "again" and t - o.t1 > 0.1 then rk.down(32); o.phase = "glide"; o.t1 = t
  elseif o.phase == "glide" and t - o.t1 > o.at then
    follow(o, pawn:K2_GetActorLocation()); G.pause(true); rk.up(32); rk.up(0x57); o.phase = "shot"
  end
  follow(o, pawn:K2_GetActorLocation())
end
return "rig ok"
