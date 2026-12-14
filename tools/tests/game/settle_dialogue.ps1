# Game-test script (queue with -Level LS229): a travel made with a conversation up, and settle after it
# (tools/quicksave.lua travel, lib/dialogue.lua, lib/cmd.lua settle, tools/dialoguediag.lua; 2026-12-14,
# docs/restart-loop.md). The FPS ranking travelled from LS227 (Ripto's arena, where Zoe's pre-fight speech
# comes up a few seconds after arrival) to LS229 with the speech still up. The load streamed the speaker out
# and the HUD kept the box, drawn, with nobody to close it, so settle pressed Enter for 60 s and gave up. Now
# the travel presses a conversation through before it loads, and settle fails at once on a box whose speaker
# is gone.
#   1. settle in -Target as the coordinator left it (fresh): must pass within -MaxSettle s;
#   1b. with -Levels, the cutscene levels of cutscene_skip.ps1, so the intro skip is checked too (before the
#      box is made);
#   2. travel to -Box, wait there for its text box (-BoxWait s);
#   3. travel back to -Target with the box up: the travel's lines, whether a box is still up on arrival, and
#      settle. With -OrphanMustSettle the box must be gone and settle pass within -MaxSettle s. With -BareLoad
#      the old way instead, a bare BP_LoadIntoLevel with nothing pressed: the box must be left behind and
#      settle fail at once (within -OrphanFail s) naming it. One mode per run: once answered, LS227's speech
#      does not come back on a second visit (2026-12-14).
# A jump fails any step: settle never presses Space in play. Every step logs tools/dialoguediag.lua's dump of
# the dialogue widgets ("dialoguediag" lines).
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\settle_dialogue.ps1 -Level LS229
#   ... -Arguments '-OrphanMustSettle','-Levels','LS204,LS202,LS213'    (or '-BareLoad')
param([string] $Target = 'LS229', [string] $Box = 'LS227', [int] $BoxWait = 25, [int] $MaxSettle = 10,
      [int] $OrphanTimeout = 15, [int] $OrphanFail = 3, [switch] $OrphanMustSettle, [switch] $BareLoad,
      [string] $Levels = '')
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
function WaitBox {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (BoxUp) -and $sw.Elapsed.TotalSeconds -lt $BoxWait) { Start-Sleep -Milliseconds 500 }
    if (BoxUp) { return $sw.Elapsed.TotalSeconds }
    return $null
}
# Lines the log gained since line $n0, without the log prefix.
function NewLines([int] $n0, [string] $pattern) {
    $lines = Read-Log
    if ($lines.Count -le $n0) { return }
    @($lines[$n0..($lines.Count - 1)]) | Where-Object { $_ -match $pattern } |
        ForEach-Object { $_ -replace '^\[[^\]]+\] \[Lua\] \[SpyroFpsProbe\] ', '' }
}
# Settle, timed, with the probe lines and jumps logged while it ran.
function Settle([string] $level, [int] $timeout = 30) {
    $n0 = (Read-Log).Count
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Send-Probe "settle level=$level timeout=$timeout" ($timeout + 15)
    $sec = $sw.Elapsed.TotalSeconds
    Start-Sleep -Seconds 1
    $jumps = @(NewLines $n0 'rise \d').Count
    "settle $level`: {0:N1} s, {1}: {2}; jumps {3}" -f $sec, $(if ($r.ok) { 'ok' } else { 'FAILED' }), $r.text, $jumps
    NewLines $n0 'settle: |dialogue: |rise \d' | Select-Object -First 6
    $script:settled = @{ ok = $r.ok; sec = $sec; jumps = $jumps; text = $r.text }
}
# Travel, timed, with the travel and dialogue lines it logged.
function Travel([string] $level) {
    $n0 = (Read-Log).Count
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $t = Send-Probe "travel $level" 120
    $sec = $sw.Elapsed.TotalSeconds
    "travel $level`: {0:N1} s, {1}" -f $sec, $t.text
    NewLines $n0 'travel: (a |the |conversation)|dialogue: ' | Select-Object -First 8
    $script:travelled = @{ ok = $t.ok; sec = $sec; jumps = @(NewLines $n0 'rise \d').Count }
}

$bad = 0
$verdict = @()
$start = (Read-Log).Count
"===== 1. $Target as the coordinator left it"
"state: $((Send-Probe 'state').text)"
"dump: $(Dump 'start')"
Settle $Target 20
$fresh = $script:settled
if (-not $fresh.ok -or $fresh.sec -gt $MaxSettle) { $verdict += 'fresh settle FAILED or slow' }

if ($Levels) {
    "===== 1b. cutscene levels (cutscene_skip.ps1)"
    & (Join-Path $PSScriptRoot 'cutscene_skip.ps1') -Levels $Levels
    if ($LASTEXITCODE -ne 0) { $verdict += 'cutscene levels FAILED' }
}

"===== 2. $Box and its text box"
Travel $Box
Settle $Box 30
$up = WaitBox
"text box in $Box`: $(if ($null -ne $up) { 'up after {0:N1} s' -f $up } else { "none within $BoxWait s" })"
"dump: $(Dump 'box')"

if ($BareLoad) {
    # The old travel: BP_LoadIntoLevel with nothing pressed first, which leaves the box behind with its speaker gone.
    "===== 3. back to $Target with the box up, a bare load (the old travel)"
    $n0 = (Read-Log).Count
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $raw = Send-Probe "eval UEHelpers.GetGameplayStatics():GetGameState(pawn):BP_LoadIntoLevel(FName('$Target'), FName('None'), 0)"
    "bare load: $(if ($raw.ok) { 'ok' } else { 'FAILED' }) $($raw.text)"
    while ($sw.Elapsed.TotalSeconds -lt 90) {
        Start-Sleep -Seconds 1
        if ((Send-Probe "eval require('lib.levels').current(pawn)").text -match $Target) { break }
    }
    Start-Sleep -Seconds 3 # the load's own cutscene skip (none for LS229) and the pawn put down
    $moved = @{ sec = $sw.Elapsed.TotalSeconds; jumps = @(NewLines $n0 'rise \d').Count }
} else {
    "===== 3. back to $Target with the box up"
    Travel $Target
    $moved = $script:travelled
}
$leftOver = BoxUp
"in $Target after {0:N1} s, text box on arrival: {1}" -f $moved.sec, $(if ($leftOver) { 'UP' } else { 'none' })
"dump: $(Dump 'arrived')"
Settle $Target $OrphanTimeout
$after = $script:settled
"dump: $(Dump 'after')"
if ($fresh.jumps -or $after.jumps -or $moved.jumps) { $verdict += "jump(s): $($fresh.jumps) fresh, $($moved.jumps) travel, $($after.jumps) settle" }
if ($OrphanMustSettle -or $BareLoad) {
    if ($null -eq $up) { $verdict += "no text box came up in $Box, nothing tested" }
}
if ($OrphanMustSettle -and -not $BareLoad) {
    if ($leftOver) { $verdict += 'the box was still up on arrival' }
    if (-not ($after.ok -and $after.sec -le $MaxSettle)) { $verdict += 'settle after the conversation FAILED or slow' }
}
if ($BareLoad) {
    if (-not $leftOver) { $verdict += 'the bare load left no box behind, nothing tested' }
    elseif ($after.ok -or $after.sec -gt $OrphanFail -or $after.text -notmatch 'speaker is gone') {
        $verdict += 'settle on the box left behind did not fail at once'
    }
}

if ($verdict.Count) { $bad++; "verdict: $($verdict -join '; ')" }
else { "verdict: ok$(if (-not ($OrphanMustSettle -or $BareLoad)) { ' (step 3 is reported, not judged)' })" }
("summary: settle in $Target fresh {0:N1} s ({1}); {2} from $Box with its box up {3:N1} s, box on arrival {4}, " +
 "settle {5:N1} s ({6}: {7}), {8} jump(s)") -f $fresh.sec, $(if ($fresh.ok) { 'ok' } else { 'FAILED' }),
    $(if ($BareLoad) { 'bare load' } else { 'travel' }), $moved.sec, $(if ($leftOver) { 'UP' } else { 'none' }),
    $after.sec, $(if ($after.ok) { 'ok' } else { 'error' }), $after.text, ($fresh.jumps + $moved.jumps + $after.jumps)

"===== dialoguediag lines (every step's summary, the last dump in full)"
NewLines $start 'dialoguediag (after: |\w+: UI_Dialogue_C \d+ \(drawn)' | Select-Object -Last 60

'===== errors in UE4SS.log'
NewLines $start '(?i)\berror\b' | Select-Object -Last 10
exit $(if ($bad) { 1 } else { 0 })
