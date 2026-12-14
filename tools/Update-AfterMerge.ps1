<#
.SYNOPSIS
    After a merge into main: stop the game test coordinator, deploy main's mods into the main game, and
    leave the coordinator ready to start again on main's code.

.DESCRIPTION
    Run from the main checkout after every merge into main (CLAUDE.md rule). Steps:
      1. Creates build\gametest\stop and waits for the coordinator to exit (it finishes the tests it is
         running first, up to their 600 s cap). Skipped when no coordinator runs.
      2. Restarts the main game with this checkout's mods and probe deployed while it is closed
         (Restart-Game.ps1 -WhileClosed; deploying into a running game can crash it). -NoGame skips this.
      3. Prints the command that starts the coordinator again. The caller starts it in its own terminal
         (in the Claude app: the Terminal panel tab the coordinator ran in), with the same -Copies.
    The pause file is left alone: if the user is playing, it stays paused.

.PARAMETER Timeout
    Seconds to wait for the coordinator to exit. Default 900.

.PARAMETER NoGame
    Don't touch the game (only stop the coordinator).
#>
param([int] $Timeout = 900, [switch] $NoGame)

. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

if ((Resolve-Path $RepoRoot).Path.TrimEnd('\') -ine (Resolve-Path $MainRepoRoot).Path.TrimEnd('\')) {
    throw "Run this from the main checkout ($MainRepoRoot), not a worktree."
}
$branch = git -C $RepoRoot rev-parse --abbrev-ref HEAD
if ($branch -ne 'main') { throw "The main checkout is on '$branch', not main." }

$hb = Get-GameTestCoordinator
$copies = @()
if ($hb) {
    $copies = @($hb.slots | Where-Object { $_.name -ne 'main' } | ForEach-Object { $_.name })
    Write-Output "stopping the coordinator (pid $($hb.pid)) after its current tests..."
    New-Item -ItemType File -Force (Get-GameTestPath 'stop') | Out-Null
    $p = Get-Process -Id $hb.pid -ErrorAction SilentlyContinue
    $t0 = Get-Date
    while ($p -and -not $p.HasExited) {
        if (((Get-Date) - $t0).TotalSeconds -gt $Timeout) { throw "the coordinator is still running after $Timeout s; the stop file is left in place" }
        Start-Sleep 3; $p.Refresh()
    }
    Remove-Item -LiteralPath (Get-GameTestPath 'stop') -ErrorAction SilentlyContinue
    Write-Output ("coordinator stopped after {0:N0} s" -f ((Get-Date) - $t0).TotalSeconds)
} else {
    Write-Output 'no coordinator running'
}

if (-not $NoGame) {
    $install = Join-Path $PSScriptRoot 'Install-UE4SS.ps1'
    Write-Output "restarting the main game with main's mods deployed ($(git -C $RepoRoot log --oneline -1))"
    & (Join-Path $PSScriptRoot 'Restart-Game.ps1') -WhileClosed ([scriptblock]::Create("& '$install' -ModsOnly -Probe"))
}

$copyArg = if ($copies.Count) { ' -Copies ' + ($copies -join ',') } else { '' }
Write-Output "start the coordinator again:  .\tools\Coordinate-GameTests.ps1$copyArg"
