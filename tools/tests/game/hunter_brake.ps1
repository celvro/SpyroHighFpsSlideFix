# Game-test script (queue with -Level LS320 -Exclusive): does Lost Fleet's Hunter (the skater,
# BP_CNS3707_HunterSkater_C: MaxAcceleration 650, BrakingDecelerationWalking 150, on the 1/32 grid) brake to
# a stop at high FPS? Report 2026-11-20: "slowly sliding to the right while talking to me".
#
# Per cap: Spyro is put 250 units from Hunter, Hunter is given a small walking velocity with no move
# requested, and his position and speed are read over the next 5 s. At 30 FPS braking takes him to rest;
# where one frame's braking is under half a position step it cannot, and he creeps on.
# -Clip records each cap from just before the push to 6 s after it (tools\Record-Clip.ps1 -Start/-Stop; queue
# -Exclusive), into hunter_cap<cap>.mp4 with a contact sheet; -Label tags the clip (e.g. "FIX_NPC_WALK off").
param([string] $Caps = '30,320', [string] $Class = 'BP_CNS3707_HunterSkater_C', [double] $Push = 60, [switch] $Clip, [string] $Label = '')
$ErrorActionPreference = 'Stop'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'

function Invoke-Eval([string] $lua) {
    $out = & $probe "eval $lua" -Timeout 20 2>&1 | Out-String
    return $out.Trim()
}

$findLua = "local h = FindFirstOf('$Class'); if not (h and h:IsValid()) then return 'no $Class' end; rawset(_G, 'HUNTER_T', h); " +
        "local l = h:K2_GetActorLocation(); pawn:K2_SetActorLocation({X=l.X+250, Y=l.Y, Z=l.Z+30}, false, {}, true); " +
        "return string.format('hunter at %.1f %.1f %.1f mode %d', l.X, l.Y, l.Z, h.CharacterMovement.MovementMode)"
$pushLua = "local h = rawget(_G, 'HUNTER_T'); local again = ''; if not (h and h:IsValid()) then h = FindFirstOf('$Class'); again = ' (found again)'; if not (h and h:IsValid()) then return 'no $Class now' end; rawset(_G, 'HUNTER_T', h) end; local m = h.CharacterMovement; m.Velocity.X = $Push * 0.8; m.Velocity.Y = $Push * 0.6; " +
        "local l = h:K2_GetActorLocation(); rawset(_G, 'HUNTER_P0', {X=l.X, Y=l.Y}); " +
        "return string.format('pushed: vel %.2f %.2f', m.Velocity.X, m.Velocity.Y)"
$readLua = "local h = rawget(_G, 'HUNTER_T'); local again = ''; if not (h and h:IsValid()) then h = FindFirstOf('$Class'); again = ' (found again)'; if not (h and h:IsValid()) then return 'no $Class now' end; rawset(_G, 'HUNTER_T', h) end; local p = rawget(_G, 'HUNTER_P0'); local l = h:K2_GetActorLocation(); local v = h.CharacterMovement.Velocity; " +
        "return string.format('moved %.3f speed %.3f mode %d fps %.0f%s', math.sqrt((l.X-p.X)^2+(l.Y-p.Y)^2), math.sqrt(v.X*v.X+v.Y*v.Y), h.CharacterMovement.MovementMode, r and r.dt and r.dt > 0 and 1/r.dt or -1, again)"

foreach ($cap in ($Caps -split ',')) {
    & $probe "cap $cap" -Timeout 20 | Out-Null
    Start-Sleep -Seconds 1
    Write-Host "== cap $cap"
    Write-Host (Invoke-Eval $findLua)
    Start-Sleep -Seconds 2
    if ($Clip) {
        # face Spyro and the camera towards Hunter (he is 250 units along -X)
        Invoke-Eval "pawn:K2_SetActorRotation({Pitch=0, Yaw=180, Roll=0}, true); if pawn.Controller and pawn.Controller:IsValid() then pawn.Controller:SetControlRotation({Pitch=-10, Yaw=180, Roll=0}) end; return 'facing'" | Out-Null
        Start-Sleep -Seconds 1
        & (Join-Path $PSScriptRoot '..\..\Record-Clip.ps1') -Start -Out "hunter_cap$cap.mp4" -Label ("$Label cap $cap").Trim() | Out-Host
        Start-Sleep -Seconds 1
    }
    Write-Host (Invoke-Eval $pushLua)
    $t0 = Get-Date
    foreach ($at in 0.5, 1, 2, 3, 5) {
        while (((Get-Date) - $t0).TotalSeconds -lt $at) { Start-Sleep -Milliseconds 50 }
        Write-Host ("  {0,3} s: {1}" -f $at, (Invoke-Eval $readLua))
    }
    if ($Clip) {
        while (((Get-Date) - $t0).TotalSeconds -lt 6) { Start-Sleep -Milliseconds 50 }
        & (Join-Path $PSScriptRoot '..\..\Record-Clip.ps1') -Stop | Out-Host
    }
}
& $probe "cap 30" -Timeout 20 | Out-Null
exit 0
