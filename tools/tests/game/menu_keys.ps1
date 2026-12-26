<#
.SYNOPSIS
    The take picker keeps the arrow keys from Spyro (docs/probe.md): a real Up or Down key held for a second moves him
    with the picker closed, not with it open, and again after it closes.
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\menu_keys.ps1 -Level LS102 -Main
#>
param([string] $Level = 'LS102')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Sp3Char.ps1"
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$null = & $probe 'settle quiet=1 timeout=60' -Timeout 90
$null = & $probe 'cap 30'
$null = Get-Sp3Value 'return tostring(require("lib.realkeys").start())'
for ($i = 0; $i -lt 40 -and (Get-Sp3Value 'return tostring(require("lib.realkeys").ready())') -notmatch 'true'; $i++) { Start-Sleep -Milliseconds 250 }

function Get-Place {
    $out = Get-Sp3Value 'local p = require("UEHelpers").GetPlayerController().Pawn:K2_GetActorLocation() return string.format("at %.1f %.1f", p.X, p.Y)'
    if ("$out" -notmatch 'at (-?[\d.]+) (-?[\d.]+)') { throw "no position: $out" }
    [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture), [double]::Parse($Matches[2], [Globalization.CultureInfo]::InvariantCulture)
}
function Measure-Key([int] $vk) { # 0: no key
    $a = Get-Place
    if ($vk) { $null = Get-Sp3Value "return tostring(require('lib.realkeys').down($vk))" }
    Start-Sleep 1
    if ($vk) { $null = Get-Sp3Value "return tostring(require('lib.realkeys').up($vk))" }
    Start-Sleep 2
    $b = Get-Place
    [Math]::Sqrt([Math]::Pow($b[0] - $a[0], 2) + [Math]::Pow($b[1] - $a[1], 2))
}
$closed = [Math]::Min((Measure-Key 38), (Measure-Key 40)) # both ways: one that ends in a talk or at a wall fails here
$null = & $probe 'key END'
Start-Sleep -Milliseconds 300
$resting = Measure-Key 0 # no key: what is left of the walk before
$up = Measure-Key 38 # a wall can also stop him on this side
$down = Measure-Key 40
$null = & $probe 'key UP_ARROW' # from the newest take to the cancel slot
Start-Sleep -Milliseconds 300
$null = & $probe 'key END'
Start-Sleep -Milliseconds 300
$after = Measure-Key 40
$null = & $probe 'key F1' # for a picture of the key list
Start-Sleep 6
$null = & $probe 'key F1'
$ok = $closed -gt 50 -and $up -lt 5 -and $down -lt 5 -and $after -gt 50
'{0} moved {1:0} units with the picker closed, {2:0.0} (Up) and {3:0.0} (Down) with it open, {4:0} after it closed, {5:0.0} with no key' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $closed, $up, $down, $after, $resting
exit $(if ($ok) { 0 } else { 1 })
