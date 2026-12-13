<#
.SYNOPSIS
    Game-test script (queue with -Exclusive, so it runs in the install): is the coordinator's game in a window?
    Prints the game window's position, size and style and the user settings' FullscreenMode, waits -Wait
    seconds, checking every 5 s (the game applies its saved settings after start), and saves a desktop
    screenshot (build\multicopy\main_window_<time>.png). Fails if the window is not a captioned window.
#>
param([int] $Wait = 60, [string] $Expect = $(if ($env:SPYRO_MAIN_WINDOW) { $env:SPYRO_MAIN_WINDOW } else { '8,31,640,480' }))
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class MainWin { delegate bool P(IntPtr h, IntPtr l);
 [DllImport("user32.dll")] static extern bool EnumWindows(P f, IntPtr l);
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
 [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
 static bool IsGame(IntPtr h) { var c = new System.Text.StringBuilder(64); GetClassName(h, c, 64); return c.ToString() == "UnrealWindow"; }
 [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
 [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
 [StructLayout(LayoutKind.Sequential)] struct R { public int L,T,Rt,B; }
 [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out R r);
 public static List<string> List(uint pid) { var o = new List<string>();
  EnumWindows((h,l) => { uint p; GetWindowThreadProcessId(h, out p); if (p == pid && IsWindowVisible(h) && IsGame(h)) { R r; GetWindowRect(h, out r);
   o.Add(string.Format("{0},{1} {2}x{3} style 0x{4:X8}", r.L, r.T, r.Rt-r.L, r.B-r.T, GetWindowLong(h, -16))); } return true; }, IntPtr.Zero); return o; } }
'@
[MainWin]::SetProcessDPIAware() | Out-Null
$ini = Join-Path $SavedDir 'Config\WindowsNoEditor\GameUserSettings.ini'
$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
$ok = $true
$e = @($Expect -split ',' | ForEach-Object { [int]$_ })
# Outer window = game area plus 8 px of frame each side and a 31 px title bar.
$want = '{0},{1} {2}x{3}' -f ($e[0] - 8), ($e[1] - 31), ($e[2] + 16), ($e[3] + 39)
$end = (Get-Date).AddSeconds($Wait)
while ($true) {
    $wins = @([MainWin]::List([uint32]$game.Id))
    $mode = (Select-String -LiteralPath $ini -Pattern '^FullscreenMode=' | Select-Object -First 1).Line
    Write-Output ("[{0:HH:mm:ss}] {1}; {2}" -f (Get-Date), ($wins -join ' | '), $mode)
    # WS_CAPTION (0x00C00000) is set on a normal window, not on a fullscreen one (WS_POPUP).
    $captioned = @($wins | Where-Object { $_ -match 'style 0x([0-9A-F]{8})' -and (([Convert]::ToInt64($Matches[1], 16) -band 0x00C00000) -eq 0x00C00000) })
    if (-not @($captioned | Where-Object { $_.StartsWith("$want ") }).Count) { $ok = $false; Write-Output "  not the expected window $want (captioned)" }
    if ((Get-Date) -ge $end) { break }
    Start-Sleep -Seconds 5
}
$b = [System.Windows.Forms.SystemInformation]::VirtualScreen
$bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
[Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
$out = Join-Path $RepoRoot 'build\multicopy'
New-Item -ItemType Directory -Force $out | Out-Null
$png = Join-Path $out ("main_window_{0}.png" -f (Get-Date -Format yyyyMMdd_HHmmss))
$bmp.Save($png, [Drawing.Imaging.ImageFormat]::Png)
Write-Output "screenshot: $png"
Write-Output $(if ($ok) { 'RESULT: windowed' } else { 'RESULT: NOT windowed' })
exit $(if ($ok) { 0 } else { 1 })
