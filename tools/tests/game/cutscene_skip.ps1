# Game-test script (queue with -Level LS201): Spyro 2 intro movies, travel and settle (lib/gamestate.lua,
# tools/quicksave.lua updateTravelIntro, lib/cmd.lua settle; 2026-12-13). A travel inside Spyro 2 keeps Spyro's
# pawn through the level's intro movie, so it now presses Space while the game state reads 5 (cutscene); settle
# presses Space only in state 5, so it never makes Spyro jump. Before the fix every travel sat through its movie
# (33-35 s, LS202's two movies hit the 90 s travel timeout) and settle in LS204 pressed Space 29 times on a stale
# igc answer, 29 jumps.
# For each level: the travel's time and its probe lines (game state, skip presses), the settle's answer, the
# jumps ("rise" lines) logged during each, and the game state after. Exit 1 when a travel fails or takes over
# -MaxTravel s, settle fails, or settle made Spyro jump.
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\cutscene_skip.ps1 -Level LS201 -Timeout 500
param([string] $Levels = 'LS204,LS202,LS213', [int] $MaxTravel = 25)
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

# The log as it stands (the game keeps it open for writing).
function Read-Log {
    try {
        $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
        try { $r = New-Object IO.StreamReader($fs); $lines = $r.ReadToEnd() -split "`r?`n" } finally { $fs.Dispose() }
        return , $lines
    } catch { return , @() }
}
function Get-State { (@(& $probe "eval require('lib.gamestate').current(pawn)" -Quiet 2>&1) -join ' ').Trim() }

$bad = 0
"game state before: $(Get-State)"
foreach ($l in $Levels.Split(',')) {
    $l = $l.Trim()
    $n0 = (Read-Log).Count
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $t = (@(& $probe "travel $l" -Timeout 120 2>&1 | ForEach-Object { "$_" }) -join ' ')
    $travelOk = $LASTEXITCODE -eq 0
    $travelSec = $sw.Elapsed.TotalSeconds
    $n1 = (Read-Log).Count
    $sw.Restart()
    $s = (@(& $probe "settle level=$l" -Timeout 200 2>&1 | ForEach-Object { "$_" }) -join ' ')
    $settleOk = $LASTEXITCODE -eq 0
    $settleSec = $sw.Elapsed.TotalSeconds
    Start-Sleep -Seconds 2
    $lines = Read-Log
    $travelLines = @($lines[$n0..([Math]::Max($n0, $n1 - 1))] | Where-Object { $_ -match 'travel: |rise \d' })
    $settleLines = @($lines[$n1..($lines.Count - 1)] | Where-Object { $_ -match 'settle: |rise \d|igc: ' })
    $travelJumps = @($travelLines | Where-Object { $_ -match 'rise \d' }).Count
    $settleJumps = @($settleLines | Where-Object { $_ -match 'rise \d' }).Count
    $verdict = @()
    if (-not $travelOk) { $verdict += 'travel FAILED' } elseif ($travelSec -gt $MaxTravel) { $verdict += "travel slow (> $MaxTravel s)" }
    if (-not $settleOk) { $verdict += 'settle FAILED' }
    if ($settleJumps) { $verdict += "settle made $settleJumps jump(s)" }
    if ($verdict.Count) { $bad++ }
    "===== $l"
    "travel: {0:N1} s, {1}: {2}" -f $travelSec, $(if ($travelOk) { 'ok' } else { 'FAILED' }), $t
    "settle: {0:N1} s, {1}: {2}" -f $settleSec, $(if ($settleOk) { 'ok' } else { 'FAILED' }), $s
    "jumps during travel: $travelJumps, during settle: $settleJumps; game state after: $(Get-State)"
    "verdict: $(if ($verdict.Count) { $verdict -join '; ' } else { 'ok' })"
    '-- probe lines (travel)'
    $travelLines | Select-Object -Last 15
    '-- probe lines (settle)'
    $settleLines | Select-Object -Last 15
}
'===== errors in UE4SS.log'
$all = Read-Log   # one array (Read-Log returns it whole), enumerated here
$all | Where-Object { $_ -match '(?i)\berror\b' } | Select-Object -Last 10
exit $(if ($bad) { 1 } else { 0 })
