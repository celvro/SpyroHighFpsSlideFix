<#
.SYNOPSIS
    Offline test of the game test coordinator's loop (tools\Coordinate-GameTests.ps1 -DryRun): slots in
    parallel, exclusive requests, old checkouts, results, timeouts, and Assert-GameFree per game folder.

.DESCRIPTION
    Never touches the game: the coordinator runs with -DryRun, a queue in a temp SPYRO_GAMETEST_DIR and two
    made-up copies ("a", "b") under a temp copies root. Each queued script records when it ran and what its
    environment said, sleeps, and exits with a given code. Exit code 0 when every check passes.

        powershell -File tools\tests\Test-Coordinator.ps1
#>
param([switch] $Keep)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("coordtest_{0}" -f (Get-Random))
$gt = Join-Path $tmp 'gametest'
$copies = Join-Path $tmp 'copies'
$log = Join-Path $tmp 'runs'
foreach ($d in "$gt\queue", $copies, $log, "$tmp\legacy\tools") { New-Item -ItemType Directory -Force $d | Out-Null }
$failures = New-Object System.Collections.Generic.List[string]
function Check([bool] $ok, [string] $what) {
    if ($ok) { Write-Host "  ok   $what" } else { Write-Host "  FAIL $what"; $failures.Add($what) }
}

# The test script every request runs: records start/end and the environment the coordinator gave it.
$script = Join-Path $tmp 'job.ps1'
@'
param([string] $Name, [int] $Sleep, [int] $Code, [string] $LogDir)
$start = Get-Date
Start-Sleep -Seconds $Sleep
[IO.File]::WriteAllText((Join-Path $LogDir "$Name.txt"), ("{0}|{1}|{2}|{3}|{4}" -f $start.ToString('o'), (Get-Date).ToString('o'), $env:SPYRO_GAME_DIR, $env:SPYRO_GAMETEST_SLOT, $env:SPYRO_GAMETEST_ID))
Write-Output "job $Name done"
exit $Code
'@ | Set-Content -LiteralPath $script -Encoding ascii
# A checkout whose tools predate game copies: no Get-GameProcesses in its Config.ps1.
'$GameDir = $env:SPYRO_GAME_DIR' | Set-Content (Join-Path $tmp 'legacy\tools\Config.ps1') -Encoding ascii

$n = 0
function Add-Request([string] $name, [int] $sleep, [int] $code, [switch] $exclusive, [string] $checkout = $repo, [int] $timeout = 60) {
    $script:n++
    $id = '{0:D3}_{1}' -f $script:n, $name
    [ordered]@{ id = $id; worker = $name; checkout = $checkout; script = $script
        arguments = @('-Name', $name, '-Sleep', "$sleep", '-Code', "$code", '-LogDir', $log)
        level = $null; timeout = $timeout; exclusive = [bool] $exclusive; created = (Get-Date -Format o)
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
Check ($runs.ex4.Slot -eq 'main') 'the exclusive request ran in main'
$others = 'p1', 'f2', 'p3', 'p5', 'old6' | ForEach-Object { $runs[$_] }
Check (-not ($others | Where-Object { Test-Overlap $_ $runs.ex4 })) 'nothing ran alongside the exclusive request'
Check ($runs.p5.Start -ge $runs.ex4.End) 'a request queued behind the exclusive one waited for it'
Check ($runs.old6.Slot -eq 'main' -and $res.old6.exclusive -eq $true) 'an old checkout runs exclusive, in main'
Check (-not ($others + $runs.ex4 | Where-Object { $_.Name -ne 'old6' -and (Test-Overlap $_ $runs.old6) })) 'nothing ran alongside the old checkout'
Check (-not (Test-Path "$gt\coordinator.json")) 'the heartbeat is gone after exit'
Check (@(Get-ChildItem "$gt\running" -Filter *.json).Count -eq 0 -and @(Get-ChildItem "$gt\queue" -Filter *.json).Count -eq 0) 'queue and running are empty'

# Assert-GameFree per game folder, against a heartbeat naming this very process (so it counts as alive).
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
