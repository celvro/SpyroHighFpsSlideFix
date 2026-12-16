# In-game check of the restart loop (docs/restart-loop.md). Queue: -Level LS102. Times the resume's steps, `settle` and travels, then
# compares trimmed replays (from= to=) with a full one. Exit 0 when they stay within -Tolerance units of it (or of full-vs-full noise).
param(
    [string] $Take = 'LS102_20261116_230304',
    [double] $From = 8,
    [double] $To = 19,
    [string] $Other = 'LS103',
    [double] $Tolerance = 5,
    [switch] $NoReplay
)
$ErrorActionPreference = 'Stop'
. "$PWD\tools\Config.ps1"
$probe = Join-Path $PWD 'tools\Invoke-Probe.ps1'
$fail = $false

function Invoke-Timed([string] $command, [double] $timeout = 120) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $text = (@(& $probe $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    $code = $LASTEXITCODE
    [pscustomobject] @{ seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1); text = $text; ok = ($code -eq 0) }
}

Write-Output "== resume steps in this launch's UE4SS.log"
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
Get-Content $log | Where-Object { $_ -match 'Console created|Event loop start|resume: |frontend: ' } |
    ForEach-Object { if ($_ -match '^\[\d{4}-\d\d-\d\d (\S+)\] (?:\[Lua\] \[SpyroFpsProbe\] )?(.*)$') { "  $($Matches[1].Substring(0, 12)) $($Matches[2])" } }

Write-Output "`n== settle"
$r = Invoke-Timed 'settle'
Write-Output "  settle on the level the coordinator settled: $($r.seconds) s ($($r.text))"
$here = ((& $probe state -Quiet) -split ' ' | Where-Object { $_ -like 'level=*' }) -replace 'level=', ''
foreach ($level in @($Other, $here)) {
    $t = Invoke-Timed "travel $level" 120
    Write-Output "  travel $level`: $($t.seconds) s ($($t.text))"
    if (-not $t.ok) { $fail = $true; continue }
    $s = Invoke-Timed "settle level=$level" 120
    Write-Output "  settle after it: $($s.seconds) s ($($s.text)); the old check needed >= 12 s"
    if (-not $s.ok) { $fail = $true }
}
if ($NoReplay) { exit [int] $fail }

Write-Output "`n== replay $Take at 30 FPS: full twice, then from=$From to=$To twice"
$traces = @{}
foreach ($kind in 'full1', 'full2', 'trim1', 'trim2') {
    $cmd = "replay take=$Take cap=30"
    if ($kind -like 'trim*') { $cmd += " from=$From to=$To" }
    $r = Invoke-Timed $cmd 300
    Write-Output "  $kind`: $($r.seconds) s wall ($($r.text))"
    if (-not $r.ok -or $r.text -notmatch 'trace=(.+\.csv)') { $fail = $true; continue }
    $traces[$kind] = $Matches[1]
}
$compare = Join-Path $PWD 'tools\Compare-ReplayTraces.ps1'
if ($traces.full1 -and $traces.full2) {
    $noise = & $compare -Reference $traces.full1 -Run $traces.full2 -From $From -To $To -PassThru
    Write-Output ("  full2 vs full1 over {0}-{1} s (noise): max {2:N2}, median {3:N2}" -f $From, $To, $noise.max, $noise.median)
    $limit = [Math]::Max($Tolerance, $noise.max + $Tolerance)
    foreach ($kind in 'trim1', 'trim2') {
        if (-not $traces[$kind]) { continue }
        $c = & $compare -Reference $traces.full1 -Run $traces[$kind] -From $From -To $To -PassThru
        Write-Output ("  {0} vs full1: {1} rows, max {2:N2} at {3:N2} s, median {4:N2}, final {5:N2}, speed diff {6:N1} (limit {7:N1})" -f `
            $kind, $c.rows, $c.max, $c.maxAt, $c.median, $c.final, $c.speedMax, $limit)
        if ($c.rows -lt 10 -or $c.max -gt $limit) { $fail = $true }
    }
}
if ($fail) { Write-Output 'FAIL'; exit 1 }
Write-Output 'PASS'
