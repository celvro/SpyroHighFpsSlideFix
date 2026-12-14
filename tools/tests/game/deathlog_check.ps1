# First in-game check of the replay death log (lib/actortrace.lua, docs/defeat-matrix.md): replays one take
# and prints the run's "# deaths,on" header line, every "# death" line, the replay log lines and any error.
# Zephyr's LS213_20261119_151147 flames and charges its birds on the way up.
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\deathlog_check.ps1 -Level LS213 -Timeout 300
param([string] $Take = 'LS213_20261119_151147', [int] $Cap = 30)
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$since = Get-Date
"> replay take=$Take cap=$Cap"
& $probe "replay take=$Take cap=$Cap" -Timeout 200
$run = Get-ChildItem $ProbeDir -Filter "replay_${Take}_run${Cap}_*_actors.csv" | Where-Object { $_.LastWriteTime -ge $since } |
    Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $run) { 'no actor trace written by this run'; exit 1 }
"run file: $($run.Name)"
$on = $false; $deaths = 0
foreach ($line in [IO.File]::ReadLines($run.FullName)) {
    if ($line -eq '# deaths,on') { $on = $true }
    elseif ($line.StartsWith('# death,')) { $deaths++; $line }
}
"death log header: $on; death lines: $deaths"
"===== UE4SS.log replay lines and errors"
Select-String -Path $log -Pattern 'replay: (tracing|run of|.*died|.*freed)|error' | Select-Object -Last 30 | ForEach-Object { $_.Line }
& (Join-Path $root 'Get-DefeatMatrix.ps1') -Quiet
"matrix rows for $($Take.Substring(0, 5)) with a replay defeat:"
(Get-Content (Join-Path $RepoRoot 'build\coverage\defeats.json') -Raw | ConvertFrom-Json).rows |
    Where-Object { $_.level -eq $Take.Substring(0, 5) -and (@($_.at30) + @($_.atHigh)) -match '^take ' } |
    ForEach-Object { "  $($_.label): 30 [$(@($_.at30) -join '; ')] high [$(@($_.atHigh) -join '; ')]" }
if (-not $on) { exit 1 }
exit 0
