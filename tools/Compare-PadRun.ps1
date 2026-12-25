<#
.SYNOPSIS
    Compares a pad session playback (tools/padtake.lua) with its recording, segment by segment.
.DESCRIPTION
    Reads pad_<id>_ref.csv (the recording's trace) and one pad_<id>_run<cap>_<stamp>.csv (a playback's
    trace) and prints, for every played segment, how far the character was from the recording at a few
    times, when the gap first passed 5, 25 and 100 units, the gap at the segment's end, and the frame rate
    the run reached. Both traces count time from the segment's start, so rows are matched by time.
.PARAMETER Id
    The session id (S_..., the part after pad_).
.PARAMETER Run
    The run trace; default the newest pad_<id>_run*.csv. Several runs: one table each.
.PARAMETER Dir
    Folder of the traces; default the deployed probe folder.
#>
param(
    [Parameter(Mandatory)] [string] $Id,
    [string[]] $Run,
    [string] $Dir = 'C:\Program Files (x86)\Steam\steamapps\common\Spyro Reignited Trilogy\Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Read-Trace([string] $path) {
    $segs = @{}
    foreach ($line in [IO.File]::ReadLines($path)) {
        if ($line -notmatch '^\d') { continue }
        $f = $line.Split(',')
        $s = [int]$f[0]
        if (-not $segs.ContainsKey($s)) { $segs[$s] = New-Object System.Collections.Generic.List[double[]] }
        $t = [double]::Parse($f[1], $inv)
        if ($segs[$s].Count -gt 0 -and $t -lt $segs[$s][$segs[$s].Count - 1][0]) { $segs[$s].Clear() }
        $segs[$s].Add([double[]]@([double]::Parse($f[1], $inv), [double]::Parse($f[2], $inv), [double]::Parse($f[3], $inv), [double]::Parse($f[4], $inv)))
    }
    return $segs
}

function At($rows, [double] $t) {
    $lo = 0; $hi = $rows.Count - 1
    if ($t -le $rows[0][0]) { return $rows[0] }
    while ($lo -lt $hi) { $mid = [int][Math]::Ceiling(($lo + $hi) / 2); if ($rows[$mid][0] -le $t) { $lo = $mid } else { $hi = $mid - 1 } }
    return $rows[$lo]
}

function Gap($a, $b) { [Math]::Sqrt(($a[1] - $b[1]) * ($a[1] - $b[1]) + ($a[2] - $b[2]) * ($a[2] - $b[2]) + ($a[3] - $b[3]) * ($a[3] - $b[3])) }

$ref = Read-Trace (Join-Path $Dir "pad_${Id}_ref.csv")
if (-not $Run) { $Run = @((Get-ChildItem $Dir -Filter "pad_${Id}_run*.csv" | Where-Object Name -notlike '*_near.csv' | Sort-Object LastWriteTime | Select-Object -Last 1).FullName) }
foreach ($r in $Run) {
    $path = if (Test-Path $r) { $r } else { Join-Path $Dir $r }
    $played = Read-Trace $path
    "== $(Split-Path $path -Leaf)"
    '{0,4} {1,7} {2,7} {3,7} {4,7} {5,7} {6,7} {7,7} {8,7} {9,7} {10,6}' -f 'seg', 'len', 'g@1s', 'g@3s', 'g@10s', 'end', '>5 at', '>25 at', '>100 at', 'refEnd', 'fps'
    foreach ($s in ($played.Keys | Sort-Object)) {
        if (-not $ref.ContainsKey($s)) { continue }
        $rr = $ref[$s]; $pr = $played[$s]
        $len = [Math]::Min($rr[$rr.Count - 1][0], $pr[$pr.Count - 1][0])
        $first = @{ 5 = $null; 25 = $null; 100 = $null }
        foreach ($p in $pr) {
            if ($p[0] -gt $len) { break }
            $g = Gap $p (At $rr $p[0])
            foreach ($k in 5, 25, 100) { if ($null -eq $first[$k] -and $g -gt $k) { $first[$k] = $p[0] } }
        }
        $g = { param($t) if ($t -gt $len) { '' } else { '{0:N1}' -f (Gap (At $pr $t) (At $rr $t)) } }
        $fps = if ($pr.Count -gt 1) { ($pr.Count - 1) / ($pr[$pr.Count - 1][0] - $pr[0][0]) } else { 0 }
        $endGap = Gap (At $pr $len) (At $rr $len)
        $refEnd = '{0:N1}' -f $rr[$rr.Count - 1][0]
        '{0,4} {1,7:N1} {2,7} {3,7} {4,7} {5,7:N1} {6,7} {7,7} {8,7} {9,7} {10,6:N0}' -f $s, $len, (& $g 1), (& $g 3), (& $g 10), $endGap,
            $(if ($null -ne $first[5]) { '{0:N2}' -f $first[5] } else { '-' }), $(if ($null -ne $first[25]) { '{0:N2}' -f $first[25] } else { '-' }),
            $(if ($null -ne $first[100]) { '{0:N2}' -f $first[100] } else { '-' }), $refEnd, $fps
    }
}


