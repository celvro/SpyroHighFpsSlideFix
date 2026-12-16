# Where characters stand in each level, to script takes next to them. One string is fine: LS302:Spearmen,Coward,LS305:DivingDuck
param([Parameter(ValueFromRemainingArguments)] [string[]] $Pairs)
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$groups = [ordered]@{}
$level = $null
foreach ($token in @($Pairs | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })) {
    if ($token -match '^(LS\d{3}):?(.*)$') { $level = $Matches[1]; $groups[$level] = @(); $token = $Matches[2] }
    if ($token -and $level) { $groups[$level] += $token }
}
foreach ($level in $groups.Keys) {
    Write-Host "=== $level"
    & $probe "travel $level" -Timeout 120 | Out-Host
    & $probe "settle" -Timeout 60 | Out-Null
    & $probe "state" | Out-Host
    & $probe "characters" | Out-Host
    foreach ($f in $groups[$level]) { & $probe "characters $f" | Out-Host }
}
exit 0
