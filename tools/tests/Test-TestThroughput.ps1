<#
.SYNOPSIS
    Offline test of tools\Get-TestThroughput.ps1: a made-up history of four tests with hand-worked answers.

.DESCRIPTION
    Times in seconds from T0, one copy slot (a) and main:
      t1 ordinary  slot a     queued 0    start 0    script 50   end 110  passed
      t2 exclusive slot main  queued 0    start 0    script 40   end 140  passed
      t3 ordinary  slot a     queued 10   start 150  script 200  end 260  crashed
      t4 exclusive slot main  queued 100  start 140  script 180  end 300  failed
    Expected: 300 active s; scripts run in [40,140] and [180,300], 220 s = 73%; 340 script-s = 4080 per hour; 48
    tests per hour; loads main 40, copy 50; exclusive gap 40 s (t4 was queued before t2 ended); t3 waited 140 s, of
    which copy a stood idle 40 s (110-150), 30 s of it during t2's exclusive script; t3's 110 s are lost. t5
    (exclusive, starting at the period's end) waits 270-300 with the copy idle during t4's exclusive script: idle while
    the queue is non-empty, but not blocked (no ordinary request waited).
        powershell -File tools\tests\Test-TestThroughput.ps1
#>
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("throughputtest_{0}" -f (Get-Random))
$failures = New-Object System.Collections.Generic.List[string]
function Check([bool] $ok, [string] $what) { if ($ok) { Write-Host "  ok   $what" } else { Write-Host "  FAIL $what"; $failures.Add($what) } }

$t0 = [datetime]'2026-01-01T10:00:00'
function Add-Result([string] $name, [int] $queued, [int] $start, [int] $script, [int] $end, [string] $slot, [string] $status, [switch] $exclusive) {
    $id = '{0}_{1}' -f $t0.AddSeconds($queued).ToString('yyyyMMdd_HHmmss_fff'), $name
    $d = Join-Path $tmp "done\$id"
    New-Item -ItemType Directory -Force $d | Out-Null
    [ordered]@{ id = $id; worker = $name; checkout = 'C:\x'; script = "C:\x\$name.ps1"; status = $status; slot = $slot
        exclusive = [bool] $exclusive; highCap = $false; started = $t0.AddSeconds($start).ToString('o'); seconds = $end - $start
        scriptStarted = $t0.AddSeconds($script).ToString('o'); preloaded = $false; waitedFrozen = $null
    } | ConvertTo-Json | Set-Content (Join-Path $d 'result.json') -Encoding ascii
}
Add-Result 't1' 0 0 50 110 'a' 'passed'
Add-Result 't2' 0 0 40 140 'main' 'passed' -exclusive
Add-Result 't3' 10 150 200 260 'a' 'crashed'
Add-Result 't4' 100 140 180 300 'main' 'failed' -exclusive
# Starts at the period's end: outside its per-test figures, but its wait (270-300) is inside.
Add-Result 't5' 270 300 330 360 'main' 'passed' -exclusive

try {
    $p = & (Join-Path $repo 'tools\Get-TestThroughput.ps1') -DoneDir (Join-Path $tmp 'done') -From $t0 -To $t0.AddSeconds(300) -PassThru
} finally { }
Write-Host 'checks:'
Check ($p.Count -eq 1 -or $p -isnot [array]) 'one period'
$p = @($p)[0]
Check ($p.Tests -eq 4 -and $p.Slots -eq 'a,main') "four tests in slots a and main ($($p.Tests), $($p.Slots))"
Check ([Math]::Abs($p.ActiveH - 300 / 3600.0) -lt 0.01) "300 active seconds ($($p.ActiveH) h)"
Check ($p.ScriptBusyPct -eq 73) "script busy 73% ($($p.ScriptBusyPct))"
Check ($p.ScriptSecPerH -eq 4080) "4080 script-seconds per hour ($($p.ScriptSecPerH))"
Check ($p.TestsPerH -eq 48 -and $p.OrdinaryPerH -eq 24 -and $p.ExclusivePerH -eq 24) "48 tests per hour, 24 of each kind ($($p.TestsPerH))"
Check ($p.LoadMainMed -eq 40 -and $p.LoadCopyMed -eq 50) "loads: main 40, copy 50 ($($p.LoadMainMed), $($p.LoadCopyMed))"
Check ($p.ExclGapMed -eq 40 -and $p.ExclGaps -eq 1) "exclusive gap 40 s, one counted ($($p.ExclGapMed), $($p.ExclGaps))"
Check ($p.WaitOrdMed -eq 70 -and $p.WaitExclMed -eq 20) "queue waits: ordinary median 70, exclusive 20 ($($p.WaitOrdMed), $($p.WaitExclMed))"
Check ($p.BlockedExclMin -eq 0.5 -and $p.BlockedOtherMin -eq 0.2) "copy idle while t3 waited: 30 s during an exclusive script, 10 s otherwise ($($p.BlockedExclMin), $($p.BlockedOtherMin) min)"
Check ($p.Bad -eq 1 -and $p.Failed -eq 1 -and $p.LostSlotMin -eq 1.8 -and $p.LostMachineMin -eq 0) "t3's 110 s lost, t4 only failed ($($p.Bad), $($p.LostSlotMin))"
Check ($p.IdleQueuedExclMin -eq 1.0 -and $p.IdleQueuedOtherMin -eq 0.2) "copy idle with anything queued: t3's 40 s plus t5's 30 s, 60 s of it during exclusive scripts ($($p.IdleQueuedExclMin), $($p.IdleQueuedOtherMin) min)"

# t6: an ordinary request queued at 200 and still in queue\ at 300 (no result yet). It waits 200-300; copy a is idle
# from 260 (t3 ended), during t4's exclusive script: 40 s more blocked, 10 s more idle-queued (t5 waits from 270).
$id6 = '{0}_t6' -f $t0.AddSeconds(200).ToString('yyyyMMdd_HHmmss_fff')
New-Item -ItemType Directory -Force (Join-Path $tmp 'queue') | Out-Null
[ordered]@{ id = $id6; worker = 't6'; script = 'C:\x\t6.ps1'; exclusive = $false; highCap = $false } | ConvertTo-Json |
    Set-Content (Join-Path $tmp "queue\$id6.json") -Encoding ascii
$q = @(& (Join-Path $repo 'tools\Get-TestThroughput.ps1') -DoneDir (Join-Path $tmp 'done') -From $t0 -To $t0.AddSeconds(300) -Now $t0.AddSeconds(300) -PassThru)[0]
Check ($q.Tests -eq 4 -and [Math]::Abs($q.ActiveH - 300 / 3600.0) -lt 0.01) "a queued request adds no test and no active time ($($q.Tests), $($q.ActiveH) h)"
Check ($q.BlockedExclMin -eq 1.2 -and $q.BlockedOtherMin -eq 0.2) "t6 still queued: copy a blocked 30+40 s during exclusive scripts ($($q.BlockedExclMin), $($q.BlockedOtherMin) min)"
Check ($q.IdleQueuedExclMin -eq 1.2) "t6 still queued: idle with anything queued 70 s during exclusive scripts ($($q.IdleQueuedExclMin) min)"
$n = @(& (Join-Path $repo 'tools\Get-TestThroughput.ps1') -DoneDir (Join-Path $tmp 'done') -From $t0 -To $t0.AddSeconds(300) -Now $t0.AddSeconds(300) -NoPending -PassThru)[0]
Check ($n.BlockedExclMin -eq 0.5) "-NoPending leaves t6 out ($($n.BlockedExclMin) min)"

Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
if ($failures.Count) { Write-Host "$($failures.Count) check(s) failed"; exit 1 }
Write-Host 'all checks passed'
exit 0
