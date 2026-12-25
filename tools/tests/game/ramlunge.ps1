# The ram's lunge speed-up with nothing in its way, per cap (ramlunge.lua); a fresh Stone Hill per run.
#   Request-GameTest.ps1 -Script tools\tests\game\ramlunge.ps1 -Exclusive -Arguments '30,320,30,320,200'
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$caps = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $caps) { $caps = '30', '320', '200' }
$ram = 'BP_CES1015_Ram_681'
$lua = "$PSScriptRoot\ramlunge.lua"
. "$PSScriptRoot\npcwalk_go.ps1"

$results = @{}
$n = 0
foreach ($cap in $caps) {
    Go-Level 'LS103'   # leave and come back: the ram starts at home, idle
    Go-Level 'LS102'
    Invoke-P "cap $cap" | Out-Null
    Invoke-P "eval _G.RAMLUNGE_NAME = '$ram'; return dofile([[$lua]])" | Write-Host
    # Straight in front of it (it stands at -1598,1410 and charges along +y), inside its 640 sight radius.
    # A level load can still put Spyro back on the start spot afterwards: teleport until he stays.
    for ($t = 0; $t -lt 4; $t++) {
        Start-Sleep -Seconds 1
        if ((Invoke-P 'state') -match 'rel=-1598[.\d]*,20[0-5]\d') { break }
        Invoke-P 'teleport -1598 2030 400 yaw=-90 rel' | Write-Host
    }
    $out = ''
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 500
        $out = (Invoke-P 'eval return RAMLUNGE.done and RAMLUNGE.report() or "running"') -replace '^ok: ', ''
        if ($out -notmatch '^running') { break }
    }
    $n++
    Write-Host "RESULT run=$n cap=$cap $out"
    if ($out -notmatch '^ok ') { $results[$n] = 'no lunge' }
}
Invoke-P 'cap 30' | Out-Null
if ($results.Count) { Write-Host "$($results.Count) run(s) without a lunge"; exit 1 }
exit 0
