# Game-test script (queue with -Level LS229): settle with a text box left over from another level
# (lib/dialogue.lua, lib/cmd.lua settle, tools/dialoguediag.lua; 2026-12-14, docs/restart-loop.md). The FPS
# ranking travelled from LS227 (Ripto's arena, where Zoe's pre-fight speech comes up a few seconds after
# arrival) to LS229 with the speech still up. The travel streams the speaker out and the HUD keeps the box,
# drawn, with nobody to close it: Enter hands its reply to an actor that no longer exists, so settle pressed
# Enter for 60 s and gave up.
#   1. settle in -Target as the coordinator left it (fresh): must pass;
#   1b. with -Levels, the cutscene levels of cutscene_skip.ps1, so the intro skip is checked too (before the
#      box is made: it would stay drawn through their travels);
#   2. travel to -Box, wait there for its text box (-BoxWait s);
#   3. travel back to -Target with the box up, settle (time, presses, jumps, the dialogue lines). That settle
#      is expected to fail on the left-over box; with -OrphanMustSettle (for a change that handles one) it
#      must pass within -MaxSettle s instead. A jump fails either way: settle never presses Space in play.
# Every step logs tools/dialoguediag.lua's dump of the dialogue widgets ("dialoguediag" lines).
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\settle_dialogue.ps1 -Level LS229
#   ... -Arguments '-Levels','LS204,LS202,LS213'
param([string] $Target = 'LS229', [string] $Box = 'LS227', [int] $BoxWait = 25, [int] $MaxSettle = 10,
      [int] $OrphanTimeout = 15, [switch] $OrphanMustSettle, [string] $Levels = '')
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'

function Read-Log {
    try {
        $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
        try { $r = New-Object IO.StreamReader($fs); $lines = $r.ReadToEnd() -split "`r?`n" } finally { $fs.Dispose() }
        return , $lines
    } catch { return , @() }
}
function Send-Probe([string] $command, [int] $timeout = 60) {
    $text = (@(& $probe $command -Timeout $timeout 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    return @{ ok = ($LASTEXITCODE -eq 0); text = $text }
}
function Dump([string] $tag) { (Send-Probe "eval require('tools.dialoguediag').dump('$tag')").text }
function BoxUp { (Send-Probe "eval require('lib.dialogue').open() ~= nil").text -match 'true' }
# Settle, timed, with the probe lines and jumps logged while it ran.
function Settle([string] $level, [int] $timeout = 30) {
    $n0 = (Read-Log).Count
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Send-Probe "settle level=$level timeout=$timeout" ($timeout + 15)
    $sec = $sw.Elapsed.TotalSeconds
    Start-Sleep -Seconds 1
    $lines = Read-Log
    $new = @($lines[$n0..($lines.Count - 1)])
    $jumps = @($new | Where-Object { $_ -match 'rise \d' }).Count
    "settle $level`: {0:N1} s, {1}: {2}; jumps {3}" -f $sec, $(if ($r.ok) { 'ok' } else { 'FAILED' }), $r.text, $jumps
    $new | Where-Object { $_ -match 'settle: |dialogue: |rise \d' } | Select-Object -First 6
    $new | Where-Object { $_ -match 'dialogue: .*still up' }
    $script:settled = @{ ok = $r.ok; sec = $sec; jumps = $jumps }
}

$bad = 0
$start = (Read-Log).Count
"===== 1. $Target as the coordinator left it"
"state: $((Send-Probe 'state').text)"
"dump: $(Dump 'start')"
Settle $Target 20
$fresh = $script:settled

# Before the box is made: once up it stays drawn through every later travel until another conversation replaces it.
if ($Levels) {
    "===== 1b. cutscene levels (cutscene_skip.ps1)"
    & (Join-Path $PSScriptRoot 'cutscene_skip.ps1') -Levels $Levels
    if ($LASTEXITCODE -ne 0) { $bad++ }
}

"===== 2. $Box and its text box"
$t = Send-Probe "travel $Box" 120
"travel $Box`: $($t.text)"
Settle $Box 30
$sw = [Diagnostics.Stopwatch]::StartNew()
while (-not (BoxUp) -and $sw.Elapsed.TotalSeconds -lt $BoxWait) { Start-Sleep -Milliseconds 500 }
"text box in $Box`: $(if (BoxUp) { 'up after {0:N1} s' -f $sw.Elapsed.TotalSeconds } else { "none within $BoxWait s" })"
"dump: $(Dump 'box')"

"===== 3. back to $Target with the box up"
$t = Send-Probe "travel $Target" 120
"travel $Target`: $($t.text)"
"dump: $(Dump 'arrived')"
Settle $Target $OrphanTimeout
$after = $script:settled
"dump: $(Dump 'after')"
$verdict = @()
if (-not $fresh.ok -or $fresh.sec -gt $MaxSettle) { $verdict += 'fresh settle FAILED or slow' }
if ($fresh.jumps -or $after.jumps) { $verdict += "settle made $($fresh.jumps + $after.jumps) jump(s)" }
if ($OrphanMustSettle -and -not ($after.ok -and $after.sec -le $MaxSettle)) { $verdict += 'settle with the left-over box FAILED or slow' }
if ($verdict.Count) { $bad++; "verdict: $($verdict -join '; ')" }
else { "verdict: ok$(if (-not $OrphanMustSettle) { ' (the settle with the left-over box is reported, not judged)' })" }
"summary: settle in $Target fresh {0:N1} s ({1}); after $Box with its box up {2:N1} s ({3}), {4} jump(s)" -f `
    $fresh.sec, $(if ($fresh.ok) { 'ok' } else { 'FAILED' }), $after.sec, $(if ($after.ok) { 'ok' } else { 'FAILED' }), $after.jumps

"===== dialoguediag lines (every step's summary, the last dump in full)"
$lines = Read-Log
@($lines[$start..($lines.Count - 1)]) | Where-Object { $_ -match 'dialoguediag (after: |\w+: UI_Dialogue_C \d+ \(drawn)' } |
    ForEach-Object { $_ -replace '^\[[^\]]+\] \[Lua\] \[SpyroFpsProbe\] ', '' } | Select-Object -Last 60

'===== errors in UE4SS.log'
$lines = Read-Log
@($lines[$start..($lines.Count - 1)]) | Where-Object { $_ -match '(?i)\berror\b' } | Select-Object -Last 10
exit $(if ($bad) { 1 } else { 0 })
