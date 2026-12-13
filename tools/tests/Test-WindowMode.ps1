<#
.SYNOPSIS
    Fast check (~22 s a variant, no coordinator): does a game launched with given arguments stay in its window?
    Launches spare copy -Name (default h: not a coordinator slot, covered by the firewall rules) through its
    Spyro.exe with Steam's environment, as Restart-Game.ps1 does, records the game window every 0.5 s for
    -Seconds and prints each change (position, size, captioned or popup), then closes it.

    Each -Variants entry is extra arguments plus, after '|', 'ini' to first make the copy's GameUserSettings.ini
    look like the install's (no FullscreenMode lines, as the game leaves it). Creates the copy if missing
    (without deploying mods: they don't touch the window).

.EXAMPLE
    .\tools\tests\Test-WindowMode.ps1 -Variants '-nohmd','','-nohmd|ini','|ini'
#>
param([string] $Name = 'h', [string[]] $Variants = @('-nohmd', '', '-nohmd|ini', '|ini'), [int] $Seconds = 20)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Config.ps1"
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$dir = Join-Path $copyRoot $Name
if (-not (Test-Path (Join-Path $dir 'gamecopy.json'))) { & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Name -NoDeploy | Out-Host }
$info = Get-Content (Join-Path $dir 'gamecopy.json') -Raw | ConvertFrom-Json
$ini = Join-Path $info.savedDir 'Config\WindowsNoEditor\GameUserSettings.ini'
$iniBackup = Get-Content -LiteralPath $ini -Raw
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class WinMode { delegate bool P(IntPtr h, IntPtr l);
 [DllImport("user32.dll")] static extern bool EnumWindows(P f, IntPtr l);
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
 [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
 static bool IsGame(IntPtr h) { var c = new System.Text.StringBuilder(64); GetClassName(h, c, 64); return c.ToString() == "UnrealWindow"; }
 [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
 [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
 [StructLayout(LayoutKind.Sequential)] struct R { public int L,T,Rt,B; }
 [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out R r);
 public static string Largest(uint pid) { string best = null; int area = -1;
  EnumWindows((h,l) => { uint p; GetWindowThreadProcessId(h, out p); if (p == pid && IsWindowVisible(h) && IsGame(h)) { R r; GetWindowRect(h, out r);
   int a = (r.Rt-r.L)*(r.B-r.T); if (a > area) { area = a; int s = GetWindowLong(h, -16);
   best = string.Format("{0},{1} {2}x{3} {4}", r.L, r.T, r.Rt-r.L, r.B-r.T, (s & 0x00C00000) == 0x00C00000 ? "window" : "POPUP/fullscreen"); } } return true; }, IntPtr.Zero); return best; } }
'@
[WinMode]::SetProcessDPIAware() | Out-Null
$steamEnv = @{ SteamAppId = '996580'; SteamGameId = '996580'; SteamClientLaunch = '1'; SteamEnv = '1'; SteamOverlayGameId = '996580' }
function Stop-Copy { foreach ($p in Get-GameProcesses -Dir $dir) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }; Start-Sleep -Milliseconds 1500 }
try {
    Stop-Copy
    foreach ($v in $Variants) {
        $parts = $v -split '\|', 2
        $extra = @($parts[0] -split ' ' | Where-Object { $_ })
        $text = $iniBackup
        if ($parts.Count -gt 1 -and $parts[1] -eq 'ini') { $text = (($iniBackup -split "`r?`n") | Where-Object { $_ -notmatch '^(FullscreenMode|LastConfirmedFullscreenMode|PreferredFullscreenMode|ResolutionSize[XY])=' }) -join "`r`n" }
        [IO.File]::WriteAllText($ini, $text)
        $argList = @($info.args) + $extra
        foreach ($k in $steamEnv.Keys) { Set-Item "Env:\$k" $steamEnv[$k] }
        try { Start-Process -FilePath (Join-Path $dir 'Spyro.exe') -ArgumentList $argList -WorkingDirectory $dir } finally { foreach ($k in $steamEnv.Keys) { Remove-Item "Env:\$k" -ErrorAction SilentlyContinue } }
        $t0 = Get-Date; $last = $null; $log = @()
        while (((Get-Date) - $t0).TotalSeconds -lt $Seconds) {
            $g = @(Get-GameProcesses -Dir $dir -Names 'Spyro-Win64-Shipping')[0]
            $w = if ($g) { [WinMode]::Largest([uint32]$g.Id) } else { 'no game process' }
            if ($w -and $w -ne $last) { $log += ('{0,5:N1}s {1}' -f ((Get-Date) - $t0).TotalSeconds, $w); $last = $w }
            Start-Sleep -Milliseconds 500
        }
        $verdict = if ($last -match 'POPUP') { 'FULLSCREEN' } elseif ($last -match 'window') { 'windowed' } else { 'no window' }
        Write-Output "== variant '$v' (args: $($argList -join ' ')): $verdict"
        $log | ForEach-Object { Write-Output "   $_" }
        Stop-Copy
    }
} finally {
    Stop-Copy
    [IO.File]::WriteAllText($ini, $iniBackup)
}
