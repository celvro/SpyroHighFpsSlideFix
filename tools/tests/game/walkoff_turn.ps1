# Walk-offs from a standstill (docs/findings/sliding-walking.md): Spyro's yaw against 30 FPS over each one's first 0.5 s.
# Queue with -Level LS102, high caps -Exclusive -Main. Traces go to build\walkoff\.
param([string] $Caps = '30,144,320', [double] $Max = 2.0)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\RegressionMeasures.ps1"

$take = 'LS102_20261213_130000'
$starts = @(3.0, 6.6, 10.2, 13.8, 17.4, 21.0, 24.6, 28.2, 31.8, 35.4)
$labels = @('analog -0.048,0.895', 'key W (reversal)', 'analog 0.5,0.75', 'analog -0.5,0.75', 'key W+D', 'key S+A', 'analog 0.9,0.3', 'analog -0.9,-0.3', 'key S (reversal)', 'key D')
$windows = @($starts | ForEach-Object { , @($_, ($_ + 0.5)) })
$capList = @($Caps -split ',' | ForEach-Object { [int]$_ })

Install-RepoTake $take
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$out = Join-Path $RepoRoot ("build\walkoff\{0:yyyyMMdd_HHmmss}" -f (Get-Date))
New-Item -ItemType Directory -Force $out | Out-Null

Write-Output "mode: $((& $probe -Quiet -Timeout 60 'mode replay actors=off' 2>&1) -join ' ')"
$runs = [ordered]@{}
foreach ($cap in @(30) + $capList) {
    $text = (& $probe -Quiet -Timeout 240 replay "take=$take" "cap=$cap" 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($LASTEXITCODE -ne 0 -or $text -notmatch '(?m)trace=(.+?)\s*$') { Write-Output "replay at $cap failed: $text"; exit 1 }
    $path = $Matches[1]; if (-not [IO.Path]::IsPathRooted($path)) { $path = Join-Path $ProbeDir $path }
    $key = if ($runs.Contains("$cap")) { "${cap}b" } else { "$cap" }
    Copy-Item $path (Join-Path $out "run$key.csv")
    $runs[$key] = Import-SpyroTrace $path
    $t = $runs[$key].t
    Write-Output ("cap {0}: {1:0} FPS reached -> {2}" -f $cap, (($t.Count - 1) / ($t[$t.Count - 1] - $t[0])), (Split-Path -Leaf $path))
}

$ref = $runs['30']
Write-Output ''
Write-Output ('{0,-22} {1,8} {2,8} {3}' -f 'walk-off (t0)', 'turn@30', 'z@30', (($runs.Keys | Where-Object { $_ -ne '30' } | ForEach-Object { '{0,8}' -f "d$_" }) -join ' '))
$worst = @{}
$dead = 0
for ($w = 0; $w -lt $windows.Count; $w++) {
    $t0 = $starts[$w]
    $turn = Get-AngleDiff (Get-YawAt $ref ($t0 + 0.5)) (Get-YawAt $ref $t0)
    $z = (Get-PositionAt $ref ($t0 + 0.5))[2]
    $cells = foreach ($k in $runs.Keys) {
        if ($k -eq '30') { continue }
        $g = @(Get-YawGaps $ref $runs[$k] @(, $windows[$w]))[0].gap
        if ($null -eq $g) { $dead++; '{0,8}' -f '-'; continue }
        if ($null -eq $worst[$k] -or $g -gt $worst[$k]) { $worst[$k] = $g }
        '{0,8}' -f (Format-Num $g '0.0')
    }
    Write-Output ('{0,-22} {1,8} {2,8} {3}' -f "$($labels[$w]) ($t0)", (Format-Num $turn '0.0'), (Format-Num $z '0'), ($cells -join ' '))
}
Write-Output ''
$fail = $dead -gt 0
if ($dead) { Write-Output "FAIL: $dead walk-off(s) with no turn at 30 FPS or no overlap: the take did not drive Spyro" }
foreach ($k in $runs.Keys) {
    if ($k -eq '30') { continue }
    $gap = Get-MaxGap $ref $runs[$k] 0 (Get-TraceEnd $ref)
    $ts = $runs[$k].t; $long = 0.0
    foreach ($w in $windows) { for ($i = 1; $i -lt $ts.Count; $i++) { if ($ts[$i] -ge $w[0] -and $ts[$i] -le $w[1]) { $long = [Math]::Max($long, $ts[$i] - $ts[$i - 1]) } } }
    $pass = $null -ne $worst[$k] -and $worst[$k] -le $Max
    if (-not $pass -and $k -ne '30b') { $fail = $true }
    Write-Output ('{0,-5} worst yaw gap {1} deg (limit {2}), largest position gap {3} at {4} s, longest frame in a walk-off {5:0.0} ms {6}' -f $k, (Format-Num $worst[$k] '0.0'), $Max, (Format-Num $gap.gap '0.0'), (Format-Num $gap.at), ($long * 1000), $(if ($pass) { 'PASS' } else { 'FAIL' }))
}
Write-Output "traces: $out"
if ($fail) { exit 1 }
exit 0
