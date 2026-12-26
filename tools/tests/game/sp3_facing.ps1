<#
.SYNOPSIS
    A Spyro 3 character put into another facing by the mirror sync (lib/spyroplace.lua) keeps it (docs/findings/mirror-sync.md).
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\sp3_facing.ps1 -Level LS315 -Main
#>
param([string] $Character = 'SgtByrd', [int[]] $Turns = @(90, -120, 180, 10))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Sp3Char.ps1"
$probe = "$PSScriptRoot\..\..\Invoke-Probe.ps1"
$null = & $probe 'settle quiet=2 timeout=90' -Timeout 120
Write-Host (& $probe "play-as $Character" -Timeout 90)
$null = & $probe 'cap 320'
Start-Sleep 2
$bad = 0
Write-Host "playing $(Get-Sp3Value 'return pawn:GetClass():GetFName():ToString()')"
foreach ($turn in $Turns) {
    $before = Get-Sp3Value 'return string.format("%.1f", pawn:K2_GetActorRotation().Yaw)'
    $wanted = Get-Sp3Value (@"
local place, levels = require("lib.spyroplace"), require("lib.levels")
local _, at = levels.current(pawn)
local origin = { x = at.X, y = at.Y, z = at.Z }
local s = place.read(pawn, pc, cmc, origin)
s.yaw = (s.yaw + $turn + 180) % 360 - 180
place.place(pawn, pc, cmc, s, origin, 1 / 320)
return string.format("%.1f", s.yaw)
"@ -replace "\r?\n", " ") # a command is one line
    Start-Sleep 1
    $after = Get-Sp3Value 'return string.format("%.1f", pawn:K2_GetActorRotation().Yaw)'
    if ("$before $wanted $after" -notmatch '^-?[\d.]+ -?[\d.]+ -?[\d.]+$') { $bad++; "ERROR turn ${turn}: $before / $wanted / $after"; continue }
    $off = [Math]::Abs((([double] $after - [double] $wanted + 540) % 360) - 180)
    $ok = $off -le 2
    if (-not $ok) { $bad++ }
    '{0} turn {1}: from {2} to {3}, a second later {4}' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $turn, $before, $wanted, $after
}
exit [Math]::Min($bad, 1)
