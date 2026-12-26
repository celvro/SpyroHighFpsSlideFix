# In-game check of lib/npcmoves.lua and lib/replaystate.lua on a Zephyr take: -Runs replays at -Cap with the cowleks' moves fed back
# or not (-Feed). Prints cowlek gaps, knockbacks and the superflame gate's state (3 = lit). Queue: -Exclusive -Main -Timeout 420
param([int] $Cap = 30, [string] $Feed = 'on', [int] $Runs = 1)
$ErrorActionPreference = 'Continue'
$root = Join-Path $PSScriptRoot '..\..'
$probe = Join-Path $root 'Invoke-Probe.ps1'
. (Join-Path $root 'Config.ps1')
$take = 'LS213_20261119_151043'
$stateFile = Join-Path $ProbeDir "replay_${take}_state.txt"
$inv = [Globalization.CultureInfo]::InvariantCulture
function P([string] $c, [int] $t = 60) { "> $c"; & $probe $c -Timeout $t }
. "$PSScriptRoot\npcwalk_go.ps1"

# The character trace of the replay just made, never one an earlier request left behind.
function Get-NewRun([string] $dir, [string] $take, [datetime] $since) {
    $run = Get-ChildItem $dir -Filter "replay_${take}_run*_actors.csv" | Where-Object { $_.LastWriteTime -ge $since } |
        Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not $run) { throw "no new run of $take" }
    $run
}

# Knockbacks per cowlek: entries into a stretch over 150 units/s.
function Get-Knocks([string] $file) {
    $state = @{}; $count = @{}
    foreach ($line in [IO.File]::ReadLines($file)) {
        if ($line[0] -eq '#' -or $line.StartsWith('t,')) { continue }
        $f = $line.Split(',')
        if ($f[1] -notlike 'BP_Cowlek*') { continue }
        $s = [Math]::Sqrt([double]::Parse($f[5], $inv) * [double]::Parse($f[5], $inv) + [double]::Parse($f[6], $inv) * [double]::Parse($f[6], $inv))
        $fast = $s -gt 150
        if ($fast -and -not $state[$f[1]]) { $count[$f[1]] = 1 + [int]$count[$f[1]] }
        $state[$f[1]] = $fast
    }
    $total = 0; foreach ($v in $count.Values) { $total += $v }
    "knockbacks: $total (" + (($count.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name -replace 'BP_Cowlek_','c') $($_.Value)" }) -join ', ') + ')'
}

function Run([string] $label, [int] $cap, [bool] $feed) {
    "=================== $label (cap $cap, npc moves $(if ($feed) { 'on' } else { 'off' }))"
    P ("eval require('config').REPLAY_NPC_MOVES = " + $(if ($feed) { "{ 'BP_Cowlek_C' }" } else { '{}' }) + "; require('config').REPLAY_RANDOM_AI = $("$feed".ToLower())")
    $since = Get-Date
    P "replay take=$take cap=$cap" 200
    P "eval require('tools.worldexp').gates()"
    $run = Get-NewRun $ProbeDir $take $since
    "run file: $($run.Name)"
    Get-Knocks $run.FullName
    & (Join-Path $root 'Compare-ReplayActors.ps1') -Take $take -Class Cowlek -Run $run.FullName -Out (Join-Path $env:TEMP "npcproof_${label}_$PID.txt") |
        Where-Object { $_ -match 'Cowlek' }
}

Go-Level $take.Substring(0, 5)
[IO.File]::WriteAllText($stateFile, "spirit=2`n", [Text.UTF8Encoding]::new($false))
"recording:"
Get-Knocks (Join-Path $ProbeDir "replay_${take}_ref_actors.csv")
for ($i = 1; $i -le $Runs; $i++) { Run "$Feed$i-cap$Cap" $Cap ($Feed -eq 'on') }
P 'cap 30'
"===== UE4SS.log replay lines"
Select-String -Path (Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log') -Pattern 'world state|power-up gates|npc moves|replay: run of|error' |
    Select-Object -Last 40 | ForEach-Object { $_.Line }
exit 0
