<#
.SYNOPSIS
    A charge tapped in the air, tapped on the ground, held for 0.3 s in the air and 0.8 s on the ground: top speed and distance at each cap
    against 30 FPS (docs/findings/charge-release.md). Fix on, then the same with it off:
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\charge_release.ps1 -Level LS102 -Exclusive -Main
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\charge_release.ps1 -Level LS102 -Exclusive -Main -FixOff FIX_CHARGE_RELEASE -Arguments '-ExpectOff'
.DESCRIPTION
    Spyro stands on the probe's floor in the sky, charge_release.lua sends the presses from inside the game.
    -ExpectOff: every check must differ from 30 FPS by more than its limit, which shows the bug.
    -TraceDir: an existing folder for every run's frames, as <move>_<cap>_<run>.csv.
#>
param([string] $Caps = '30,320', [int] $Repeats = 5, [string] $Level = 'LS102', [switch] $ExpectOff, [string] $TraceDir)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Sp3Char.ps1"
$moves = @(
    @{ Name = 'airtap'; After = '0.2'; Hold = '0.13333' }
    @{ Name = 'groundtap'; After = '-1'; Hold = '0.13333' }
    @{ Name = 'airhold'; After = '0.2'; Hold = '0.3' }
    @{ Name = 'airtaprep'; After = '0.2'; Hold = '0.13333'; Repeats = $true }
    @{ Name = 'groundrun'; After = '-1'; Hold = '0.8'; Long = $true }
    @{ Name = 'groundrunrep'; After = '-1'; Hold = '0.8'; Repeats = $true; Long = $true }
)
# A long charge is one frame off with the fix off, too little for these limits.
if ($ExpectOff) { $moves = @($moves | Where-Object { -not $_.Long }) }
$script:rows = @()
$script:bad = 0

Initialize-Sp3Char 'Spyro' $Level -Regression
$why = Enter-Sp3Character
if (-not $why) { $why = Enter-Sp3Room }
if ($why) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $why; exit 1 }
$lua = "$PSScriptRoot\charge_release.lua"
Write-Host (Get-Sp3Value "return dofile([[$lua]])")

Invoke-Sp3Caps $Caps {
    param($cap)
    foreach ($move in $moves) {
        foreach ($n in 1..$Repeats) {
            if (-not (Reset-Sp3Home)) { $script:bad++; return 'stop' }
            Start-Sleep -Milliseconds 700
            $null = Get-Sp3Value "return CHARGETAP.start($($move.After), $($move.Hold), $(([bool] $move.Repeats).ToString().ToLower()))"
            $out = 'running'
            for ($i = 0; $i -lt 40 -and $out -like 'running*'; $i++) {
                Start-Sleep -Milliseconds 250
                $out = Get-Sp3Value 'return CHARGETAP.report()'
            }
            Write-Host "RESULT cap=$cap $($move.Name) run=$n $out"
            if ($TraceDir) { $null = Get-Sp3Value "return CHARGETAP.trace([[$TraceDir\$($move.Name)_$($cap)_$n.csv]])" }
            $wantMode = if ($move.After -eq '-1') { 1 } else { 3 }
            if ($out -match '^ok mode=(\d+) peak=([\d.]+) climb=([\d.]+) distance=([\d.]+) fps=(\d+)' -and [int] $Matches[1] -eq $wantMode) {
                $script:rows += [pscustomobject]@{ cap = $cap; move = $move.Name; peak = [double]::Parse($Matches[2], $script:Sp3Inv)
                    distance = [double]::Parse($Matches[4], $script:Sp3Inv); fps = [int] $Matches[5] }
            } else { $script:bad++ }
        }
    }
}
Exit-Sp3Room

$lines = foreach ($move in $moves) {
    $of = @($script:rows | Where-Object { $_.move -eq $move.Name })
    Compare-Sp3To30 $of 'peak' "$($move.Name)-peak" 3 "$($move.Name) top speed" -ExpectDiffer:$ExpectOff
    Compare-Sp3To30 $of 'distance' "$($move.Name)-distance" 4 "$($move.Name) distance" -ExpectDiffer:$ExpectOff
}
$lines
if ($script:bad) { Write-Host "$($script:bad) run(s) without a usable charge" }
if ($script:bad -or -not $lines -or @($lines | Where-Object { $_ -match ' (FAIL|ERROR) ' }).Count) { exit 1 }
exit 0
