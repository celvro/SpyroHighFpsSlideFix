<#
.SYNOPSIS
    Run once as administrator: inbound Block rules for the game copies' exes, so Windows Firewall stops
    asking about each new copy (docs/multicopy.md).

.DESCRIPTION
    Windows asks "allow public and private networks?" the first time each exe path listens, and a copy's exe
    is a new path. The tests need no incoming connections, so every copy name in -Names gets an inbound Block
    rule for its Spyro-Win64-Shipping.exe and Spyro.exe (with a rule in place Windows no longer asks; outgoing
    traffic, Steam included, is untouched). OBS (-ExtraPrograms) gets the same rule: the video-clip tests start it,
    and its websocket is only reached from this machine. Rules for those paths that answering the prompt created are
    replaced. -RemoveOthers also deletes the rules for copies under -Root that are not in -Names (left by
    copies made and removed for experiments). The install's own rules are never touched.

.EXAMPLE
    # in an elevated PowerShell:
    .\tools\Add-GameCopyFirewallRules.ps1 -RemoveOthers
#>
param(
    [string[]] $Names = @('a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'),
    [string] $Root = $(if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }),
    # Other programs the tests start that listen: OBS (video evidence clips; its websocket is reached over
    # loopback, which inbound rules do not filter). A path that does not exist is skipped.
    [string[]] $ExtraPrograms = @('C:\Program Files\obs-studio\bin\64bit\obs64.exe'),
    [switch] $RemoveOthers
)
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { throw 'Run this from an elevated PowerShell (firewall rules need administrator).' }
$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\')
$wanted = @{}
foreach ($n in $Names) {
    foreach ($rel in 'Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe', 'Spyro.exe') { $wanted[(Join-Path (Join-Path $Root $n) $rel).ToLowerInvariant()] = $n }
}
foreach ($x in $ExtraPrograms) { if (Test-Path -LiteralPath $x) { $wanted[$x.ToLowerInvariant()] = [IO.Path]::GetFileNameWithoutExtension($x) } }
# Existing rules for programs under the copies root, or for the extra programs.
$prefix = "$Root\".ToLowerInvariant()
$existing = @(Get-NetFirewallApplicationFilter | Where-Object { $_.Program -and ($_.Program.ToLowerInvariant().StartsWith($prefix) -or $wanted.ContainsKey($_.Program.ToLowerInvariant())) })
foreach ($f in $existing) {
    $program = $f.Program.ToLowerInvariant()
    if ($wanted.ContainsKey($program) -or $RemoveOthers) {
        $rule = $f | Get-NetFirewallRule
        Write-Host "removing rule '$($rule.DisplayName)' ($($rule.Direction) $($rule.Action)) for $($f.Program)"
        $rule | Remove-NetFirewallRule
    }
}
foreach ($program in $wanted.Keys | Sort-Object) {
    New-NetFirewallRule -DisplayName "Spyro tests: $($wanted[$program]) (block inbound)" -Direction Inbound -Action Block `
        -Program $program -Profile Any | Out-Null
    Write-Host "blocked inbound: $program"
}
