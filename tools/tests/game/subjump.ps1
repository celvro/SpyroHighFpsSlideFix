<#
.SYNOPSIS
    Game-test script: a Spyro 3 sub-character's tapped and held jump at each cap, standing on the probe's sky test
    room, by real keys (fixes/subjump.lua, docs/findings/char-bentley.md "Held jump").

.DESCRIPTION
    Gets into the character's level and waits until it holds the controller: Bentley holds it as soon as LS324
    loads; Agent 9 (LS333) and Sheila (LS306) take over after a short conversation, pressed through with real
    keys. Then it builds the probe's test room (tools/testroom.lua: a flat floor in clear sky over the level, the
    level's own float32 grid) and stands the character on it. Each move runs from the same spot through the probe
    command charseq (tools/charbentley.lua), which writes one per-frame CSV per move and cap.
    Prints each move's apex and the framerate reached per cap.

    -Regression writes "REGRESSION <cap> <check> <value> <limit> PASS|FAIL|ERROR <note>" lines for
    tools/Test-Regressions.ps1 (a script entry). heldApex and tapApex are this run's apex less the 30 FPS run's,
    in percent of the 30 FPS apex. -Expect on (the fix deployed) passes within 2%. -Expect off (the fix switched
    off) passes a held jump that is more than 2% higher, which shows the take still exercises the bug.

    -Video records each cap's jumps with OBS (tools\Record-Clip.ps1 -Start/-Stop; the clips go in the test's done
    folder). Queue it -Exclusive -Main: OBS cannot tell game copies apart.

    Queue: .\tools\Request-GameTest.ps1 -Script tools\tests\game\subjump.ps1 -Level LS324 -Exclusive
           -Arguments @('-Character','Bentley','-Caps','30,60,144,320')
#>
param(
    [ValidateSet('Bentley', 'Agent9', 'Sheila')] [string] $Character = 'Bentley',
    [string] $Caps = '30,60,144,320',
    [string] $Only = '',
    [int] $Repeat = 1,
    [switch] $Regression,
    [ValidateSet('on', 'off')] [string] $Expect = 'on',
    [switch] $Video,
    [string] $VideoLabel = ''
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $repo 'tools\Config.ps1')
$probe = Join-Path $repo 'tools\Invoke-Probe.ps1'
$inv = [Globalization.CultureInfo]::InvariantCulture
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path $repo "build\subjump\${stamp}_$Character"
New-Item -ItemType Directory -Force $outDir | Out-Null

function Invoke-P([string] $command, [int] $timeout = 30) { return (& $probe $command -Timeout $timeout 2>&1 | Out-String).Trim() }
function Invoke-Eval([string] $lua, [int] $timeout = 20) { return Invoke-P "eval $lua" $timeout }
function Out-Regression([string] $line) { if ($Regression) { Write-Output $line } else { Write-Host $line } }

$level = @{ Bentley = 'LS324'; Agent9 = 'LS333'; Sheila = 'LS306' }[$Character]
$classPattern = @{ Bentley = 'Bentley'; Agent9 = 'Agent9'; Sheila = 'Sheila' }[$Character]

# ---------------------------------------------------------------- into the character
Write-Host (Invoke-P "settle level=$level quiet=2 timeout=150" 170)
Write-Host (Invoke-Eval "require('tools.charbentley'); return 'charseq loaded'")
$deadline = (Get-Date).AddSeconds(90)
$cls = ''
while ($true) {
    $cls = (Invoke-Eval 'return pawn:GetClass():GetFName():ToString()') -replace '^ok:\s*', ''
    if ($cls -match $classPattern) { break }
    if ((Get-Date) -gt $deadline) { Out-Regression "REGRESSION - setup - - ERROR $Character never took the controller (pawn $cls)"; exit 1 }
    # press Continue as a player does: Enter on a text box, Space otherwise
    Invoke-Eval "local d = require('lib.dialogue'); local rk = require('lib.realkeys'); rk.start(); if not rk.ready() then return 'keys not ready' end; if d.open() then rk.tap(rk.ENTER) else rk.tap(rk.SPACE) end; return 'tap'" | Out-Null
    Start-Sleep -Milliseconds 900
}
Write-Host "pawn: $cls"
Write-Host (Invoke-P "settle level=$level quiet=2 timeout=60" 80)
$params = Invoke-Eval "local j = pawn.SP3_Character.m_jump; return string.format('heightMin %.2f holdForce %.2f holdRange %.3f-%.3f gravityZ %.1f', j.m_heightMin, j.m_holdForce, j.m_holdRange.X, j.m_holdRange.Y, pawn.CharacterMovement:GetGravityZ())"
Write-Host "jump: $params"

# ---------------------------------------------------------------- onto the test room floor
Write-Host (Invoke-Eval ('local tr = require("tools.testroom"); local room = tr.build(pawn, pc); rawset(_G, "SJ_ROOM", room); ' +
    'return string.format("test room top %.0f, at %.0f %.0f %.0f", room.top, room.spyro.X, room.spyro.Y, room.spyro.Z)') 60)
Start-Sleep -Seconds 2
$on = Invoke-Eval 'return string.format("mode %d standing %s", pawn.CharacterMovement.MovementMode, tostring(require("tools.testroom").standing(pawn, rawget(_G, "SJ_ROOM"))))'
Write-Host "on the floor? $on"
if ($on -notmatch 'mode 1 standing true') { Out-Regression "REGRESSION - setup - - ERROR $Character is not standing on the test room floor ($on)"; exit 1 }
Write-Host (Invoke-Eval "local l = pawn:K2_GetActorLocation(); local a = pawn:K2_GetActorRotation(); local c = pc:GetControlRotation(); rawset(_G, 'SJ_START', {X=l.X, Y=l.Y, Z=l.Z, yaw=a.Yaw, cp=c.Pitch, cy=c.Yaw}); return string.format('start %.2f %.2f %.2f', l.X, l.Y, l.Z)")
$resetLua = "local s = rawget(_G, 'SJ_START'); pawn:K2_TeleportTo({X=s.X, Y=s.Y, Z=s.Z+2}, {Pitch=0, Yaw=s.yaw, Roll=0}); pawn.CharacterMovement.Velocity = {X=0, Y=0, Z=0}; pc:SetControlRotation({Pitch=s.cp, Yaw=s.cy, Roll=0}); return 'reset'"

# ---------------------------------------------------------------- the jumps
# Held: Space down 1 s (the boost window is over by 0.2 s). Tapped: 0.06 s, no boost at any cap. rel15: let go
# about 0.15 s after the launch (the game sees press and release with the same latency), between the 30 FPS kicks.
$Moves = [ordered]@{
    'tap'   = '0:dSPACE,0.06:uSPACE,1.8:end'
    'hold'  = '0:dSPACE,1:uSPACE,2:end'
    'rel15' = '0:dSPACE,0.15:uSPACE,2:end'
}
Write-Host (Invoke-P 'mode replay actors=off')
$rows = [System.Collections.Generic.List[object]]::new()
foreach ($cap in ($Caps -split ',')) {
    Write-Host (Invoke-P "cap $cap")
    Start-Sleep -Milliseconds 500
    if ($Video) { & (Join-Path $repo 'tools\Record-Clip.ps1') -Start -Out "subjump_${Character}_cap$cap.mp4" -Label "$Character held jump, cap $cap $VideoLabel" | Out-Host }
    foreach ($name in $Moves.Keys) {
        if ($Only -and ($Only -split ',') -notcontains $name) { continue }
        for ($i = 1; $i -le $Repeat; $i++) {
            Invoke-Eval $resetLua | Out-Null
            Start-Sleep -Milliseconds 300
            $tag = if ($Repeat -gt 1) { "${Character}_${name}$i" } else { "${Character}_$name" }
            $text = Invoke-P "charseq name=$tag keys=$($Moves[$name]) wait=0.8 sample=input" 90
            Write-Host "  $text"
            if ($text -notmatch '-> (.+\.csv)') { continue }
            $src = $Matches[1].Trim()
            if (-not (Test-Path $src)) { continue }
            Copy-Item $src $outDir -Force
            $data = @(Import-Csv $src)
            $pre = @($data | Where-Object { [double]::Parse($_.t, $inv) -lt 0 })
            $run = @($data | Where-Object { [double]::Parse($_.t, $inv) -ge 0 })
            $z0 = [double]::Parse($pre[-1].z, $inv)
            $apex = ($run | ForEach-Object { [double]::Parse($_.z, $inv) } | Measure-Object -Maximum).Maximum - $z0
            $dtSum = ($run | ForEach-Object { [double]::Parse($_.dt, $inv) } | Measure-Object -Sum).Sum
            $rows.Add([pscustomobject]@{ move = $name; cap = [int]$cap; apex = $apex; fps = $run.Count / $dtSum })
        }
    }
    if ($Video) { & (Join-Path $repo 'tools\Record-Clip.ps1') -Stop | Out-Host }
    $who = Invoke-Eval 'return pawn:GetClass():GetFName():ToString()'
    if ($who -notmatch $classPattern) { Write-Host "stopping: the pawn is now $who"; break }
}
Invoke-P 'cap 30' | Out-Null
Write-Host (Invoke-P 'mode full')
# the fix's own log lines (which keys it reads the button from, or an error), from UE4SS.log next to the mods folder
$logLua = "local dir = require('lib.paths').modDir; local f = io.open(dir .. '\\..\\..\\UE4SS.log', 'r'); if not f then return 'no UE4SS.log' end; local out = {}; for l in f:lines() do if l:find('held jump', 1, true) then out[#out + 1] = l end end; f:close(); return table.concat(out, ' || ')"
Write-Host "fix log: $(Invoke-Eval $logLua)"

# ---------------------------------------------------------------- results
$rows | Export-Csv -NoTypeInformation (Join-Path $outDir 'apex.csv')
Write-Host "== $Character jump apex (units above the floor) and framerate reached; $params"
foreach ($g in ($rows | Group-Object move)) {
    $line = '{0,-6}' -f $g.Name
    foreach ($r in ($g.Group | Sort-Object cap)) { $line += ' | {0}: {1:F2} ({2:F0} FPS)' -f $r.cap, $r.apex, $r.fps }
    Write-Host $line
}
$checks = @{ hold = 'heldApex'; tap = 'tapApex' }
foreach ($move in 'hold', 'tap') {
    $ref = @($rows | Where-Object { $_.move -eq $move -and $_.cap -eq 30 })
    if (-not $ref.Count) { Out-Regression "REGRESSION - $($checks[$move]) - - ERROR no 30 FPS $move jump"; continue }
    $refApex = ($ref | Measure-Object apex -Average).Average
    foreach ($g in ($rows | Where-Object { $_.move -eq $move -and $_.cap -ne 30 } | Group-Object cap)) {
        $apex = ($g.Group | Measure-Object apex -Average).Average
        $fps = ($g.Group | Measure-Object fps -Average).Average
        $pct = ($apex - $refApex) / $refApex * 100
        $ok = if ($Expect -eq 'on' -or $move -eq 'tap') { [math]::Abs($pct) -le 2 } else { $pct -gt 2 }
        $limit = if ($Expect -eq 'on' -or $move -eq 'tap') { '+-2%' } else { '>+2%' }
        Out-Regression ('REGRESSION {0} {1} {2}% {3} {4} {5} apex {6:F2} vs {7:F2} at 30 FPS; run at {8:F0} FPS (fix expected {9})' -f
            $g.Name, $checks[$move], $pct.ToString('+0.0;-0.0', $inv), $limit, $(if ($ok) { 'PASS' } else { 'FAIL' }), $Character, $apex, $refApex, $fps, $Expect)
    }
}
Write-Host "csv: $outDir"
exit 0
