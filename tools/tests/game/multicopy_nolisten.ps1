<#
.SYNOPSIS
    Game-test script: which socket makes Windows Firewall ask about every new game copy, and can a launch
    switch stop the copy opening it? Starts copy h (covered by Add-GameCopyFirewallRules.ps1, so no prompt) once per
    variant of extra launch arguments, waits past the 75 s DRM check, and reports whether it is alive, whether
    UE4SS's scan worked, and every TCP listener and UDP endpoint the game process holds. Removes h at the end.
#>
param([string] $Name = 'h', [string[]] $Variants = @('', '-nosteam', '-nomessaging -nosteam'), [int] $Watch = 90)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$newCopy = Join-Path $RepoRoot 'tools\New-GameCopy.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$dir = Join-Path $copyRoot $Name
function Say([string] $t) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $t) }
function Get-Sockets([int[]] $ids) {
    $tcp = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $ids -contains $_.OwningProcess } | ForEach-Object { "tcp $($_.LocalAddress):$($_.LocalPort)" })
    $udp = @(Get-NetUDPEndpoint -ErrorAction SilentlyContinue | Where-Object { $ids -contains $_.OwningProcess } | ForEach-Object { "udp $($_.LocalAddress):$($_.LocalPort)" })
    (@($tcp) + @($udp)) -join ', '
}
$main = @(Get-GameProcesses -Dir $InstallDir -Names 'Spyro-Win64-Shipping' | ForEach-Object Id)
Say "main game (install) sockets: $(Get-Sockets $main)"
$saved = $env:SPYRO_GAME_DIR
try {
    & $newCopy -Name $Name -Refresh:(Test-Path (Join-Path $dir 'gamecopy.json')) 2>&1 | Where-Object { "$_" -notmatch 'up to date|Deployed Lua' } | ForEach-Object { Say "  $_" }
    $jf = Join-Path $dir 'gamecopy.json'
    $base = Get-Content $jf -Raw | ConvertFrom-Json
    $baseArgs = @($base.args)
    $log = Join-Path $dir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
    foreach ($v in $Variants) {
        $info = Get-Content $jf -Raw | ConvertFrom-Json
        $info.args = @($baseArgs + @($v -split ' ' | Where-Object { $_ }))
        [IO.File]::WriteAllText($jf, ($info | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
        $env:SPYRO_GAME_DIR = $dir
        $t0 = Get-Date
        & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Say "  $_" }
        $env:SPYRO_GAME_DIR = $saved
        $seen = @{}
        while (((Get-Date) - $t0).TotalSeconds -lt $Watch) {
            Start-Sleep -Seconds 10
            $ids = @(Get-GameProcesses -Dir $dir -Names 'Spyro-Win64-Shipping' | ForEach-Object Id)
            if (-not $ids.Count) { break }
            foreach ($s in (Get-Sockets $ids) -split ', ') { if ($s) { $seen[$s] = $true } }
        }
        $alive = @(Get-GameProcesses -Dir $dir -Names 'Spyro-Win64-Shipping').Count -gt 0
        $scan = (Test-Path $log) -and (Select-String -Path $log -Pattern 'PS scan successful' -Quiet)
        Say ("variant '{0}': alive after {1:N0} s: {2}; scan ok: {3}; sockets seen: {4}" -f $v, ((Get-Date) - $t0).TotalSeconds, $alive, $scan, ($(if ($seen.Count) { $seen.Keys -join ', ' } else { 'none' })))
        foreach ($p in Get-GameProcesses -Dir $dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
        Start-Sleep -Seconds 3
    }
} finally {
    $env:SPYRO_GAME_DIR = $saved
    foreach ($p in Get-GameProcesses -Dir $dir) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 2
    & $newCopy -Name $Name -Remove 2>&1 | ForEach-Object { Say "  $_" }
}
exit 0
