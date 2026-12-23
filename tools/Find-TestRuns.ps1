<#
.SYNOPSIS
    Searches the history of finished game tests: level, cap, framerate reached, fixes off and verdict, one row per test.

.DESCRIPTION
    The coordinator adds a line per test to build\gametest\runs.jsonl in the main checkout. The full output of a test
    is in build\gametest\done\<id>\. Offline, a second or two. Every filter given must match.

.PARAMETER Fix
    Tests that ran with a fix whose name contains this off.

.PARAMETER Rebuild
    Write the history again from build\gametest\done; lines of tests no longer there are kept.

.EXAMPLE
    .\tools\Find-TestRuns.ps1 -Level LS224 -Script replay -Last 10
.EXAMPLE
    .\tools\Find-TestRuns.ps1 -Fix STEP_UP -Status failed
#>
param([string] $Level, [string] $Script, [string] $Fix, [string] $Status, [string] $Checkout, [int] $Last = 30, [switch] $Rebuild, [switch] $PassThru)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
. "$PSScriptRoot\TestRuns.ps1"

if ($Rebuild) {
    $lines = @{}
    if (Test-Path -LiteralPath $RunsFile) { foreach ($l in [IO.File]::ReadAllLines($RunsFile)) { if ($l) { $lines[($l | ConvertFrom-Json).id] = $l } } }
    foreach ($d in Get-ChildItem (Get-GameTestPath 'done') -Directory) {
        try { $l = Read-RunLine $d.FullName; if ($l) { $lines[$d.Name] = $l } } catch { Write-Warning "$($d.Name): $_" }
    }
    [IO.File]::WriteAllLines($RunsFile, [string[]] @($lines.Keys | Sort-Object | ForEach-Object { $lines[$_] }))
    Write-Host "$($lines.Count) tests in $RunsFile"
}
if (-not (Test-Path -LiteralPath $RunsFile)) { throw "No history yet: run tools\Find-TestRuns.ps1 -Rebuild" }

# Whether a history row matches every filter given; a level also matches when a run reached a framerate there.
function Test-RunMatch($run, [string] $level, [string] $script, [string] $fix, [string] $status, [string] $checkout) {
    (-not $level -or $run.level -eq $level -or @($run.reached | ForEach-Object level) -contains $level) -and
    (-not $script -or "$($run.script) $($run.arguments)" -like "*$script*") -and
    (-not $fix -or @($run.fixOff | Where-Object { $_ -like "*$fix*" }).Count) -and
    (-not $status -or $run.status -eq $status) -and
    (-not $checkout -or "$($run.checkout) $($run.branch)" -like "*$checkout*")
}
$found = @([IO.File]::ReadAllLines($RunsFile) | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { Test-RunMatch $_ $Level $Script $Fix $Status $Checkout } | Select-Object -Last $Last)
if ($PassThru) { return $found }
$found | Format-Table -AutoSize -Wrap id, status, level, script,
    @{ n = 'reached (cap:FPS)'; e = { ($_.reached | ForEach-Object { "$(if ($_.level -ne $Level) { "$($_.level) " })$($_.cap):$([math]::Round($_.fps))" }) -join ', ' } },
    @{ n = 'fixes off'; e = { $_.fixOff -join ', ' } }, checkout
