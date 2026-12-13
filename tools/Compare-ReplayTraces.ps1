<#
.SYNOPSIS
    Spyro's gap between two replay traces over a time window: the check that a trimmed replay
    (replay ... from= to=) plays its part of a take like the full replay does.

.DESCRIPTION
    Both files are replay traces (replay_<take>_run<cap>_<stamp>.csv, or the recording's _ref.csv):
    t,dt,x,y,z,yaw,vx,vy,vz,speed,... with t the take's clock, so a trimmed run's rows line up with the
    full run's. For every row of -Run inside [-From, -To] the -Reference position is interpolated at the
    same t and the 3D gap taken. Prints one line: rows, max gap (and when), median gap, final gap, max
    speed difference. -PassThru returns the numbers instead.

.EXAMPLE
    .\tools\Compare-ReplayTraces.ps1 -Reference full.csv -Run trimmed.csv -From 8 -To 19
#>
param(
    [Parameter(Mandatory)] [string] $Reference,
    [Parameter(Mandatory)] [string] $Run,
    [double] $From = 0,
    [double] $To = [double]::MaxValue,
    [switch] $PassThru
)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Read-Trace([string] $path) {
    $rows = [Collections.Generic.List[double[]]]::new()
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    $reader = New-Object IO.StreamReader($fs)
    try {
        $null = $reader.ReadLine()
        while ($null -ne ($line = $reader.ReadLine())) {
            $c = $line.Split(',', 11)
            if ($c.Count -lt 10) { continue }
            $rows.Add([double[]] @([double]::Parse($c[0], $inv), [double]::Parse($c[2], $inv), [double]::Parse($c[3], $inv),
                [double]::Parse($c[4], $inv), [double]::Parse($c[9], $inv)))
        }
    } finally { $reader.Close() }
    $rows
}

$refRows = Read-Trace $Reference
$runRows = Read-Trace $Run
$gaps = [Collections.Generic.List[double]]::new()
$max = 0.0; $maxAt = $null; $final = $null; $speedMax = 0.0
$j = 0
foreach ($r in $runRows) {
    $t = $r[0]
    if ($t -lt $From - 1e-4 -or $t -gt $To + 1e-4) { continue }
    if ($t -lt $refRows[0][0] - 1e-4 -or $t -gt $refRows[$refRows.Count - 1][0] + 1e-4) { continue }
    while ($j + 2 -lt $refRows.Count -and $refRows[$j + 1][0] -le $t) { $j++ }
    $a = $refRows[$j]; $b = $refRows[[Math]::Min($j + 1, $refRows.Count - 1)]
    $f = if ($b[0] -gt $a[0]) { [Math]::Min(1, [Math]::Max(0, ($t - $a[0]) / ($b[0] - $a[0]))) } else { 0 }
    $d = 0.0
    for ($k = 1; $k -le 3; $k++) { $v = $r[$k] - ($a[$k] + ($b[$k] - $a[$k]) * $f); $d += $v * $v }
    $d = [Math]::Sqrt($d)
    $gaps.Add($d); $final = $d
    if ($d -gt $max) { $max = $d; $maxAt = $t }
    $ds = [Math]::Abs($r[4] - ($a[4] + ($b[4] - $a[4]) * $f))
    if ($ds -gt $speedMax) { $speedMax = $ds }
}
$sorted = $gaps.ToArray(); [Array]::Sort($sorted)
$median = if ($sorted.Count) { $sorted[[int][Math]::Floor($sorted.Count / 2)] } else { $null }
$result = [pscustomobject] @{ rows = $gaps.Count; max = $max; maxAt = $maxAt; median = $median; final = $final; speedMax = $speedMax }
if ($PassThru) { return $result }
if (-not $gaps.Count) { "no rows of the run inside $From..$To overlap the reference"; return }
"{0} rows {1:N2}-{2:N2} s: max gap {3:N2} at {4:N2} s, median {5:N2}, final {6:N2}, max speed diff {7:N1}" -f `
    $gaps.Count, $From, [Math]::Min($To, $runRows[$runRows.Count - 1][0]), $max, $maxAt, $median, $final, $speedMax
