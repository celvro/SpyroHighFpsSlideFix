# Dot-sourced by the npcwalk game tests: Go-Level gets Spyro into a level, waiting for the game swap's hub
# to settle before travelling. A travel sent 0.1 s after `swap` reported done crashed the game natively
# (Spyro-Win64-Shipping.exe+0x115F48B, 7 times on 2026-12-13, with and without this branch's mods), so these
# tests are queued without -Level and travel themselves.
function Invoke-P([string] $command, [int] $timeout = 60) {
    $out = & "$PSScriptRoot\..\..\Invoke-Probe.ps1" $command -Timeout $timeout 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "probe '$command' -> exit $LASTEXITCODE $($out.Trim())" }
    return $out.Trim()
}
# settle can wait for good in a hub (a text box it cannot close): give up after a while and just wait.
function Wait-Settled([int] $timeout = 45) {
    try { Invoke-P 'settle' $timeout | Out-Null } catch { Write-Host "settle gave up ($timeout s); waiting 5 s"; Start-Sleep -Seconds 5 }
}
function Go-Level([string] $level) {
    $state = Invoke-P 'state'
    $current = if ($state -match 'level=(LS\d{3})') { $Matches[1] } else { '' }
    if ($current -eq $level) { Wait-Settled; return }
    if ($current.Substring(2, 1) -ne $level.Substring(2, 1)) {
        Write-Host (Invoke-P "swap $($level.Substring(2, 1))" 240)
        Start-Sleep -Seconds 5
        Wait-Settled
    }
    # travel waits for Spyro to stand in the level, which never happens where he starts swimming
    # (LS305): a timeout is fine if state then names the level.
    try { Write-Host (Invoke-P "travel $level" 240) } catch {
        if ((Invoke-P 'state') -notmatch "level=$level") { throw }
        Write-Host "travel timed out, but in $level"
    }
    Start-Sleep -Seconds 3
    Wait-Settled
}
