<#
.SYNOPSIS
    After a merge into main: restart the game test coordinator if its own code changed, deploying main's
    mods into the main game while it is down.

.DESCRIPTION
    Run from the main checkout after every merge into main. The coordinator only needs a restart when a file
    it loads at start changed on main since: tools\Coordinate-GameTests.ps1, tools\GameTest.ps1, tools\TestRuns.ps1,
    tools\Config.ps1, tools\Recorder.ps1, tools\TestHooks.ps1, tools\InputGuard.cs or tools\Start-InputGuard.ps1. Everything else is read fresh for every test, so otherwise this does nothing.

    With a change (or -Force):
      1. Creates build\gametest\stop and waits for the coordinator to exit (it finishes the tests it is
         running first, up to their 600 s cap).
      2. Restarts the main game with main's mods and probe deployed while it is closed (Restart-Game.ps1
         -WhileClosed; deploying into a running game can crash it). -NoGame skips this.
      3. Prints the command that starts the coordinator again with the same copies. The caller starts it in
         its own terminal (in the Claude app: the Terminal panel tab it ran in).
    The pause file is left alone: if the user is playing, it stays paused.

.PARAMETER Force
    Restart even when the coordinator's code did not change.

.PARAMETER Timeout
    Seconds to wait for the coordinator to exit. Default 900.

.PARAMETER NoGame
    Don't touch the game (only stop the coordinator).
#>
param([switch] $Force, [int] $Timeout = 900, [switch] $NoGame)

. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

if ((Resolve-Path $RepoRoot).Path.TrimEnd('\') -ine (Resolve-Path $MainRepoRoot).Path.TrimEnd('\')) {
    throw "Run this from the main checkout ($MainRepoRoot), not a worktree."
}
$branch = git -C $RepoRoot rev-parse --abbrev-ref HEAD
if ($branch -ne 'main') { throw "The main checkout is on '$branch', not main." }

$CoordinatorFiles = 'tools/Coordinate-GameTests.ps1', 'tools/GameTest.ps1', 'tools/TestRuns.ps1', 'tools/Config.ps1', 'tools/Recorder.ps1', 'tools/TestHooks.ps1', 'tools/InputGuard.cs', 'tools/Start-InputGuard.ps1'
& (Join-Path $PSScriptRoot 'Set-MergeWaiting.ps1') -Prune

$hb = Get-GameTestCoordinator
if (-not $hb) { Write-Output 'no coordinator running: nothing to restart'; return }

# A coordinator that doesn't say is treated as changed.
$changed = $true; $what = 'the running coordinator does not say which commit it loaded'
if ($hb.PSObject.Properties['code'] -and $hb.code) {
    $diff = @(git -C $RepoRoot diff --name-only $hb.code main -- @CoordinatorFiles)
    $changed = $diff.Count -gt 0
    $what = if ($changed) { "changed since $($hb.code.Substring(0, 7)): $($diff -join ', ')" } else { "same as at $($hb.code.Substring(0, 7))" }
}
if (-not $changed -and -not $Force) {
    Write-Output "coordinator code unchanged ($what): no restart"
    return
}
Write-Output "coordinator code differs from main ($what): restarting it"
if (@($hb.slots | Where-Object { $_.PSObject.Properties['byHand'] -and $_.byHand }).Count) {
    Write-Output 'the player has the game (a by-hand session): left alone. The coordinator closes itself afterwards; run this again then if it still runs.'
    return
}

$copies = @($hb.slots | Where-Object { $_.name -ne 'main' } | ForEach-Object { $_.name })
Write-Output "stopping the coordinator (pid $($hb.pid)) after its current tests..."
New-Item -ItemType File -Force (Get-GameTestPath 'stop') | Out-Null
# The pid is the hosting shell's, which stays open; wait for coordinator.json to go.
$t0 = Get-Date
while (Get-GameTestCoordinator) {
    if (((Get-Date) - $t0).TotalSeconds -gt $Timeout) { throw "the coordinator is still running after $Timeout s; the stop file is left in place" }
    Start-Sleep 3
}
Remove-Item -LiteralPath (Get-GameTestPath 'stop') -ErrorAction SilentlyContinue
Write-Output ("coordinator stopped after {0:N0} s" -f ((Get-Date) - $t0).TotalSeconds)

if (-not $NoGame) {
    $install = Join-Path $PSScriptRoot 'Install-UE4SS.ps1'
    Write-Output "restarting the main game with main's mods deployed ($(git -C $RepoRoot log --oneline -1))"
    & (Join-Path $PSScriptRoot 'Restart-Game.ps1') -WhileClosed ([scriptblock]::Create("& '$install' -ModsOnly -Probe"))
}

$copyArg = if ($copies.Count) { ' -Copies ' + ($copies -join ',') } else { '' }
Write-Output "start the coordinator again:  .\tools\Coordinate-GameTests.ps1$copyArg"
