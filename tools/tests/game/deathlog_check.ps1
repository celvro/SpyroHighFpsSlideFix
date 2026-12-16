# In-game check of the replay death log (docs/defeat-matrix.md): replays each take and prints its death lines. Queue: -Level LS213 -Timeout 300
param([string] $Takes = 'LS213_20261119_150914,LS213_20261119_145814', [int] $Cap = 30)
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$allOn = $true; $total = 0
foreach ($take in $Takes.Split(',')) {
    $since = Get-Date
    "> replay take=$take cap=$Cap"
    & $probe "replay take=$take cap=$Cap" -Timeout 200
    $run = Get-ChildItem $ProbeDir -Filter "replay_${take}_run${Cap}_*_actors.csv" | Where-Object { $_.LastWriteTime -ge $since } |
        Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not $run) { 'no actor trace written by this run'; $allOn = $false; continue }
    "run file: $($run.Name)"
    $on = $false; $deaths = 0
    foreach ($line in [IO.File]::ReadLines($run.FullName)) {
        if ($line -eq '# deaths,on') { $on = $true }
        elseif ($line.StartsWith('# death,')) { $deaths++; $line }
    }
    "death log header: $on; death lines: $deaths"
    if (-not $on) { $allOn = $false }
    $total += $deaths
}
"===== UE4SS.log replay lines and errors"
Select-String -Path $log -Pattern 'replay: (tracing|run of|.*died|.*freed)|error' | Select-Object -Last 30 | ForEach-Object { $_.Line }
"total death lines: $total"
if (-not $allOn) { exit 1 }
exit 0
