<#
.SYNOPSIS
    Offline test of the game test coordinator's loop (tools\Coordinate-GameTests.ps1 -DryRun), with a queue and two
    made-up copies in a temp folder. Exit code 0 when every check passes. -Keep leaves the temp folder.
.EXAMPLE
    powershell -File tools\tests\Test-Coordinator.ps1
#>
param([switch] $Keep)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
# The checks play this checkout as the main one, from a worktree too.
$env:SPYRO_MAIN_REPO = $repo
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("coordtest_{0}" -f (Get-Random))
$gt = Join-Path $tmp 'gametest'
$copies = Join-Path $tmp 'copies'
$log = Join-Path $tmp 'runs'
foreach ($d in "$gt\queue", $copies, $log, "$tmp\legacy\tools") { New-Item -ItemType Directory -Force $d | Out-Null }
$failures = New-Object System.Collections.Generic.List[string]
function Check([bool] $ok, [string] $what) {
    if ($ok) { Write-Host "  ok   $what" } else { Write-Host "  FAIL $what"; $failures.Add($what) }
}

$script = Join-Path $tmp 'job.ps1'
@'
param([string] $Name, [int] $Sleep, [int] $Code, [string] $LogDir, [string] $Touch, [switch] $Clip)
$start = Get-Date
# -Touch: write the player's settings file, as a test must never do.
if ($Touch) { [IO.File]::WriteAllText($Touch, ([IO.File]::ReadAllText($Touch) -replace 'bUseVSync=True', 'bUseVSync=False')) }
Start-Sleep -Seconds $Sleep
[IO.File]::WriteAllText((Join-Path $LogDir "$Name.txt"), ("{0}|{1}|{2}|{3}|{4}" -f $start.ToString('o'), (Get-Date).ToString('o'), $env:SPYRO_GAME_DIR, $env:SPYRO_GAMETEST_SLOT, $env:SPYRO_GAMETEST_ID))
Write-Output "job $Name done"
exit $Code
'@ | Set-Content -LiteralPath $script -Encoding ascii
# A checkout whose tools predate game copies: no Get-GameProcesses in its Config.ps1.
'$GameDir = $env:SPYRO_GAME_DIR' | Set-Content (Join-Path $tmp 'legacy\tools\Config.ps1') -Encoding ascii

$n = 0
function Add-Request([string] $name, [int] $sleep, [int] $code, [switch] $exclusive, [string] $checkout = $repo, [int] $timeout = 60, [switch] $highCap, [string] $vsync, [string] $touch, [switch] $main, [int] $priority = -1, [int] $ageMinutes = -1, [switch] $clip) {
    $script:n++
    # -ageMinutes: a real-style id (queue time first) that many minutes old, so the request ages.
    $id = if ($ageMinutes -ge 0) { '{0:yyyyMMdd_HHmmss}_{1:D3}_{2}' -f (Get-Date).AddMinutes(-$ageMinutes), $script:n, $name } else { '{0:D3}_{1}' -f $script:n, $name }
    [ordered]@{ id = $id; worker = $name; checkout = $checkout; script = $script
        arguments = @('-Name', $name, '-Sleep', "$sleep", '-Code', "$code", '-LogDir', $log) + @(if ($touch) { '-Touch', $touch }) + @(if ($clip) { '-Clip' })
        level = $null; timeout = $timeout; exclusive = [bool] $exclusive; highCap = [bool] $highCap; vsync = $(if ($vsync) { $vsync } else { $null }); created = (Get-Date -Format o)
        main = [bool] $main; priority = $(if ($priority -ge 0) { $priority } else { $null })
    } | ConvertTo-Json | Set-Content (Join-Path "$gt\queue" "$id.json") -Encoding ascii
}
Add-Request 'p1' 5 0
Add-Request 'f2' 5 3
Add-Request 'p3' 5 0
Add-Request 'ex4' 3 0 -exclusive
Add-Request 'p5' 2 0
Add-Request 'old6' 2 0 -checkout (Join-Path $tmp 'legacy')
Add-Request 'to7' 30 0 -timeout 4

Write-Host "coordinator dry run in $tmp"
$env:SPYRO_GAMETEST_DIR = $gt
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -Copies 'a,b' -CopiesRoot $copies -GameProcess 'NoSuchProcessForTest' | ForEach-Object { Write-Host "    | $_" }
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
Write-Host ("coordinator exited after {0:N0} s" -f $sw.Elapsed.TotalSeconds)

function Get-Run([string] $name) {
    $f = Join-Path $log "$name.txt"
    if (-not (Test-Path $f)) { return $null }
    $p = (Get-Content $f -Raw).Trim().Split('|')
    [pscustomobject]@{ Name = $name; Start = [datetime]$p[0]; End = [datetime]$p[1]; GameDir = $p[2]; Slot = $p[3]; Id = $p[4] }
}
function Get-Result([string] $name) {
    $d = Get-ChildItem "$gt\done" -Directory | Where-Object { $_.Name -like "*_$name" } | Select-Object -First 1
    if ($d) { Get-Content (Join-Path $d.FullName 'result.json') -Raw | ConvertFrom-Json }
}
function Test-Overlap($a, $b) { $a -and $b -and $a.Start -lt $b.End -and $b.Start -lt $a.End }

$runs = @{}; foreach ($k in 'p1', 'f2', 'p3', 'ex4', 'p5', 'old6') { $runs[$k] = Get-Run $k }
$res = @{}; foreach ($k in 'p1', 'f2', 'p3', 'ex4', 'p5', 'old6', 'to7') { $res[$k] = Get-Result $k }

Write-Host 'checks:'
Check ($res.Values | Where-Object { $_ }).Count -eq 7 'every request has a result'
Check ($res.p1.status -eq 'passed' -and $res.f2.status -eq 'failed' -and $res.f2.exitCode -eq 3) 'passed / failed with the exit code'
Check ($res.to7.status -eq 'timeout') 'a script past its timeout is stopped (timeout)'
Check ((Test-Overlap $runs.p1 $runs.f2) -and (Test-Overlap $runs.p1 $runs.p3) -and (Test-Overlap $runs.f2 $runs.p3)) 'the first three ran at the same time'
Check (@($runs.p1, $runs.f2, $runs.p3 | ForEach-Object Slot | Sort-Object -Unique).Count -eq 3) 'each in its own slot'
foreach ($k in 'p1', 'f2', 'p3', 'ex4', 'p5', 'old6') {
    $r = $runs[$k]
    $want = if ($r.Slot -eq 'main') { $null } else { Join-Path $copies $r.Slot }
    $ok = if ($want) { $r.GameDir -eq $want } else { $r.GameDir -notlike "$copies*" }
    Check ($ok -and $res[$k].slot -eq $r.Slot -and $r.Id -eq $res[$k].id) "$k saw its slot's SPYRO_GAME_DIR and id ($($r.Slot): $($r.GameDir))"
}
Check ($res.ex4.preloaded -eq $true) 'the exclusive request loaded ahead (frozen batch mode)'
$others = 'p1', 'f2', 'p3', 'p5', 'old6' | ForEach-Object { $runs[$_] }
Check (-not ($others | Where-Object { Test-Overlap $_ $runs.ex4 })) 'nothing ran alongside the exclusive request'
Check ($runs.p5.Start -ge $runs.ex4.End) 'a request queued behind the exclusive one waited for it'
Check ($runs.old6.Slot -eq 'main' -and $res.old6.exclusive -eq $true) 'an old checkout runs exclusive, in main'
Check (-not ($others + $runs.ex4 | Where-Object { $_.Name -ne 'old6' -and (Test-Overlap $_ $runs.old6) })) 'nothing ran alongside the old checkout'
Check (-not (Test-Path "$gt\coordinator.json")) 'the heartbeat is gone after exit'
Check (@(Get-ChildItem "$gt\running" -Filter *.json).Count -eq 0 -and @(Get-ChildItem "$gt\queue" -Filter *.json).Count -eq 0) 'queue and running are empty'


# Hooks into running tests: a log read when a level comes up, and a picture that fails without a game.
$hookLog = Join-Path $copies 'a\Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$null = New-Item -ItemType Directory -Force (Split-Path $hookLog), "$gt\hooks"
[IO.File]::WriteAllText($hookLog, "x`r`ntravel: arrived in LS101 after 3 s`r`nin the first`r`ntravel: loading LS102 (game index 1)`r`ntravel: arrived in LS102 after 3 s`r`nin the second`r`n")
$until = (Get-Date).AddHours(1).ToString('o')
@{ id = 'hkLog'; action = 'log'; level = 'LS102'; test = 'hkA'; expires = $until } | ConvertTo-Json | Set-Content "$gt\hooks\hkLog.json" -Encoding ascii
@{ id = 'hkShot'; action = 'shot'; level = 'LS102'; test = 'hkA'; delay = 0; expires = $until } | ConvertTo-Json | Set-Content "$gt\hooks\hkShot.json" -Encoding ascii
@{ id = 'hkNever'; action = 'log'; level = 'LS333'; expires = $until } | ConvertTo-Json | Set-Content "$gt\hooks\hkNever.json" -Encoding ascii
Add-Request 'hkA' 5 0
$env:SPYRO_GAMETEST_DIR = $gt
try {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -Copies 'a' -CopiesRoot $copies -GameProcess 'NoSuchProcessForTest' | Out-Null
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$hookLines = if (Test-Path "$gt\hooks\done\hkLog\log.txt") { (Get-Content "$gt\hooks\done\hkLog\log.txt") -join '|' }
Check ($hookLines -like '*LS102 after 3 s|in the second') "hooks: the log of the level it asked for ($hookLines)"
Check (Test-Path "$gt\hooks\done\hkShot\result.json") 'hooks: a picture that can''t be taken still answers'
Check ((Get-Result 'hkA').status -eq 'passed') 'hooks: the test they look into passes'
Check ((Test-Path "$gt\hooks\hkNever.json") -and -not (Get-ChildItem "$gt\hooks\taken" -ErrorAction SilentlyContinue)) 'hooks: one whose level never came waits on'
# High-cap requests: ordinary ones leave main to them, and one runs at a time.
Add-Request 'o1' 6 0
Add-Request 'hc2' 8 0 -highCap
Add-Request 'hc3' 3 0 -highCap
Add-Request 'o4' 3 0
Add-Request 'o5' 3 0
$env:SPYRO_GAMETEST_DIR = $gt
try {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -Copies 'a,b' -CopiesRoot $copies -GameProcess 'NoSuchProcessForTest' | ForEach-Object { Write-Host "    | $_" }
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$h = @{}; foreach ($k in 'o1', 'hc2', 'hc3', 'o4', 'o5') { $h[$k] = Get-Run $k }
$hr = @{}; foreach ($k in 'o1', 'hc2', 'hc3', 'o4', 'o5') { $hr[$k] = Get-Result $k }
Check (@($hr.Values | Where-Object { $_.status -eq 'passed' }).Count -eq 5) 'high cap: every request passed'
Check ($h.o1.Slot -ne 'main') 'high cap: an ordinary request takes a copy before main'
Check ($h.hc2.Slot -eq 'main' -and $h.hc3.Slot -eq 'main' -and $hr.hc2.highCap -eq $true) 'high cap: high-cap requests run in main, marked in the result'
Check (Test-Overlap $h.hc2 $h.o1) 'high cap: a high-cap request runs alongside a copy''s test'
Check (-not (Test-Overlap $h.hc2 $h.hc3)) 'high cap: one high-cap request at a time'
Check ($h.o4.Start -lt $h.hc3.Start -and $h.o5.Start -lt $h.hc3.Start) 'high cap: requests behind a waiting high-cap one start in free copies'
Check ($h.o4.Slot -ne 'main' -and $h.o5.Slot -ne 'main') 'high cap: no ordinary request takes main from a waiting high-cap one'

# Frozen batch mode: exA and exB load ahead and wait frozen, then run one at a time; p waits for both.
function Invoke-Coordinator([string[]] $extra) {
    $env:SPYRO_GAMETEST_DIR = $gt
    try {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
            -DryRun -Poll 1 -Copies 'a,b' -CopiesRoot $copies -GameProcess 'NoSuchProcessForTest' @extra | ForEach-Object { Write-Host "    | $_"; "$_" }
    } finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
}
Add-Request 'bo1' 6 0
Add-Request 'exA' 3 0 -exclusive
Add-Request 'exB' 3 0 -exclusive
Add-Request 'bp' 2 0
$coordLog = @(Invoke-Coordinator @('-Once'))
$b = @{}; foreach ($k in 'bo1', 'exA', 'exB', 'bp') { $b[$k] = Get-Run $k }
$br = @{}; foreach ($k in 'bo1', 'exA', 'exB', 'bp') { $br[$k] = Get-Result $k }
Check (@($br.Values | Where-Object { $_.status -eq 'passed' }).Count -eq 4) 'batch: every request passed'
Check ($br.exA.preloaded -and $br.exB.preloaded -and -not $br.bo1.preloaded) 'batch: exclusive requests load ahead, ordinary ones do not'
Check ($br.exA.slot -ne $br.exB.slot -and $br.exA.slot -ne $br.bo1.slot) 'batch: each loads in a slot of its own'
Check ([datetime] $br.exB.started -lt $b.exA.Start) 'batch: the second exclusive request was loading before the first one''s script started'
Check ($br.exA.waitedFrozen -gt 0 -and $br.exB.waitedFrozen -gt $br.exA.waitedFrozen) 'batch: both waited frozen, the second longer'
Check (-not (Test-Overlap $b.exA $b.exB) -and -not (Test-Overlap $b.exA $b.bo1) -and -not (Test-Overlap $b.exB $b.bo1)) 'batch: no two scripts overlap'
Check ($b.exA.Start -lt $b.exB.Start) 'batch: thawed in queue order'
Check ($b.bp.Start -ge $b.exB.End) 'batch: an ordinary request behind them waits for both'
Check (@($coordLog | Where-Object { $_ -match "froze the game in slot $($br.exB.slot)" }).Count -ge 1 -and @($coordLog | Where-Object { $_ -match "thawed the game in slot $($br.exB.slot)" }).Count -ge 1) 'batch: the waiting game is frozen, then thawed'
Check (@($coordLog | Where-Object { $_ -match 'froze the game in slot' }).Count -eq @($coordLog | Where-Object { $_ -match 'thawed the game in slot' }).Count) 'batch: every freeze has its thaw'

# Stopping while a test waits loaded: it goes back to the queue, frozen games are thawed.
Add-Request 'exC' 8 0 -exclusive
Add-Request 'exD' 2 0 -exclusive
$env:SPYRO_GAMETEST_DIR = $gt
$stopLog = Join-Path $tmp 'stop.log'
try {
    $cp = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $repo 'tools\Coordinate-GameTests.ps1')`"",
        '-DryRun', '-Poll', '1', '-Copies', 'a,b', '-CopiesRoot', "`"$copies`"", '-GameProcess', 'NoSuchProcessForTest') -RedirectStandardOutput $stopLog -PassThru -WindowStyle Hidden
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline -and -not ((Test-Path "$gt\running\*_exC.json.go") -and (Test-Path "$gt\running\*_exD.json.ready"))) { Start-Sleep -Milliseconds 300 }
Start-Sleep -Seconds 2   # the coordinator writes the heartbeat after freezing
$hbDuring = try { Get-Content "$gt\coordinator.json" -Raw | ConvertFrom-Json } catch { $null }
[IO.File]::WriteAllText("$gt\stop", '')
if (-not $cp.WaitForExit(60000)) { Stop-Process -Id $cp.Id -Force }
$sl = Get-Content $stopLog -Raw
Check ($hbDuring -and @($hbDuring.slots | Where-Object { $_.phase -eq 'ready' -and $_.frozen }).Count -ge 1) 'stop: the heartbeat shows a loaded slot as frozen'
Check ((Get-Result 'exC').status -eq 'passed') 'stop: the running exclusive test finishes'
Check ((Test-Path "$gt\queue\*_exD.json") -and -not (Get-Result 'exD') -and -not (Get-Run 'exD')) 'stop: the waiting one goes back to the queue, unrun'
Check (([regex]::Matches($sl, 'froze the game in slot')).Count -eq ([regex]::Matches($sl, 'thawed the game in slot')).Count) 'stop: nothing left frozen'
Check (-not (Test-Path "$gt\coordinator.json") -and @(Get-ChildItem "$gt\running" -ErrorAction SilentlyContinue).Count -eq 0) 'stop: heartbeat gone, running\ empty'
Remove-Item "$gt\queue\*_exD.json", "$gt\stop" -ErrorAction SilentlyContinue

# Head-of-line blocking: mA and mB must run in main; cX and cY load in copies meanwhile; mB still goes first; oZ waits for all.
Add-Request 'mA' 5 0 -exclusive -main -priority 300
Add-Request 'mB' 2 0 -exclusive -main -priority 300
Add-Request 'cX' 2 0 -exclusive
Add-Request 'cY' 2 0 -exclusive
Add-Request 'oZ' 1 0
$null = Invoke-Coordinator @('-Once')
$m = @{}; $mr = @{}; foreach ($k in 'mA', 'mB', 'cX', 'cY', 'oZ') { $m[$k] = Get-Run $k; $mr[$k] = Get-Result $k }
Check (@($mr.Values | Where-Object { $_.status -eq 'passed' }).Count -eq 5) 'head-of-line: every request passed'
Check ($m.mA.Slot -eq 'main' -and $m.mB.Slot -eq 'main') 'head-of-line: tests that need main run in main'
Check ($m.cX.Slot -and $m.cX.Slot -ne 'main' -and $m.cY.Slot -and $m.cY.Slot -ne 'main') 'head-of-line: the others load in copies, leaving main to the ones that need it'
Check ($mr.cX.started -and $mr.cY.started -and [datetime] $mr.cX.started -lt $m.mA.End -and [datetime] $mr.cY.started -lt $m.mA.End) 'head-of-line: they load while main is busy (the waiting main test does not stop the scan)'
Check ($m.mB.Start -lt $m.cX.Start -and $m.mB.Start -lt $m.cY.Start) 'head-of-line: the higher-priority main test still goes before them'
$ex = @($m.mA, $m.mB, $m.cX, $m.cY, $m.oZ)
Check (-not ($ex | Where-Object { $x = $_; $ex | Where-Object { $_ -ne $x -and (Test-Overlap $_ $x) } })) 'head-of-line: no two scripts overlap'
Check ($m.oZ.Start -ge (@($m.mA, $m.mB, $m.cX, $m.cY | ForEach-Object End | Sort-Object -Descending)[0])) 'head-of-line: the ordinary request waits for them all'

# Priority over a loaded test: oH (300) starts in a free copy although eL waits loaded; oL (0) waits for eL.
Add-Request 'pB' 6 0
Add-Request 'eL' 1 0 -exclusive
$env:SPYRO_GAMETEST_DIR = $gt
$prLog = Join-Path $tmp 'prio.log'
try {
    $cp = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $repo 'tools\Coordinate-GameTests.ps1')`"",
        '-DryRun', '-Once', '-Poll', '1', '-Copies', 'a,b', '-CopiesRoot', "`"$copies`"", '-GameProcess', 'NoSuchProcessForTest') -RedirectStandardOutput $prLog -PassThru -WindowStyle Hidden
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline -and -not (Test-Path "$gt\running\*_eL.json.ready")) { Start-Sleep -Milliseconds 200 }
Add-Request 'oH' 1 0 -priority 300
Add-Request 'oL' 1 0
if (-not $cp.WaitForExit(90000)) { Stop-Process -Id $cp.Id -Force }
$p = @{}; $pr = @{}; foreach ($k in 'pB', 'eL', 'oH', 'oL') { $p[$k] = Get-Run $k; $pr[$k] = Get-Result $k }
Check (@($pr.Values | Where-Object { $_.status -eq 'passed' }).Count -eq 4) 'priority: every request passed'
Check ($p.oH.Start -lt $p.eL.Start -and $p.oH.Slot -ne $pr.eL.slot) 'priority: a higher-priority ordinary request runs before a loaded lower-priority exclusive one'
Check (-not (Test-Overlap $p.eL $p.oH) -and -not (Test-Overlap $p.eL $p.pB)) 'priority: the exclusive one still runs alone'
Check ($p.oL.Start -ge $p.eL.End) 'priority: an ordinary request of its priority still waits for it'

# Aging: a waiting request gains priority up to 300 (Get-AgedPriority).
$saved = $env:SPYRO_GAMETEST_DIR; $env:SPYRO_GAMETEST_DIR = $gt
try { . (Join-Path $repo 'tools\Config.ps1'); . (Join-Path $repo 'tools\GameTest.ps1') } finally { $env:SPYRO_GAMETEST_DIR = $saved }
$t0 = Get-Date '2026-12-14T00:00:00'
Check ((Get-AgedPriority 0 '20261213_220000_x' $t0) -eq 300) 'aging: priority 0 queued two hours ago is at the cap (300)'
Check ((Get-AgedPriority 0 '20261213_234000_x' $t0) -eq 100) 'aging: twenty minutes add 100'
Check ((Get-AgedPriority 250 '20261213_234000_x' $t0) -eq 300) 'aging: it stops at the cap'
Check ((Get-AgedPriority 310 '20261213_220000_x' $t0) -eq 310) 'aging: a priority above the cap is unchanged'
Check ((Get-AgedPriority 0 '007_plain' $t0) -eq 0) 'aging: an id without a queue time does not age'
Check ((Get-AgedPriority 0 '20261214_001000_x' $t0) -eq 0) 'aging: a queue time in the future adds nothing'
# One slot, so the queue order is the run order: agHi, agOld (aged to 300), agNew300, agMid.
Add-Request 'agMid' 1 0 -ageMinutes 20
Add-Request 'agNew300' 1 0 -ageMinutes 0 -priority 300
Add-Request 'agOld' 1 0 -ageMinutes 90
Add-Request 'agHi' 1 0 -ageMinutes 0 -priority 310
$env:SPYRO_GAMETEST_DIR = $gt
try {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -GameProcess 'NoSuchProcessForTest' | Out-Null
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$ag = @('agHi', 'agOld', 'agNew300', 'agMid' | ForEach-Object { Get-Run $_ })
Check (@($ag | Where-Object { $_ }).Count -eq 4) 'aging: every request ran'
$order = @($ag | Where-Object { $_ } | Sort-Object Start | ForEach-Object Name) -join ','
Check ($order -eq 'agHi,agOld,agNew300,agMid') "aging: an old priority-0 request goes before a fresh 300 but after a 310 (order: $order)"

# Video: the test waits for every slot, the copies' games are closed, and it runs alone in main.
Add-Request 'vxA' 4 0 -exclusive
Add-Request 'videoV' 2 0 -exclusive
Add-Request 'vxB' 2 0 -exclusive
Add-Request 'voC' 1 0
$env:SPYRO_GAMETEST_DIR = $gt
try {
    $vout = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -Copies 'a,b' -CopiesRoot $copies -GameProcess 'NoSuchProcessForTest' | ForEach-Object { "$_" })
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$v = @{}; $vr = @{}; foreach ($k in 'vxA', 'videoV', 'vxB', 'voC') { $v[$k] = Get-Run $k; $vr[$k] = Get-Result $k }
Check (@($vr.Values | Where-Object { $_.status -eq 'passed' }).Count -eq 4) 'video: every request passed'
Check ($vr.videoV.slot -eq 'main') "video: the clip test runs in main (slot: $($vr.videoV.slot))"
Check (-not ($v.Keys | Where-Object { $_ -ne 'videoV' } | Where-Object { Test-Overlap $v[$_] $v.videoV })) 'video: nothing runs beside it'
$closeAt = [array]::FindIndex([string[]]$vout, [Predicate[string]]{ param($l) $l -match 'would close the game in slot a' })
$startAt = [array]::FindIndex([string[]]$vout, [Predicate[string]]{ param($l) $l -match 'videoV.*->' })
Check ($closeAt -ge 0 -and $startAt -gt $closeAt) "video: the copies' games are closed before it starts (close line $closeAt, start line $startAt)"
Check ($v.vxB.Start -ge $v.videoV.End) 'video: the exclusive request behind it waits for it'

# The player's own session: ahead of loaded tests, alone, after a game they have open is closed; dropped when nobody waits.
function Set-ByHand([string] $name, [int] $waiter) {
    $file = Get-ChildItem "$gt\queue" -Filter "*_$name.json" | Select-Object -First 1
    $j = Get-Content $file.FullName -Raw | ConvertFrom-Json
    $j | Add-Member byHand $true -Force; $j | Add-Member waiter $waiter -Force; $j.priority = 2000; $j.exclusive = $true; $j.main = $true
    $j | ConvertTo-Json | Set-Content $file.FullName -Encoding ascii
}
Copy-Item "$env:SystemRoot\System32\PING.EXE" "$tmp\HandStandIn.exe"
$standIn = Start-Process "$tmp\HandStandIn.exe" -ArgumentList '-n 9 127.0.0.1' -WindowStyle Hidden -PassThru
Add-Request 'bhA' 2 0
Add-Request 'bhX' 1 0 -exclusive
Add-Request 'bhMe' 2 0 -timeout 2000
Add-Request 'bhGone' 1 0
Set-ByHand 'bhMe' $PID
Set-ByHand 'bhGone' 999999
$env:SPYRO_GAMETEST_DIR = $gt
try {
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -Copies 'a,b' -CopiesRoot $copies -GameProcess 'HandStandIn'
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$bh = @{}; foreach ($k in 'bhA', 'bhX', 'bhMe', 'bhGone') { $bh[$k] = Get-Run $k }
Check ($bh.bhMe -and $bh.bhMe.Slot -eq 'main' -and (Get-Result 'bhMe').status -eq 'passed') 'by hand: runs in the main game'
Check ($standIn.HasExited -and $bh.bhMe.Start -ge $standIn.ExitTime) 'by hand: waits for a game that is open'
Check ($bh.bhA.Start -ge $bh.bhMe.End -and $bh.bhX.Start -ge $bh.bhMe.End) 'by hand: every other test waits for it'
Check (-not $bh.bhGone -and -not (Get-ChildItem "$gt\queue" -Filter '*_bhGone.json')) 'by hand: a session nobody waits for is dropped'

# For copies only: two of them with one copy take turns in it although the main game is free.
Add-Request 'coA' 2 0
Add-Request 'coB' 2 0
foreach ($k in 'coA', 'coB') {
    $file = Get-ChildItem "$gt\queue" -Filter "*_$k.json" | Select-Object -First 1
    $j = Get-Content $file.FullName -Raw | ConvertFrom-Json
    $j | Add-Member copy $true -Force
    $j | ConvertTo-Json | Set-Content $file.FullName -Encoding ascii
}
$env:SPYRO_GAMETEST_DIR = $gt
try {
    $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -Copies 'a' -CopiesRoot $copies
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
Check ((Get-Run 'coA').Slot -eq 'a' -and (Get-Run 'coB').Slot -eq 'a') 'copy only: waits for a copy instead of taking the main game'

# Drained: the main game a test ran in is closed; after a fix-off test main's mods go back in, without a restart.
function Invoke-OneSlot([string] $name, [string[]] $fixOff) {
    Add-Request $name 1 0
    $file = Get-ChildItem "$gt\queue" -Filter "*_$name.json" | Select-Object -First 1
    $j = Get-Content $file.FullName -Raw | ConvertFrom-Json
    $j | Add-Member -NotePropertyName fixOff -NotePropertyValue $fixOff -Force
    $j | ConvertTo-Json | Set-Content $file.FullName -Encoding ascii
    $env:SPYRO_GAMETEST_DIR = $gt
    try {
        @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
            -DryRun -Once -Poll 1 -GameProcess 'NoSuchProcessForTest' | ForEach-Object { "$_" })
    } finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
}
$plain = Invoke-OneSlot 'dr1' @()
$off = Invoke-OneSlot 'dr2' @('FIX_STEP_UP')
$closeAt = [array]::FindIndex([string[]]$plain, [Predicate[string]]{ param($l) $l -match 'would close the game in slot main' })
$doneAt = [array]::FindIndex([string[]]$plain, [Predicate[string]]{ param($l) $l -match 'dr1 passed' })
Check ($closeAt -gt $doneAt -and $doneAt -ge 0) 'drained: the main game a test ran in is closed after it'
Check (-not ($plain -match 'would deploy|putting the main checkout')) 'drained: main''s own test leaves the mods as they are'
Check (@($off -match 'putting the main checkout''s mods back').Count -eq 1 -and @($off -match 'would deploy').Count -eq 1) 'drained: after a fix-off test main''s mods are deployed again'
Check (-not ($off -match 'would restart .* with .* deployed' | Where-Object { [array]::IndexOf([string[]]$off, $_) -gt [array]::FindIndex([string[]]$off, [Predicate[string]]{ param($l) $l -match 'dr2 passed' }) })) 'drained: the redeploy does not start the game again'

# A script's own -Clip switch counts as video. The names avoid "video", so only the switch can match.
Add-Request 'kipA' 2 0 -clip
Add-Request 'koB' 2 0
Add-Request 'koC' 2 0
$env:SPYRO_GAMETEST_DIR = $gt
try {
    $null = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'tools\Coordinate-GameTests.ps1') `
        -DryRun -Once -Poll 1 -Copies 'a,b' -CopiesRoot $copies -GameProcess 'NoSuchProcessForTest' | ForEach-Object { "$_" })
} finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$k = @{}; foreach ($kn in 'kipA', 'koB', 'koC') { $k[$kn] = Get-Run $kn }
Check ((Get-Result 'kipA').slot -eq 'main') "clip switch: a -Clip request runs in main (slot: $((Get-Result 'kipA').slot))"
Check (-not ($k.Keys | Where-Object { $_ -ne 'kipA' -and $k[$_] } | Where-Object { Test-Overlap $k[$_] $k.kipA })) 'clip switch: nothing runs beside it'

# Vsync, shadows and the player's settings. Each slot has its own settings file ({slot}); wr4 writes main's.
$iniText = "[/Script/Engine.GameUserSettings]`r`nbUseVSync=True`r`nFrameRateLimit=320.000000`r`n"
foreach ($s in 'main', 'a', 'b') { [IO.File]::WriteAllText((Join-Path $tmp "GameUserSettings_$s.ini"), $iniText) }
Add-Request 'vs1' 1 0
Add-Request 'vs2' 1 0 -vsync on
Add-Request 'vs3' 1 0 -vsync off
$env:SPYRO_GAMETEST_USERSETTINGS = Join-Path $tmp 'GameUserSettings_{slot}.ini'
try { $null = Invoke-Coordinator @('-Once') } finally { Remove-Item Env:\SPYRO_GAMETEST_USERSETTINGS }
$v = @{}; foreach ($k in 'vs1', 'vs2', 'vs3') { $v[$k] = Get-Result $k }
Check ($v.vs1.vsync -eq 'off' -and $v.vs3.vsync -eq 'off' -and $v.vs2.vsync -eq 'on') 'vsync: off unless the request asks for on, recorded in the result'
Check (@($v.vs1, $v.vs2, $v.vs3 | Where-Object { $_.vsyncSet -eq 'dry run' -and $_.status -eq 'passed' -and -not $_.settingsChanged }).Count -eq 3) 'vsync: set before the script (dry run), settings untouched'
Check (@($v.vs1, $v.vs2, $v.vs3 | Where-Object { $_.shadows -eq 'off' -and $_.shadowsSet -eq 'dry run' }).Count -eq 3) 'shadows: off in every test, set before the script (dry run), recorded in the result'
Add-Request 'wr4' 1 0 -touch (Join-Path $tmp 'GameUserSettings_main.ini') -exclusive
$env:SPYRO_GAMETEST_USERSETTINGS = Join-Path $tmp 'GameUserSettings_{slot}.ini'
try { $null = Invoke-Coordinator @('-Once', '-PreloadMax', '0') } finally { Remove-Item Env:\SPYRO_GAMETEST_USERSETTINGS }
$v.wr4 = Get-Result 'wr4'
Check ($v.wr4.slot -eq 'main' -and $v.wr4.status -eq 'failed' -and $v.wr4.note -match 'GameUserSettings' -and "$($v.wr4.settingsChanged)" -match 'bUseVSync: True -> False') 'settings: a test that writes GameUserSettings.ini fails, the change is named'
Check ([IO.File]::ReadAllText((Join-Path $tmp 'GameUserSettings_main.ini')) -eq $iniText) 'settings: the file is put back'

# CPU placement beside a high-cap test.
Add-Request 'po1' 7 0
Add-Request 'hp2' 4 0 -highCap
$placeLog = @(Invoke-Coordinator @('-Once', '-CopyAffinity', 'E', '-CopyPriority', 'BelowNormal', '-HighCapAffinity', 'P'))
$pl = @{}; foreach ($k in 'po1', 'hp2') { $pl[$k] = Get-Result $k }
$moves = @($placeLog | Where-Object { $_ -match 'placement: slot (\S+) -> (\S+)' } | ForEach-Object { "$($Matches[1])>$($Matches[2])" })
Check (@($pl.Values | Where-Object { $_.status -eq 'passed' }).Count -eq 2) 'placement: both requests passed'
Check ($moves -contains 'main>highcap' -and $moves -contains 'a>copy' -and $moves -contains 'b>copy') 'placement: the high-cap game gets the highcap placement, every other slot the copy one'
Check ($moves -contains 'main>default' -and $moves -contains 'a>default' -and $moves -contains 'b>default') 'placement: put back on the default when the high-cap test ends'
Check ($moves.Count -eq 6) "placement: each change logged once ($($moves -join ', '))"
Check (-not ($placeLog | Where-Object { $_ -match 'placement failed|Bad affinity|Could not read' })) 'placement: P and E resolve on this CPU'
Check ($pl.hp2.arguments -contains '-Sleep' -and $pl.hp2.PSObject.Properties['level']) 'result.json carries the request''s arguments and level'
Check ((@($pl.hp2.coordinatorSlots) -join ',') -eq 'main,a,b') "result.json names the coordinator's slots ($(@($pl.hp2.coordinatorSlots) -join ','))"

# Assert-GameFree per game folder; the heartbeat names this process, so it counts as alive.
$hbScript = Join-Path $tmp 'assert.ps1'
@"
`$ErrorActionPreference = 'Stop'
. '$repo\tools\Config.ps1'
. '$repo\tools\GameTest.ps1'
`$me = Get-Process -Id `$PID
Write-JsonAtomic (Get-GameTestPath 'coordinator.json') ([ordered]@{ pid = `$PID; processStart = `$me.StartTime.ToString('o'); state = 'testing'; current = 'T1'
    slots = @([ordered]@{ name = 'main'; gameDir = `$InstallDir; current = 'T1' }, [ordered]@{ name = 'a'; gameDir = '$copies\a'; current = `$null }) })
function Try-It([string] `$dir, [string] `$id, [switch] `$IdleOk) {
    `$env:SPYRO_GAME_DIR = `$dir; `$env:SPYRO_GAMETEST_ID = `$id
    . '$repo\tools\Config.ps1'
    try { Assert-GameFree 'x' -IdleOk:`$IdleOk; 'free' } catch { 'refused' }
}
'main/T1 ' + (Try-It `$InstallDir 'T1')
'main/none ' + (Try-It `$InstallDir '')
'a/idle ' + (Try-It '$copies\a' '')
'a/idleok ' + (Try-It '$copies\a' '' -IdleOk)
'other ' + (Try-It '$tmp\elsewhere' '')
Remove-Item (Get-GameTestPath 'coordinator.json')
"@ | Set-Content $hbScript -Encoding ascii
$env:SPYRO_GAMETEST_DIR = Join-Path $tmp 'gt2'
New-Item -ItemType Directory -Force $env:SPYRO_GAMETEST_DIR | Out-Null
try { $answers = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hbScript) } finally { Remove-Item Env:\SPYRO_GAMETEST_DIR }
$a = @{}; foreach ($l in $answers) { $k, $v = "$l".Split(' ', 2); $a[$k] = $v }
Check ($a['main/T1'] -eq 'free') 'Assert-GameFree: the running test may use its own slot'
Check ($a['main/none'] -eq 'refused') 'Assert-GameFree: anyone else is refused a busy slot'
Check ($a['a/idle'] -eq 'refused' -and $a['a/idleok'] -eq 'free') 'Assert-GameFree: an idle slot refuses deploys, lets Invoke-Probe through'
Check ($a['other'] -eq 'free') 'Assert-GameFree: a game folder outside the slots is free'

if (-not $Keep) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
if ($failures.Count) { Write-Host "$($failures.Count) check(s) failed"; exit 1 }
Write-Host 'all checks passed'
exit 0
