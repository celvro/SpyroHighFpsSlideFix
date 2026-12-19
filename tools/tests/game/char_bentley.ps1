# Usage: -Level LS324. Bentley's basic moves at several caps by real keys (probe charseq). docs/findings/char-bentley.md
# -Phase explore: who is playing, his component dump, each key tapped once. -Phase moves: each move at each cap.
# CSVs go to build\charbentley\<stamp>\.
param(
    [ValidateSet('explore', 'moves', 'input')] [string] $Phase = 'moves',
    [string] $Caps = '30,320',
    [string] $Only = '',
    [string] $Setup = ''
)
. (Join-Path $PSScriptRoot 'Sp3Char.ps1')
Initialize-Sp3Char -Family 'Bentley' -Level 'LS324'
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path (Get-Location) "build\charbentley\${stamp}_$Phase"
New-Item -ItemType Directory -Force $outDir | Out-Null

$err = Enter-Sp3Character
if ($err) { Write-Host "FAIL: $err"; exit 1 }
Write-Host (Invoke-Eval "require('tools.charbentley') and 'charseq loaded'")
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
# The button state as a Lua fix can read it, sampled through a held and a tapped jump.
if ($Phase -eq 'input') {
    $mapLua = "local m = pc.PlayerInput.AxisMappings; local out = {}; for i = 1, #m do if m[i].AxisName:ToString() == 'SP3_Char_FaceD' then out[#out + 1] = m[i].Key.KeyName:ToString() .. '*' .. tostring(m[i].Scale) end end; return #m .. ' mappings; FaceD: ' .. table.concat(out, ' ')"
    Write-Host "mappings: $(Invoke-Eval $mapLua)"
    Invoke-P 'cap 30' | Out-Null
    Invoke-Seq 'in_hold' '0:dSPACE,0.5:uSPACE,1.5:end' 'wait=0.5 sample=input'
    Invoke-Seq 'in_tap' '0:dSPACE,0.05:uSPACE,1.5:end' 'wait=0.5 sample=input'
    Write-Host "csv: $outDir"
    exit 0
}
# Every move starts from one spot on the probe's sky test room: in the level, ~200 units off his start something turns
# him and takes input away. W is camera-forward.
$err = Enter-Sp3Room
if ($err) { Write-Host "FAIL: $err"; exit 1 }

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
    # F toggles free look, where he cannot move: tap it again to leave
    'f_tap'     = '0:dF,0.06:uF,1:dF,1.06:uF,1.8:end'
}
Invoke-Sp3Caps $Caps {
    param($cap)
    foreach ($name in $Moves.Keys) {
        if ($Only -and ($Only -split ',') -notcontains $name) { continue }
        # still Bentley and free to move? (free look or a hand-over back to Spyro spoils every later move)
        if (-not (Reset-Sp3Home)) { Write-Host "  stopping cap ${cap} before $name"; return 'stop' }
        Invoke-Seq $name $Moves[$name] 'wait=1 sample=anim'
    }
}
Exit-Sp3Room
Write-Host "csv: $outDir"
& (Join-Path $PSScriptRoot '..\..\Compare-CharSeq.ps1') -Dir $outDir | Out-Host
exit 0
