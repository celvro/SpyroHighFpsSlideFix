<#
.SYNOPSIS
    Game-test script: refreshes game copies a and b, starts both next to the coordinator's game, and saves a
    screenshot of the whole desktop plus every game window's position (build\multicopy\tiles_<time>.png),
    so the tiling can be checked. Closes the copies afterwards.
#>
param([string[]] $Copies = @('a', 'b'), [int] $Settle = 20)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$copiesRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$outDir = Join-Path $RepoRoot 'build\multicopy'
New-Item -ItemType Directory -Force $outDir | Out-Null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text; using System.Collections.Generic;
public static class TileWin { delegate bool P(IntPtr h, IntPtr l);
 [DllImport("user32.dll")] static extern bool EnumWindows(P f, IntPtr l);
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
 [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
 [StructLayout(LayoutKind.Sequential)] struct R { public int L,T,Rt,B; }
 [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out R r);
 public static List<string> List(uint[] pids) { var o = new List<string>(); var set = new HashSet<uint>(pids);
  EnumWindows((h,l) => { uint p; GetWindowThreadProcessId(h, out p); if (set.Contains(p) && IsWindowVisible(h)) { var c = new StringBuilder(64); GetClassName(h,c,64); R r; GetWindowRect(h, out r);
   o.Add(p + " " + c + " at " + r.L + "," + r.T + " size " + (r.Rt-r.L) + "x" + (r.B-r.T)); } return true; }, IntPtr.Zero); return o; } }
'@
[TileWin]::SetProcessDPIAware() | Out-Null

$saved = $env:SPYRO_GAME_DIR
try {
    foreach ($c in $Copies) {
        $dir = Join-Path $copiesRoot $c
        & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $c -Refresh:(Test-Path (Join-Path $dir 'gamecopy.json')) 2>&1 | ForEach-Object { Write-Output "  $_" }
        $env:SPYRO_GAME_DIR = $dir
        & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 0 2>&1 | ForEach-Object { Write-Output "  [$c] $_" }
    }
    Start-Sleep -Seconds $Settle
    $ps = @(Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue)
    foreach ($p in $ps) { Write-Output "game $($p.Id): $($p.Path)" }
    [TileWin]::List([uint32[]]($ps | ForEach-Object Id)) | ForEach-Object { Write-Output "  window $_" }
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
    [Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size)
    $png = Join-Path $outDir ("tiles_{0}.png" -f (Get-Date -Format yyyyMMdd_HHmmss))
    $bmp.Save($png, [Drawing.Imaging.ImageFormat]::Png)
    Write-Output "screenshot: $png"
} finally {
    foreach ($c in $Copies) {
        foreach ($p in Get-GameProcesses -Dir (Join-Path $copiesRoot $c)) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    }
    $env:SPYRO_GAME_DIR = $saved
}
exit 0
