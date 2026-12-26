# tools/Test-Rules.ps1: while a game runs, its jobs take turns at idle priority (docs/findings/frame-rate-ceiling.md).
$ErrorActionPreference = 'Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\Test-Rules.ps1')).Replace("`r`n", "`n")
$failed = 0

# Runs the script's own Add-Job on eight short programs. Returns the most seen at once and their priorities.
function Measure-Jobs([string] $code, [bool] $game) {
    $start = $code.IndexOf('$jobs = [')
    $part = $code.Substring($start, $code.IndexOf('$ps = ') - $start) -replace '(?m)^\$gameRuns = .*$', "`$gameRuns = `$$game"
    $repo = $env:TEMP
    . ([scriptblock]::Create($part))
    $seen = 0; $idle = 0
    foreach ($n in 1..8) {
        Add-Job "job$n" 'ping' '-n 2 127.0.0.1'
        $running = @($jobs | Where-Object { -not $_.Process.HasExited })
        $seen = [Math]::Max($seen, $running.Count)
        if ($running.Count -and "$($running[-1].Process.PriorityClass)" -eq 'Idle') { $idle++ }
    }
    foreach ($j in $jobs) { $j.Process.WaitForExit() }
    [pscustomobject]@{ Most = $seen; Idle = $idle }
}
function Test-Gentle([string] $code) { $m = Measure-Jobs $code $true; $m.Most -le 3 -and $m.Idle -ge 7 }

if (-not (Test-Gentle $source)) { Write-Host 'FAIL the tests take the whole processor while a game runs'; $failed++ }
foreach ($b in @('{ 3 }', '{ 99 }'), @("= 'Idle'", "= 'Normal'")) {
    if (-not $source.Contains($b[0])) { Write-Host "FAIL text not found: $($b[0])"; $failed++; continue }
    if (Test-Gentle $source.Replace($b[0], $b[1])) { Write-Host "FAIL passes with the bug put back: $($b[1])"; $failed++ }
}
Write-Host "1 property, $failed failed"
exit [Math]::Min($failed, 1)
