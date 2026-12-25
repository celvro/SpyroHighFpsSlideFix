<#
.SYNOPSIS
    Game test of the probe's cross-game sync (tools/sync.lua, docs/findings/mirror-sync.md). Queue it -Exclusive:
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\mirror_sync.ps1 -Arguments '-Level LS102' -Exclusive -Wait
    Starts two spare game copies (not coordinator slots: a test cannot start those) in -Level, the source at 30 FPS and
    the target at -Cap. Collects gems, breaks a chest, kills an enemy and moves Spyro in the source, and collects other
    gems in the target. Then one sync, and each category is checked in the target.
    REGRESSION lines: 1 is right, 0 wrong.
#>
param([string] $Level = 'LS102', [int] $Cap = 320, [string] $Source = 'g', [string] $Target = 'h', [int] $Gems = 4,
    [string] $Reload = 'auto', [switch] $KeepOpen)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\GameTest.ps1"
. "$PSScriptRoot\..\..\TestRuns.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$a = Join-Path $copyRoot $Source
$b = Join-Path $copyRoot $Target
$outDir = New-ResultFolder 'mirror' ("sync_{0}_{1}" -f $Level, (Get-Date -Format yyyyMMdd_HHmmss))

function Say([string] $t) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t) }
function Invoke-In([string] $dir, [string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $dir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Eval-In([string] $dir, [string] $lua) {
    $r = Invoke-In $dir "eval $lua" 25
    if (-not $r.Ok) { throw "eval in $(Split-Path $dir -Leaf) failed: $($r.Text)" }
    $r.Text
}
$bad = 0
function Check([string] $name, [bool] $ok, [string] $note) {
    if (-not $ok) { $script:bad++ }
    Write-Output ('REGRESSION {0} {1} {2} 1 {3} {4}' -f $Cap, $name, [int] $ok, $(if ($ok) { 'PASS' } else { 'FAIL' }), $note)
}

function Start-Copy([string] $dir, [string] $name) {
    if (-not (Test-Path (Join-Path $dir 'gamecopy.json'))) { throw "no game copy $dir" }
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $name -Refresh -Graphics keep 2>&1 |
        Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
    $env:SPYRO_GAME_DIR = $dir
    try { & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Say "  [$name] $_" } }
    finally { $env:SPYRO_GAME_DIR = $saved }
}
function Wait-InLevel([string] $dir, [string] $name) {
    $deadline = (Get-Date).AddSeconds(240)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 4
        $s = Invoke-In $dir 'state' 5
        if ($s.Ok -and $s.Text -match 'travelling=false swapping=false' -and $s.Text -match 'level=(LS\d+) ') {
            $here = $Matches[1]
            if ($here -ne $Level) {
                if ($here.Substring(2, 1) -ne $Level.Substring(2, 1)) {
                    Say "$name in $here, swapping to Spyro $($Level.Substring(2, 1))"
                    $null = Invoke-In $dir "swap $($Level.Substring(2, 1))" 240
                }
                Say "$name travelling to $Level"
                $null = Invoke-In $dir "travel $Level" 120
            }
            $null = Invoke-In $dir "settle level=$Level" 200
            return
        }
    }
    throw "copy $name never reached a level"
}

# The level in a line: gems left, chests, enemies, counters, quest scripts.
$summaryLua = "require('tools.sync').describe(pawn, pc, cmc)"

$saved = $env:SPYRO_GAME_DIR
$started = @()
try {
    # The coordinator watches its own slot's game, which stands still while the two copies work.
    $null = & $probe 'wait 400 the sync test runs in two other game copies' -Quiet 2>&1
    # One save in both: what a level counts as collected comes from the save's records, which no sync can take away.
    $saves = $a, $b | ForEach-Object { Join-Path (Get-Content (Join-Path $_ 'gamecopy.json') -Raw | ConvertFrom-Json).savedDir 'SaveGames' }
    if ((Test-Path $saves[0]) -and (Test-Path $saves[1])) { Copy-Item (Join-Path $saves[0] '*') $saves[1] -Force }
    foreach ($pair in @(@($a, $Source), @($b, $Target))) { Start-Copy $pair[0] $pair[1]; $started += $pair[0] }
    Wait-InLevel $a $Source
    Wait-InLevel $b $Target
    $null = Invoke-In $a 'cap 30'
    $null = Invoke-In $b "cap $Cap"
    foreach ($d in $a, $b) { $null = Invoke-In $d 'mode replay actors=off' }
    Start-Sleep -Seconds 2
    Say "source: $((Invoke-In $a 'state' 10).Text)"
    Say "target: $((Invoke-In $b 'state' 10).Text)"
    Say "source before: $(Eval-In $a $summaryLua)"
    Say "target before: $(Eval-In $b $summaryLua)"

    # The source plays on: gems, a chest, an enemy, and Spyro somewhere else.
    Say "source: $((Invoke-In $a "sync-test gems=$Gems chest=1 enemy=1 from=1" 120).Text)"
    # The target has gone its own way too: a chest and an enemy the source still has.
    Say "target: $((Invoke-In $b 'sync-test chest=3 enemy=3' 120).Text)"
    Start-Sleep -Seconds 2
    Say "source changed: $(Eval-In $a $summaryLua)"
    Say "target changed: $(Eval-In $b $summaryLua)"

    $export = Invoke-In $a "sync-export $outDir" 30
    Say "export: $($export.Text)"
    if ($export.Text -notmatch 'file=(.+?\.txt)') { throw 'no state file' }
    $file = $Matches[1]

    $before = Invoke-In $b "sync-diff $file" 30
    Say "target against the file, before: $($before.Text)"
    Check 'differsBefore' ($before.Text -match '^(\d+) categor' -and [int] $Matches[1] -ge 3) 'the two games are apart before the sync'

    $import = Invoke-In $b "sync-import reload=$Reload $file" 150
    Say "import: $($import.Text)"
    Check 'imported' $import.Ok 'the import ran to its end'
    $seconds = if ($import.Text -match ' (\d+\.\d) s') { [double] $Matches[1] } else { 999 }
    Check 'importTime' ($seconds -lt 16) "$seconds s"
    foreach ($category in 'spyro', 'counters', 'spirit', 'gems', 'chests', 'enemies', 'characters', 'spawned loot', 'level actors') {
        $ok = $import.Text -match ([regex]::Escape($category) + ' ok \((\d+)\)')
        $note = if ($ok) { "$($Matches[1]) compared" } elseif ($import.Text -match ([regex]::Escape($category) + ' (\d+ of \d+ differ \([^|]*\))')) { $Matches[1] } else { 'not in the answer' }
        Check ($category -replace ' ', '') $ok $note
    }
    Start-Sleep -Seconds 3
    $after = Invoke-In $b "sync-diff $file" 30
    Say "target against the file, 3 s later: $($after.Text)"
    $sourceNow, $targetNow = (Eval-In $a $summaryLua), (Eval-In $b $summaryLua)
    Say "source after: $sourceNow"
    Say "target after: $targetNow"
    # Spyro 3: a level's NPCs talk and walk only while its quest script runs, and a sublevel reload ends it.
    $quests = $sourceNow, $targetNow | ForEach-Object { if ("$_" -match 'quests=(\d+/\d+)') { $Matches[1] } else { '?' } }
    Check 'quests' ($quests[0] -ne '?' -and $quests[0] -eq $quests[1]) "quest scripts running: source $($quests[0]), target $($quests[1])"
    Say "target fps: $((Invoke-In $b 'state' 10).Text)"
    $events = Join-Path $outDir 'sync_events.txt'
    function Read-Events([string] $kind) { if (Test-Path $events) { @(Get-Content $events | Where-Object { $_ -match "`t$kind`t" }) } else { @() } }
    Check 'events' ((Read-Events 'export').Count -eq 1 -and (Read-Events 'import-done').Count -eq 1) 'one export and one import-done line in sync_events.txt'

    # The player's way: both games in mirror mode, the source goes on, one press of the probe's key in the source.
    Say "source: $((Invoke-In $a "sync-test gems=2 from=$($Gems + 12)" 120).Text)"
    Say "source: $((Invoke-In $a "mirror role=source dir=$outDir" 20).Text)"
    Say "target: $((Invoke-In $b "mirror role=target dir=$outDir" 20).Text)"
    $key = if ((Invoke-In $a 'keys' 10).Text -match '\b(INS\w*)\b') { $Matches[1] } else { 'INS' }
    $press = Invoke-In $a "key $key" 20
    Say "source: key $key, $($press.Text)"
    $deadline = (Get-Date).AddSeconds(40)
    while ((Get-Date) -lt $deadline -and (Read-Events 'import-done').Count + (Read-Events 'import-failed').Count -lt 2) { Start-Sleep -Milliseconds 500 }
    $done = @(Read-Events 'import-done')
    $last = if ($done.Count -ge 2) { $done[-1] } else { '' }
    Check 'keyImported' ($done.Count -eq 2) 'a press in the source made the target import'
    Check 'keyMatches' ($last -match "`t[\d.]+ s[^,]*, 0 categories differ") ($last -replace '^.*\t', '')
    $times = @((Read-Events 'export')[-1], (Read-Events 'import-start')[-1] | ForEach-Object { if ($_ -match "`tutc=(\d+\.\d+)`t") { [double] $Matches[1] } })
    $gap = if ($times.Count -eq 2) { [Math]::Round($times[1] - $times[0], 3) } else { 999 }
    Check 'sharedClock' ($gap -ge 0 -and $gap -lt 1.5) "the target started $gap s after the source's export, on the shared clock"
    foreach ($d in $a, $b) { $null = Invoke-In $d 'mirror off' 10 }
    Get-Content $events | ForEach-Object { Say "  event: $($_.Substring(0, [Math]::Min(400, $_.Length)))" }
    foreach ($d in $a, $b) {
        $logPath = Join-Path $d 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
        if (Test-Path $logPath) {
            $name = Split-Path $d -Leaf
            Copy-Item $logPath (Join-Path $outDir "UE4SS_$name.log")
            Select-String -Path $logPath -Pattern 'sync:|error:' | Select-Object -Last 40 | ForEach-Object { Say "  [$name] $($_.Line)" }
        }
    }
    Say "output in $outDir"
} finally {
    $env:SPYRO_GAME_DIR = $saved
    if (-not $KeepOpen) {
        foreach ($d in $started) {
            foreach ($p in Get-GameProcesses -Dir $d) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
        }
    }
}
if ($bad) { exit 1 }
exit 0
