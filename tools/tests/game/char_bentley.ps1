# Game-test script (queue with -Level LS324): Bentley's basic moves in Bentley's Outpost at several caps, played
# with real keys by the probe's charseq command (tools/charbentley.lua in the probe) and written as one CSV per
# move and cap. docs/findings/char-bentley.md.
#
# -Phase explore: who is playing after the level loads, the switch to Bentley, a dump of his SP3_CharacterComponent,
#                 and each key tapped once at 30 FPS (what does it do?).
# -Phase moves:   each move in $Moves at each cap in -Caps.
# The CSVs are copied to build\charbentley\<stamp>\ in this checkout.
param(
    [ValidateSet('explore', 'moves', 'diag')] [string] $Phase = 'moves',
    [string] $Caps = '30,320',
    [string] $Only = '',
    [string] $Setup = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\Config.ps1')
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path (Get-Location) "build\charbentley\${stamp}_$Phase"
New-Item -ItemType Directory -Force $outDir | Out-Null

function Invoke-P([string] $command, [int] $timeout = 30) {
    $out = & $probe $command -Timeout $timeout 2>&1 | Out-String
    return $out.Trim()
}
function Invoke-Eval([string] $lua) { return Invoke-P "eval $lua" 20 }

function Get-PawnClass { return (Invoke-Eval 'pawn:GetClass():GetFName():ToString()') -replace '^ok:\s*', '' }

# ---------------------------------------------------------------- get Bentley holding the controller
Write-Host (Invoke-P 'settle level=LS324 quiet=2 timeout=150' 170)
Write-Host "pawn after settle: $(Get-PawnClass)"
Write-Host (Invoke-Eval "require('tools.charbentley') and 'charseq loaded'")
$deadline = (Get-Date).AddSeconds(90)
$playAsTried = $false
while ((Get-Date) -lt $deadline) {
    $class = Get-PawnClass
    if ($class -match 'Bentley') { break }
    if (-not $playAsTried -and $class -match 'CPS1999') {
        Write-Host "playing $class; play-as Bentley"
        Write-Host (Invoke-P 'play-as Bentley' 40)
        $playAsTried = $true
        continue
    }
    # a conversation: Enter for a text box, Space otherwise (the game's continue and skip keys)
    Write-Host (Invoke-Eval "local d = require('lib.dialogue'); local rk = require('lib.realkeys'); rk.start(); if d.open() then d.advance(); return 'enter' else rk.tap(32); return 'space' end")
    Start-Sleep -Milliseconds 700
}
$class = Get-PawnClass
Write-Host "pawn: $class"
if ($class -notmatch 'Bentley') { Write-Host 'FAIL: Bentley never took over'; exit 1 }
Write-Host (Invoke-P 'settle quiet=2 timeout=60' 80)
Write-Host (Invoke-P 'state')
if ($Setup) { Write-Host (Invoke-Eval $Setup) }

function Copy-Csv([string] $text) {
    if ($text -match '-> (.+\.csv)') {
        $src = $Matches[1].Trim()
        if (Test-Path $src) { Copy-Item $src $outDir -Force }
    }
}

function Invoke-Seq([string] $name, [string] $keys, [string] $extra = '') {
    $line = "charseq name=$name keys=$keys $extra".Trim()
    $text = Invoke-P $line 90
    Write-Host "  $text"
    Copy-Csv $text
}

# The SP3 component's own state, sampled per frame: m_moveState-like fields are found by the explore phase.
$sample = "sample=pawn.SP3_Character.m_curAbil"

if ($Phase -eq 'explore') {
    $dumpLua = "local d = require('lib.dump'); local c = pawn.SP3_Character; local e = d.object(c); local f = io.open(require('lib.paths').modDir .. '\\charbentley_sp3dump.txt', 'w'); for _, x in ipairs(e) do f:write(x[1], ' = ', x[2], '\n') end; f:close(); return #e"
    Write-Host "sp3 dump: $(Invoke-Eval $dumpLua)"
    $dumpPath = Join-Path $ProbeDir 'charbentley_sp3dump.txt'
    if (Test-Path $dumpPath) { Copy-Item $dumpPath $outDir -Force }
    $dumpLua2 = "local d = require('lib.dump'); local e = d.object(pawn.CharacterMovement); local f = io.open(require('lib.paths').modDir .. '\\charbentley_cmcdump.txt', 'w'); for _, x in ipairs(e) do f:write(x[1], ' = ', x[2], '\n') end; f:close(); return #e"
    Write-Host "cmc dump: $(Invoke-Eval $dumpLua2)"
    $dumpPath = Join-Path $ProbeDir 'charbentley_cmcdump.txt'
    if (Test-Path $dumpPath) { Copy-Item $dumpPath $outDir -Force }
    Invoke-P 'cap 30' | Out-Null
    Invoke-Seq 'x_walk' '0:dW,1.5:uW,3:end'
    foreach ($k in 'SPACE', 'SHIFT', 'F', 'X', 'E', 'Q', 'TWO') {
        Invoke-Seq "x_tap_$k" "0:d$k,0.08:u$k,2:end"
    }
    Invoke-Seq 'x_hold_SHIFT' '0:dSHIFT,1.5:uSHIFT,3:end'
    Invoke-Seq 'x_hold_SPACE' '0:dSPACE,1.0:uSPACE,2.5:end'
    Write-Host "csv: $outDir"
    exit 0
}
# ---------------------------------------------------------------- diag: which reset leaves W working?
if ($Phase -eq 'diag') {
    $startLua0 = "local l = pawn:K2_GetActorLocation(); rawset(_G, 'CHARB_START', {X=l.X, Y=l.Y, Z=l.Z}); return 'start'"
    Write-Host (Invoke-Eval $startLua0)
    $reset0 = "local s = rawget(_G, 'CHARB_START'); pawn:K2_SetActorLocation({X=s.X, Y=s.Y, Z=s.Z+5}, false, {}, true); local m = pawn.CharacterMovement; m.Velocity.X = 0; m.Velocity.Y = 0; m.Velocity.Z = 0; return 'reset'"
    $boxLua = "local d = require('lib.dialogue'); return 'box=' .. tostring(d.open())"
    Add-Type -Namespace CharB -Name Win -MemberDefinition '[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);'
    function Get-Foreground { $p = 0; [void][CharB.Win]::GetWindowThreadProcessId([CharB.Win]::GetForegroundWindow(), [ref] $p); $pr = Get-Process -Id $p -ErrorAction SilentlyContinue; if ($pr) { "$($pr.Name) $(try { $pr.Path } catch { '' })" } else { "pid $p" } }
    Invoke-P 'cap 30' | Out-Null
    foreach ($round in 1, 2) {
        foreach ($how in 'plain', 'reset', 'yaw', 'reset+yaw', 'plain2', 'reset+wait') {
            if ($how -match 'reset') { Invoke-Eval $reset0 | Out-Null }
            if ($how -eq 'reset+wait') { Start-Sleep -Seconds 2 }
            $extra = if ($how -match 'yaw') { 'yaw=-90 wait=1.2 sample=anim' } else { 'wait=1.2 sample=anim' }
            Write-Host "$round $how $(Invoke-Eval $boxLua) foreground=$(Get-Foreground)"
            Invoke-Seq "d${round}_$($how -replace '\W', '')" '0:dW,0.8:uW,2:end' $extra
        }
    }
    Write-Host "csv: $outDir"
    exit 0
}

# ---------------------------------------------------------------- moves
# Every move starts from the same spot, standing, facing the same way: the spot Bentley stood on after the load,
# put back before each move (a teleport plus zeroed velocity; the diag phase showed it leaves input working). He
# starts at about (302756, -298199): both axes are ~300,000 from the origin, where positions step by 1/32
# (docs/findings/sliding-walking.md). W is camera-forward, about yaw -104 there. Every move stays within ~200 units of
# the start: a 2 s walk (~360 units) on 2026-12-13 ran into something that turned him on his own and took input away
# for the rest of the run.
$startLua = "local l = pawn:K2_GetActorLocation(); local a = pawn:K2_GetActorRotation(); local c = pc:GetControlRotation(); local cy = pawn.FollowCamera:GetCameraYaw(); rawset(_G, 'CHARB_START', {X=l.X, Y=l.Y, Z=l.Z, yaw=a.Yaw, cp=c.Pitch, cy=c.Yaw, camYaw=cy}); return string.format('start %.2f %.2f %.2f yaw %.1f ctrl %.1f/%.1f cam %.1f', l.X, l.Y, l.Z, a.Yaw, c.Pitch, c.Yaw, cy)"
Write-Host (Invoke-Eval $startLua)
# Put him back as the replay tool does (tools/replay.lua place): position and facing, zero velocity, the camera
# snapped behind and then turned to the start's heading, and the control rotation the stick is relative to. Without
# the camera the moves drift: it follows his turns, so W pointed ~45 deg apart at 30 and 320 (2026-12-14). After an
# outside SetCameraPitchYaw the walking camera stays put, so the camera's own follow is not part of these moves.
$resetLua = "local s = rawget(_G, 'CHARB_START'); pawn:K2_TeleportTo({X=s.X, Y=s.Y, Z=s.Z+5}, {Pitch=0, Yaw=s.yaw, Roll=0}); local m = pawn.CharacterMovement; m.Velocity = {X=0, Y=0, Z=0}; pcall(function() pawn.FollowCamera:ResetBehind(true) end); pc:SetControlRotation({Pitch=s.cp, Yaw=s.cy, Roll=0}); pcall(function() pawn.FollowCamera:SetCameraPitchYaw(s.cp, s.camYaw) end); return string.format('reset cam %.1f', pawn.FollowCamera:GetCameraYaw())"

$Moves = [ordered]@{
    # walk off from rest, reach top speed, let go and stop
    'walk'      = '0:dW,1:uW,2:end'
    # a short tap: walking off and stopping at low speed, where the rounding is worst
    'tap'       = '0:dW,0.15:uW,1.2:end'
    # turning while running: forward, then right as well for 0.5 s
    'turn'      = '0:dW,0.5:dD,1:uD,1.3:uW,2.3:end'
    # turning from a standstill: stick sideways, and stick back (a half turn)
    'side'      = '0:dD,0.8:uD,1.8:end'
    'back'      = '0:dS,0.8:uS,1.8:end'
    # jumps: a tap, a held press, and one off a run
    'jump_tap'  = '0:dSPACE,0.06:uSPACE,1.5:end'
    'jump_hold' = '0:dSPACE,1:uSPACE,1.8:end'
    'jump_run'  = '0:dW,0.5:dSPACE,0.9:uSPACE,0.95:uW,2:end'
    # club (LeftShift, FaceL): a tap and a hold standing, a tap and a hold on the run, one in the air
    'club_tap'  = '0:dSHIFT,0.06:uSHIFT,1.8:end'
    'club_hold' = '0:dSHIFT,1.6:uSHIFT,2.8:end'
    'club_run'  = '0:dW,0.5:dSHIFT,0.56:uSHIFT,1.2:uW,2.2:end'
    'spin_run'  = '0:dW,0.5:dSHIFT,1.7:uSHIFT,1.9:uW,2.9:end'
    'club_air'  = '0:dSPACE,0.25:dSHIFT,0.31:uSHIFT,0.4:uSPACE,2:end'
    # F (FaceU) toggles free look, where he cannot move: tap it again to leave, or every later move stands still
    # (2026-12-14: an f_tap at 30 left all of cap 320 in FreeLook)
    'f_tap'     = '0:dF,0.06:uF,1:dF,1.06:uF,1.8:end'
}
$capList = $Caps -split ','
# Both caps in the probe's light mode (~40 FPS cheaper than full, CLAUDE.md 2026-12-13), so they differ only in the
# cap; charseq is a command-channel job and runs in every mode. Each CSV's fps column says what a run reached.
Write-Host (Invoke-P 'mode replay actors=off')
foreach ($cap in $capList) {
    Write-Host "== cap $cap"
    Write-Host (Invoke-P "cap $cap")
    Start-Sleep -Milliseconds 500
    foreach ($name in $Moves.Keys) {
        if ($Only -and ($Only -split ',') -notcontains $name) { continue }
        Write-Host "  $(Invoke-Eval $resetLua)"
        Invoke-Seq $name $Moves[$name] 'wait=1 sample=anim'
        # still Bentley, and free to move? (free look, or a hand-over back to Spyro, spoils every later move)
        $st = Invoke-Eval "return pawn:GetClass():GetFName():ToString() .. ' ' .. pawn.Mesh:GetAnimInstance().BaseState:ToString()"
        if ($st -notmatch 'Bentley\S* (Locomotion|TimeoutIdle|Idle)') { Write-Host "  stopping cap ${cap}: after $name the pawn is '$st'"; break }
    }
}
Invoke-P 'cap 30' | Out-Null
Write-Host (Invoke-P 'mode full')
Write-Host "csv: $outDir"
& (Join-Path $PSScriptRoot '..\..\Compare-CharSeq.ps1') -Dir $outDir | Out-Host
exit 0
