<#
.SYNOPSIS
    Stop distances from tools\tests\game\stop_distance.ps1's CSVs (cap<N>.csv in -Dir): per stop, the top
    speed, the braking distance and time (from the last frame at top speed after the release to standing
    still, so the three frames of input latency are left out), and the framerate. Writes stops.md.
#>
param([Parameter(Mandatory)] [string] $Dir)
$ErrorActionPreference = 'Stop'

function Hs($r) { [math]::Sqrt([double]$r.vx * [double]$r.vx + [double]$r.vy * [double]$r.vy) }

$lines = @('| cap | stop | fps | top speed | braking distance | braking time (s) | release to stop (units) |', '|---|---:|---:|---:|---:|---:|---:|')
$files = Get-ChildItem $Dir -Filter 'cap*.csv' | Sort-Object { [int]($_.BaseName -replace '\D', '') }
foreach ($file in $files) {
    $cap = $file.BaseName -replace '^cap', ''
    $rows = Import-Csv $file.FullName | ForEach-Object {
        [pscustomobject]@{ stop = [int]$_.stop; t = [double]$_.t; dt = [double]$_.dt; x = [double]$_.x; y = [double]$_.y
                           vx = [double]$_.vx; vy = [double]$_.vy; mode = [int]$_.mode; keys = $_.keys } }
    foreach ($g in ($rows | Group-Object stop)) {
        $r = @($g.Group)
        $fps = 1 / (($r | Where-Object { $_.dt -gt 0 } | Measure-Object dt -Average).Average)
        $top = ($r | ForEach-Object { Hs $_ } | Measure-Object -Maximum).Maximum
        $release = $r | Where-Object { $_.keys -ne 'W' } | Select-Object -First 1
        $after = @($r | Where-Object { $_.t -ge $release.t })
        $lastTop = $after | Where-Object { (Hs $_) -ge 0.995 * $top } | Select-Object -Last 1
        $still = $after | Where-Object { $_.t -gt $lastTop.t -and (Hs $_) -lt 0.01 } | Select-Object -First 1
        if ($still) {
            $brake = [math]::Sqrt(($still.x - $lastTop.x) * ($still.x - $lastTop.x) + ($still.y - $lastTop.y) * ($still.y - $lastTop.y))
            $time = $still.t - $lastTop.t
            $total = [math]::Sqrt(($still.x - $release.x) * ($still.x - $release.x) + ($still.y - $release.y) * ($still.y - $release.y))
            $lines += ('| {0} | {1} | {2:N1} | {3:N2} | {4:N2} | {5:N3} | {6:N2} |' -f $cap, $g.Name, $fps, $top, $brake, $time, $total)
        } else {
            $lines += ('| {0} | {1} | {2:N1} | {3:N2} | never stopped | | |' -f $cap, $g.Name, $fps, $top)
        }
    }
}
$lines | Set-Content (Join-Path $Dir 'stops.md') -Encoding ascii
$lines | ForEach-Object { Write-Host $_ }
