<#
.SYNOPSIS
    Skateboard wipeouts and mid-air levelling (docs/findings/skateboard.md) at each cap against 30 FPS. Fix on, then off:
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\skateboard.ps1 -Level LS302 -Exclusive -Main
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\skateboard.ps1 -Level LS302 -Exclusive -Main -FixOff FIX_SKATEBOARD_CRASH -Arguments '-ExpectOff'
.DESCRIPTION
    On a flat floor above the level, Spyro is dropped sideways at riding speed (a wipeout) and on his side (levelling);
    skateboard.lua records both. -What crash or -What tip runs one of them.
    -TraceDir: an existing folder for every run's frames, as <what>_<cap>_<run>.csv. -ExpectOff: every check must differ from 30 FPS by more than its limit, which shows the bug.
#>
param([string] $Caps = '30,320', [int] $Repeats = 5, [string] $Level = 'LS302', [switch] $ExpectOff, [string] $What = 'tip,crash', [string] $TraceDir)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Sp3Char.ps1"
$script:rows = @{ crash = @(); tip = @() }
$script:bad = 0

# On the board and at rest on the sky floor; why not, or nothing.
function Enter-Skateboard {
    for ($i = 0; $i -lt 20; $i++) {
        $out = Get-Sp3Value 'return SKATE.board()'
        if ($out -eq 'skating') { return }
        if ($out -ne 'waiting') { break }
        Start-Sleep -Milliseconds 300
    }
    return "Spyro never got on the skateboard ($out)"
}

function Invoke-Skate([string] $what) {
    # The wipeout of the run before lasts 2.2 s.
    for ($i = 0; $i -lt 12 -and (Get-Sp3Value 'return tostring(SKATE.crashing())') -eq 'true'; $i++) { Start-Sleep -Milliseconds 300 }
    $null = Get-Sp3Value "return SKATE.$what()"
    $out = 'running'
    for ($i = 0; $i -lt 40 -and $out -eq 'running'; $i++) {
        Start-Sleep -Milliseconds 250
        $out = Get-Sp3Value 'return SKATE.report()'
    }
    return $out
}

Initialize-Sp3Char 'Spyro' $Level -Regression
$why = Enter-Sp3Character
if (-not $why) {
    Write-Host (Get-Sp3Value "return dofile([[$PSScriptRoot\skateboard.lua]])")
    Write-Host (Get-Sp3Value 'return SKATE.room()' 60)
    Start-Sleep -Seconds 2
    $why = Enter-Skateboard
}
if ($why) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $why; exit 1 }
Start-Sleep -Seconds 2
Write-Host (Get-Sp3Value 'return SKATE.home()')

Invoke-Sp3Caps $Caps {
    param($cap)
    foreach ($n in 1..$Repeats) {
        foreach ($kind in $What -split ',') {
            $why = Enter-Skateboard
            if ($why) { Write-Host $why; $script:bad++; return 'stop' }
            Start-Sleep -Milliseconds 700
            $out = Invoke-Skate $kind
            Write-Host "RESULT cap=$cap run=$n $kind $out"
            if ($TraceDir) { $null = Get-Sp3Value "return SKATE.trace([[$TraceDir\$($kind)_$($cap)_$n.csv]])" }
            if ($out -notlike 'ok decay=*') { $script:bad++; continue }
            $row = [ordered]@{ cap = $cap }
            foreach ($m in [regex]::Matches($out, '(\w+)=(-?[\d.]+)')) { $row[$m.Groups[1].Value] = [double]::Parse($m.Groups[2].Value, $script:Sp3Inv) }
            $script:rows[$kind] += [pscustomobject] $row
        }
    }
}

$lines = @(
    if ($What -match 'crash') {
        Compare-Sp3To30 $script:rows.crash 'decay' 'wipeout-decay' 5 'wipeout speed loss per second' -ExpectDiffer:$ExpectOff
        Compare-Sp3To30 $script:rows.crash 'slide' 'wipeout-slide' 5 'wipeout slide' -ExpectDiffer:$ExpectOff
        Compare-Sp3To30 $script:rows.crash 'stop' 'wipeout-stop' 5 'wipeout seconds to a stop' -ExpectDiffer:$ExpectOff
    }
    if ($What -match 'tip') {
        Compare-Sp3To30 $script:rows.tip 'decay' 'air-level' 5 'levelling in the air per second' -ExpectDiffer:$ExpectOff
    }
)
$lines
if ($script:bad) { Write-Host "$($script:bad) run(s) without a usable result" }
if ($script:bad -or -not $lines -or @($lines | Where-Object { $_ -match ' (FAIL|ERROR) ' }).Count) { exit 1 }
exit 0
