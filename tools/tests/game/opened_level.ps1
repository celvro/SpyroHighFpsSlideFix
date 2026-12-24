# Usage: queue it twice, the coordinator restarts the game in between:
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\opened_level.ps1 -Level LS204 -Copy
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\opened_level.ps1 -Level LS204 -Exclusive -Arguments '-Take','<id>'
# A take started after Colossus' pillar, whirlwind and the Professor's ghost were set going must replay with them going in a
# game started afresh (docs/findings/replay-world-state.md, "Opened levels"). The first records it into build\opened.
# REGRESSION lines: 30 and -Cap with the saved level; 30 without it must show the bug.
param([int] $Cap = 320, [double] $Seconds = 12, [string] $Take)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
. (Join-Path $root 'GameTest.ps1')
$store = Join-Path $MainRepoRoot 'build\opened'
$null = New-Item -ItemType Directory -Force $store
$probeDir = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
$inv = [Globalization.CultureInfo]::InvariantCulture
$out = Join-Path $env:TEMP "opened_level_$PID"
$null = New-Item -ItemType Directory -Force $out
$lua = Join-Path $PSScriptRoot 'opened_level.lua'
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

function Probe([string] $command, [int] $timeout = 60) {
    $text = (& $probe $command -Quiet -Timeout $timeout | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE) { throw "$command failed: $text" }
    $text
}
function Eval([string] $code) { Probe "eval $code" 25 }
function Import-Lua { $null = Eval "dofile([[$lua]])" }
function Show-Log { Select-String -LiteralPath $log -Pattern 'opened level|failed on|replay: PlayerReady|start state|error' | Select-Object -Last 14 | ForEach-Object { '    ' + $_.Line } }
function Read-Samples([string] $name) { @(Import-Csv (Join-Path $out "$name.csv")) }
function Move-To([string] $what) {
    $spot = if ((Eval "return OPENED.place('$what')") -match '(-?[\d.]+) (-?[\d.]+) (-?[\d.]+)') { $Matches[1..3] } else { throw "no $what" }
    $null = Eval "pawn:K2_TeleportTo({ X = $($spot[0]), Y = $($spot[1]), Z = $($spot[2]) }, pawn:K2_GetActorRotation()) return 1"
}

if (-not $Take) {
    $null = Probe 'cap 30'
    Import-Lua
    $home_ = Eval 'local l = pawn:K2_GetActorLocation() return string.format("X = %.1f, Y = %.1f, Z = %.1f", l.X, l.Y, l.Z)'
    $home_ = [regex]::Match($home_, 'X = .*?Z = -?[\d.]+').Value
    $null = Eval 'OPENED.startPillar() return 1'
    Move-To 'trigger'; Start-Sleep 2
    Move-To 'ghost'; Start-Sleep 2
    $null = Eval "pawn:K2_TeleportTo({ $home_ }, pawn:K2_GetActorRotation()) return 1"
    Start-Sleep 5
    "opened: $(Eval 'OPENED.find() return OPENED.sample(0)')"
    $null = Eval "return OPENED.open([[$out\record.csv]])"
    $null = Probe 'replay-record start' 90
    Start-Sleep $Seconds
    $Take = if ((Probe 'replay-record stop' 90) -match 'take=(\S+)') { $Matches[1] } else { throw 'no take saved' }
    $null = Eval 'return OPENED.close()'
    "take $Take"
    Show-Log
    Copy-Item (Join-Path $out 'record.csv') (Join-Path $store "opened_$Take.csv")
    Copy-Item (Join-Path $probeDir "replay_${Take}_*") $store
    "saved in $store"
    exit 0
}
Copy-Item (Join-Path $store "opened_$Take.csv") (Join-Path $out 'record.csv')
Copy-Item (Join-Path $store "replay_${Take}_*") $probeDir -Force
$index = Join-Path $probeDir 'replay_takes.txt'
if (-not (Select-String -LiteralPath $index -Pattern $Take -Quiet -ErrorAction SilentlyContinue)) {
    [IO.File]::AppendAllText($index, "LS204 $Take`n")
}
Import-Lua
"after the restart: $(Eval 'OPENED.find() return OPENED.sample(0)')"

$ref = Read-Samples 'record'
function Measure-Run($rows) {
    $worst = 0.0; $i = 0
    foreach ($r in $rows) {
        $t = [double]::Parse($r.t, $inv)
        while ($i + 1 -lt $ref.Count -and [double]::Parse($ref[$i + 1].t, $inv) -le $t) { $i++ }
        if ($i + 1 -ge $ref.Count) { break }
        $t0 = [double]::Parse($ref[$i].t, $inv); $t1 = [double]::Parse($ref[$i + 1].t, $inv)
        $z0 = [double]::Parse($ref[$i].z, $inv); $z1 = [double]::Parse($ref[$i + 1].z, $inv)
        $z = $z0 + ($z1 - $z0) * [Math]::Max(0, ($t - $t0) / [Math]::Max(1e-6, $t1 - $t0))
        $worst = [Math]::Max($worst, [Math]::Abs([double]::Parse($r.z, $inv) - $z))
    }
    $z = @($rows | ForEach-Object { [double]::Parse($_.z, $inv) } | Measure-Object -Minimum -Maximum)[0]
    $mid = $rows[[int]($rows.Count / 2)]
    [pscustomobject]@{ Travel = $z.Maximum - $z.Minimum; Gap = $worst; Whirl = "$($mid.inactive)/$($mid.particles)"; Ghost = "$($mid.orbit)/$($mid.hidden)" }
}
$rec = Measure-Run $ref
"recording: pillar travels {0:N0}, whirlwind inactive/particles {1}, ghost orbit/hidden {2}" -f $rec.Travel, $rec.Whirl, $rec.Ghost
$bad = 0
foreach ($run in @(@{ on = $false; cap = 30 }, @{ on = $true; cap = 30 }, @{ on = $true; cap = $Cap })) {
    $name = "$(if ($run.on) { 'on' } else { 'off' })$($run.cap)"
    $null = Eval "require('config').REPLAY_LEVEL_STATE = $("$($run.on)".ToLower()) return OPENED.open([[$out\$name.csv]])"
    $answer = Probe "replay take=$Take cap=$($run.cap) diverge=go" 120
    $null = Eval 'return OPENED.close()'
    $m = Measure-Run (Read-Samples $name)
    $fps = if ($answer -match 'fps=([\d.]+)') { $Matches[1] }
    "$name at $fps FPS: pillar travels {0:N0}, at most {1:N1} from the recording; whirlwind {2}; ghost {3}" -f $m.Travel, $m.Gap, $m.Whirl, $m.Ghost
    Show-Log
    if ($run.on) {
        $ok = [ordered]@{ pillar = $m.Travel -gt 200 -and $m.Gap -lt 30; whirlwind = $m.Whirl -eq $rec.Whirl; ghost = $m.Ghost -eq $rec.Ghost }
        foreach ($k in $ok.Keys) {
            if (-not $ok[$k]) { $bad++ }
            'REGRESSION {0} {1} {2} 1 {3}' -f $run.cap, $k, [int] $ok[$k], $(if ($ok[$k]) { 'PASS' } else { 'FAIL' })
        }
    } elseif ($m.Travel -gt 200) { $bad++; 'the run without the saved level shows no bug' }
}
$null = Eval "require('config').REPLAY_LEVEL_STATE = true return 1"
if ($bad) { exit 1 }
