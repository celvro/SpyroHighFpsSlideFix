# Usage: sets a cap, then runs probe commands separated by ';' (docs/scanners.md, "In-game checks"). 'sleep <s>' waits;
# a command that starts with '!' may fail. A high cap goes -Exclusive -Main.
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\tickwatch.ps1 -Level LS323 `
#       -Arguments '-Cap','30','-Commands','tickwatch class=SM_LS323_Windmill_A_BP_C comp=StaticMeshComponent what=relrot goto=600'
param(
    [int] $Cap = 30,
    [string] $Commands,
    [int] $Settle = 2
)

$ErrorActionPreference = 'Continue'
$probe = Join-Path $PSScriptRoot '..\..\Invoke-Probe.ps1'
$fails = 0
function P([string] $c, [int] $t = 60) {
    $optional = $c.StartsWith('!')
    if ($optional) { $c = $c.Substring(1) }
    "> $c"
    & $probe $c -Timeout $t
    if ($LASTEXITCODE -ne 0 -and -not $optional) { $script:fails++ }
}

P 'state'
P "cap $Cap"
Start-Sleep $Settle
foreach ($c in ($Commands -split ';')) {
    $c = $c.Trim()
    if (-not $c) { continue }
    if ($c -match '^sleep (\d+(\.\d+)?)$') { Start-Sleep -Milliseconds ([int]([double]$Matches[1] * 1000)); continue }
    P $c 120
}
P 'cap 30'
exit $fails
