<#
.SYNOPSIS
    Game-test script: does a game started through Spyro.exe with Steam's environment need steam_appid.txt?
    (The install has none.) Makes a copy without it, starts it the way Restart-Game.ps1 starts the install,
    in a window, and checks after -Watch seconds that it is alive, that UE4SS's scan succeeded and where its
    window is. Saves a desktop screenshot to build\multicopy\. Removes the copy afterwards.
#>
param([string] $CopyName = 'nx', [int] $Watch = 100)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$copy = Join-Path $copyRoot $CopyName
$newCopy = Join-Path $RepoRoot 'tools\New-GameCopy.ps1'
& $newCopy -Name $CopyName -NoSteamAppId -Refresh:(Test-Path (Join-Path $copy 'gamecopy.json')) 2>&1 | ForEach-Object { Write-Output "  $_" }
$probeDir = Join-Path $copy 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
Remove-Item (Join-Path $probeDir 'resume.go') -ErrorAction SilentlyContinue
$winArgs = @("-saveddirsuffix=$CopyName", '-windowed', '-ResX=640', '-ResY=480', '-WinX=8', '-WinY=31')
$env:SteamAppId = '996580'; $env:SteamGameId = '996580'; $env:SteamClientLaunch = '1'; $env:SteamEnv = '1'; $env:SteamOverlayGameId = '996580'
$start = Get-Date
try { Start-Process -FilePath (Join-Path $copy 'Spyro.exe') -ArgumentList $winArgs -WorkingDirectory $copy }
finally { Remove-Item Env:\SteamAppId, Env:\SteamGameId, Env:\SteamClientLaunch, Env:\SteamEnv, Env:\SteamOverlayGameId -ErrorAction SilentlyContinue }
$game = $null
for ($i = 0; $i -lt 30 -and -not $game; $i++) { Start-Sleep 1; $game = Get-GameProcesses -Dir $copy -Names 'Spyro-Win64-Shipping' | Select-Object -First 1 }
if (-not $game) { Write-Output 'RESULT: the game never came up'; exit 1 }
$null = $game.Handle
while (-not $game.HasExited -and ((Get-Date) - $start).TotalSeconds -lt $Watch) { Start-Sleep 2; $game.Refresh() }
$log = Join-Path $copy 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$scan = Select-String -LiteralPath $log -Pattern 'PS scan successful' -Quiet -ErrorAction SilentlyContinue
$alive = -not $game.HasExited
Write-Output ("RESULT: {0} after {1:N0} s, scan {2}{3}" -f $(if ($alive) { 'ALIVE' } else { 'DIED' }), ((Get-Date) - $start).TotalSeconds,
    $(if ($scan) { 'ok' } else { 'FAILED' }), $(if (-not $alive) { ", exit $($game.ExitCode)" }))
if ($alive) {
    Write-Output "command line: $((Get-CimInstance Win32_Process -Filter "ProcessId = $($game.Id)").CommandLine)"
    $shot = Join-Path $RepoRoot ("build\multicopy\launcher_noappid_{0}.png" -f (Get-Date -Format yyyyMMdd_HHmmss))
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen; $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
    [Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size); $bmp.Save($shot, [Drawing.Imaging.ImageFormat]::Png)
    Write-Output "screenshot: $shot"
}
foreach ($p in Get-GameProcesses -Dir $copy) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
while (@(Get-GameProcesses -Dir $copy).Count) { Start-Sleep 1 }
& $newCopy -Name $CopyName -Remove 2>&1 | ForEach-Object { Write-Output "  $_" }
if ($alive -and $scan) { exit 0 } else { exit 1 }
