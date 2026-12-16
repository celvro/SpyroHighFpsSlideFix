# Which way Spyro turns when the keyboard asks for exactly the opposite direction (docs/findings/sliding-walking.md).
# Queue with -Level LS102, high caps -Exclusive -Main. Traces go to build\walkoff\.
param([string] $Caps = '30,60,144,320', [string] $Take = 'LS102_20261216_030000', [double] $To = 0)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\RegressionMeasures.ps1"

Install-RepoTake $take
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$out = Join-Path $RepoRoot ("build\walkoff\{0:yyyyMMdd_HHmmss}_reverse" -f (Get-Date))
New-Item -ItemType Directory -Force $out | Out-Null

# Every press from rest that asks for a turn within 3 deg of 180: its time, how far the facing is from the exact opposite, and the side.
function Get-Reversals([string] $path) {
    $rows = @(Import-Csv $path); $was = $true
    for ($i = 1; $i -lt $rows.Count; $i++) {
        if ($rows[$i].evt -notmatch '^x:.*/(-?[\d.]+);y:.*/(-?[\d.]+)$') { continue }
        $x = [double]$Matches[1]; $y = [double]$Matches[2]; $pressed = $x -ne 0 -or $y -ne 0
        if ($pressed -and -not $was) {
            # A row already holds its own frame's turn, so the facing is the last one at rest.
            $back = $i - 1; while ($back -gt 0 -and [double]$rows[$back].speed -gt 0) { $back-- }
            $yaw = [double]$rows[$back].yaw
            $target = [double]$rows[$i].cam_yaw + [Math]::Atan2($x, $y) * 180 / [Math]::PI
            $off = Get-AngleDiff ($target + 180) $yaw
            $end = $i; while ($end -lt $rows.Count - 1 -and [double]$rows[$end].t -lt [double]$rows[$i].t + 0.1) { $end++ }
            $side = if ((Get-AngleDiff ([double]$rows[$end].yaw) $yaw) -gt 0) { '+' } else { '-' }
            if ([Math]::Abs($off) -lt 3) { @{ t = [double]$rows[$i].t; off = -$off; side = $side } }
        }
        $was = $pressed
    }
}

$trim = @(if ($To -gt 0) { "to=$To" })
Write-Output "mode: $((& $probe -Quiet -Timeout 60 'mode replay actors=off' 2>&1) -join ' ')"
$runs = [ordered]@{}
foreach ($cap in @(30) + @($Caps -split ',' | ForEach-Object { [int]$_ })) {
    $text = (& $probe -Quiet -Timeout 240 replay "take=$Take" "cap=$cap" @trim 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -ne 0 -or $text -notmatch '(?m)trace=(.+?)\s*$') { Write-Output "replay at $cap failed: $text"; exit 1 }
    $path = $Matches[1]; if (-not [IO.Path]::IsPathRooted($path)) { $path = Join-Path $ProbeDir $path }
    $fps = if ($text -match 'fps=([\d.]+)') { $Matches[1] } else { '?' }
    $key = "$cap"; for ($n = 2; $runs.Contains($key); $n++) { $key = "$cap#$n" }
    Copy-Item $path (Join-Path $out "run$key.csv")
    $runs[$key] = @(Get-Reversals $path)
    Write-Output "cap ${cap}: $fps FPS reached, $($runs[$key].Count) reversals"
}

Write-Output "`nfacing minus the exact opposite of the key (deg), and the side he turns to"
Write-Output ('{0,7} {1}' -f 't', (($runs.Keys | ForEach-Object { '{0,14}' -f $_ }) -join ''))
$same = @{}
foreach ($r in $runs['30']) {
    $cells = foreach ($k in $runs.Keys) {
        $m = $runs[$k] | Where-Object { [Math]::Abs($_.t - $r.t) -lt 0.1 } | Select-Object -First 1
        if (-not $m) { '{0,14}' -f 'none'; continue }
        if ($m.side -eq $r.side) { $same[$k]++ }
        '{0,12} {1}' -f $m.off.ToString('0.00000', [Globalization.CultureInfo]::InvariantCulture), $m.side
    }
    Write-Output ('{0,7:0.00} {1}' -f $r.t, ($cells -join ''))
}
foreach ($k in $runs.Keys) { Write-Output "$k turns the side 30 FPS does in $([int]$same[$k]) of $($runs['30'].Count)" }
Write-Output "traces: $out"
if (-not $runs['30'].Count) { exit 1 }
exit 0