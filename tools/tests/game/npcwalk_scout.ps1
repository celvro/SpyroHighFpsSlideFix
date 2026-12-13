# Game-test script (npcwalk generalization): lists where the low-acceleration walkers stand in each level,
# so a take can be scripted next to them. Arguments: LS###:filter pairs within one game, e.g.
#   LS302:Spearmen,Coward LS305:DivingDuck
param([Parameter(ValueFromRemainingArguments)] [string[]] $Pairs)
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$pairs = @($Pairs | ForEach-Object { $_ -split '\s+' } | Where-Object { $_ })
foreach ($pair in $pairs) {
    $level, $filters = $pair -split ':', 2
    Write-Host "=== $level"
    & $probe "travel $level" -Timeout 120 | Out-Host
    & $probe "settle" -Timeout 60 | Out-Null
    & $probe "state" | Out-Host
    & $probe "characters" | Out-Host
    foreach ($f in $filters -split ',') { if ($f) { & $probe "characters $f" | Out-Host } }
}
exit 0
