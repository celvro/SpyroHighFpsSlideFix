# Game-test script (queue: tools\Request-GameTest.ps1 -Script tools\tests\game\char_agent9.ps1 -Level LS333 -Exclusive):
# Agent 9's basic moves in his own level (Agent 9's Lab, LS333, third person) at each cap, with identical inputs.
#
# Agent 9 reads his controls natively (SP3_Char_* input axes, DefaultInput.ini), so lib/input.lua cannot press
# them (docs/probe.md, "The probe cannot press the other characters' buttons"). This script posts real
# WM_KEYDOWN/UP and WM_LBUTTONDOWN/UP messages to the game window instead, from the host, on a fixed schedule;
# the probe records every frame through tools\tests\game\char_agent9.lua (A9.start/stop) into a9_<label>.csv,
# and the CSVs are copied to build\char_agent9\<stamp>\ for tools\tests\game\char_agent9_compare.ps1.
#
# Sequence per cap (each phase followed by a pause; phase start times go to phases.csv):
#   walk W 2.5 s (walk off, top speed, stop) / back S 2.5 s / strafe D 1.5 s / A 1.5 s / W 1.2 s then W+D 1.5 s (turn
#   while running) / jump tap / jump held 0.8 s / running jump / fire tap x3 / fire held 3 s / fire while walking /
#   Q, E, 2, X held 1 s each (shoulders and triggers) / F held 3 s with D inside it (first-person look) and a shot.
# Between caps Agent 9 is put back on his start spot and heading.
param([string] $Caps = '30,320', [string] $Level = 'LS333')
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $repo 'tools\Config.ps1')
$probe = Join-Path $repo 'tools\Invoke-Probe.ps1'
$luaFile = Join-Path $PSScriptRoot 'char_agent9.lua'

function Invoke-Eval([string] $lua, [int] $Timeout = 20) {
    $out = & $probe "eval $lua" -Timeout $Timeout 2>&1 | Out-String
    return $out.Trim()
}

Add-Type -TypeDefinition @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class A9Input {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
    public static IntPtr UnrealWindow(uint want) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (pid != want) return true;
            var c = new StringBuilder(64); GetClassName(h, c, 64);
            if (c.ToString() != "UnrealWindow") return true;
            found = h; return false;
        }, IntPtr.Zero);
        return found;
    }
    public static bool Key(IntPtr w, uint vk, bool down) {
        long scan = MapVirtualKey(vk, 0) & 0xFF;
        long lParam = 1 | (scan << 16) | (down ? 0 : (3L << 30));
        return PostMessage(w, down ? 0x100u : 0x101u, (IntPtr)vk, (IntPtr)lParam);
    }
    public static bool Mouse(IntPtr w, bool down) {
        long lParam = (300L << 16) | 400L; // client coordinates; the game reads the button, not the spot
        return PostMessage(w, down ? 0x201u : 0x202u, (IntPtr)(down ? 1 : 0), (IntPtr)lParam);
    }
}
'@

$game = Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue |
    Where-Object { try { $_.Path -ieq $GameExe } catch { $false } } | Select-Object -First 1
if (-not $game) { Write-Host "no game process at $GameExe"; exit 1 }
$window = [A9Input]::UnrealWindow([uint32]$game.Id)
if ($window -eq [IntPtr]::Zero) { Write-Host 'no UnrealWindow'; exit 1 }

$VK = @{ W = 0x57; A = 0x41; S = 0x53; D = 0x44; Space = 0x20; F = 0x46; Q = 0x51; E = 0x45; Two = 0x32; X = 0x58; Enter = 0x0D }
function Down([string] $k) { if ($k -eq 'LMB') { [void][A9Input]::Mouse($window, $true) } else { [void][A9Input]::Key($window, [uint32]$VK[$k], $true) } }
function Up([string] $k) { if ($k -eq 'LMB') { [void][A9Input]::Mouse($window, $false) } else { [void][A9Input]::Key($window, [uint32]$VK[$k], $false) } }

# The schedule: @(time s, 'd'|'u', key). Phases are labelled for the comparison.
$schedule = [System.Collections.Generic.List[object]]::new()
$phaseList = [System.Collections.Generic.List[object]]::new()
$script:at = 1.0
function Phase([string] $name, [object[]] $events, [double] $length, [double] $rest) {
    $phaseList.Add([pscustomobject]@{ name = $name; start = $script:at; length = $length })
    foreach ($e in $events) { $schedule.Add([pscustomobject]@{ t = $script:at + $e[0]; kind = $e[1]; key = $e[2] }) }
    $script:at += $length + $rest
}
Phase 'walk' @(@(0, 'd', 'W'), @(2.5, 'u', 'W')) 2.5 2.0
Phase 'back' @(@(0, 'd', 'S'), @(2.5, 'u', 'S')) 2.5 2.0
Phase 'right' @(@(0, 'd', 'D'), @(1.5, 'u', 'D')) 1.5 1.5
Phase 'left' @(@(0, 'd', 'A'), @(1.5, 'u', 'A')) 1.5 1.5
Phase 'runturn' @(@(0, 'd', 'W'), @(1.2, 'd', 'D'), @(2.7, 'u', 'D'), @(2.7, 'u', 'W')) 2.7 2.0
Phase 'jumptap' @(@(0, 'd', 'Space'), @(0.08, 'u', 'Space')) 0.08 1.8
Phase 'jumphold' @(@(0, 'd', 'Space'), @(0.8, 'u', 'Space')) 0.8 1.5
Phase 'runjump' @(@(0, 'd', 'S'), @(1.0, 'd', 'Space'), @(1.5, 'u', 'Space'), @(2.4, 'u', 'S')) 2.4 2.0
Phase 'firetap' @(@(0, 'd', 'LMB'), @(0.08, 'u', 'LMB'), @(1.0, 'd', 'LMB'), @(1.08, 'u', 'LMB'), @(2.0, 'd', 'LMB'), @(2.08, 'u', 'LMB')) 2.08 1.5
Phase 'firehold' @(@(0, 'd', 'LMB'), @(3.0, 'u', 'LMB')) 3.0 1.5
Phase 'firewalk' @(@(0, 'd', 'W'), @(0.3, 'd', 'LMB'), @(2.3, 'u', 'LMB'), @(2.5, 'u', 'W')) 2.5 2.0
Phase 'Q' @(@(0, 'd', 'Q'), @(1.0, 'u', 'Q')) 1.0 1.2
Phase 'E' @(@(0, 'd', 'E'), @(1.0, 'u', 'E')) 1.0 1.2
Phase 'Two' @(@(0, 'd', 'Two'), @(1.0, 'u', 'Two')) 1.0 1.2
Phase 'X' @(@(0, 'd', 'X'), @(1.0, 'u', 'X')) 1.0 1.2
Phase 'freelook' @(@(0, 'd', 'F'), @(0.8, 'd', 'D'), @(1.8, 'u', 'D'), @(2.2, 'd', 'LMB'), @(2.28, 'u', 'LMB'), @(3.0, 'u', 'F')) 3.0 1.5
$total = $script:at
$sorted = $schedule | Sort-Object t

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path $repo "build\char_agent9\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$phaseList | Export-Csv -NoTypeInformation (Join-Path $outDir 'phases.csv')

# Into the level: settle presses through the entry conversation (real Space/Enter); Agent 9 takes over after it.
Write-Host (& $probe "settle level=$Level quiet=2 timeout=120" -Timeout 150 2>&1 | Out-String).Trim()
Write-Host (Invoke-Eval "return dofile([[$luaFile]])")
$deadline = (Get-Date).AddSeconds(60)
while ($true) {
    $info = Invoke-Eval 'return A9.info()'
    if ($info -match 'Agent9') { break }
    if ((Get-Date) -gt $deadline) { Write-Host "Agent 9 never took over: $info"; exit 1 }
    Write-Host "waiting for Agent 9: $info"
    [void][A9Input]::Key($window, 0x20, $true); Start-Sleep -Milliseconds 70; [void][A9Input]::Key($window, 0x20, $false)
    Start-Sleep -Seconds 2
    & $probe "settle level=$Level quiet=2 timeout=30" -Timeout 40 2>&1 | Out-Null
}
Write-Host "start: $info"
Write-Host (Invoke-Eval 'return A9.hook()')
# Remember the start spot (position, heading, control rotation) to come back to for every cap.
Write-Host (Invoke-Eval ('local l = pawn:K2_GetActorLocation(); local r = pawn:K2_GetActorRotation(); local c = pc:GetControlRotation(); ' +
    'A9.home = { x = l.X, y = l.Y, z = l.Z, yaw = r.Yaw, cyaw = c.Yaw, cpitch = c.Pitch }; return string.format("home %.1f %.1f %.1f yaw %.1f ctrl %.1f/%.1f", l.X, l.Y, l.Z, r.Yaw, c.Yaw, c.Pitch)'))
$goHome = 'local h = A9.home; pawn:K2_SetActorLocation({X=h.x, Y=h.y, Z=h.z}, false, {}, true); pawn:K2_SetActorRotation({Pitch=0, Yaw=h.yaw, Roll=0}, true); ' +
    'pc:SetControlRotation({Pitch=h.cpitch, Yaw=h.cyaw, Roll=0}); pawn.CharacterMovement.Velocity = {X=0, Y=0, Z=0}; return "home"'

$exit = 0
$run = 0
foreach ($cap in ($Caps -split ',')) {
    $run++
    & $probe "cap $cap" -Timeout 20 | Out-Null
    Write-Host (Invoke-Eval $goHome)
    Start-Sleep -Seconds 2
    Write-Host (Invoke-Eval $goHome) # again: the camera settles behind him after the first
    Start-Sleep -Seconds 1.5
    # Probe cut down for every run (CLAUDE.md on main, 142d2d1: mode full costs ~40-60 FPS at a high cap);
    # the A9 recorder is its own loop and does not depend on the mode.
    Write-Host (& $probe "mode replay actors=off" -Timeout 20 2>&1 | Out-String).Trim()
    $label = "run${run}_cap$cap"
    Write-Host "== cap $cap -> $(Invoke-Eval "return A9.start('$label')")"
    $t0 = [Diagnostics.Stopwatch]::StartNew()
    $log = [System.Collections.Generic.List[string]]::new()
    foreach ($e in $sorted) {
        while ($t0.Elapsed.TotalSeconds -lt $e.t) { Start-Sleep -Milliseconds 1 }
        if ($e.kind -eq 'd') { Down $e.key } else { Up $e.key }
        $log.Add(('{0:F3},{1},{2},{3:F3}' -f $e.t, $e.kind, $e.key, $t0.Elapsed.TotalSeconds))
    }
    foreach ($k in 'W', 'A', 'S', 'D', 'Space', 'F', 'Q', 'E', 'Two', 'X', 'LMB') { Up $k }
    while ($t0.Elapsed.TotalSeconds -lt $total + 0.5) { Start-Sleep -Milliseconds 20 }
    $csv = Invoke-Eval 'return A9.stop()'
    $csv = ($csv -replace '^(ok|done):\s*', '').Trim()
    Write-Host "recorded $csv"
    & $probe "mode full" -Timeout 20 | Out-Null
    Set-Content -Path (Join-Path $outDir "keys_$label.csv") -Value (@('t,kind,key,sent') + $log) -Encoding ascii
    if (Test-Path -LiteralPath $csv) { Copy-Item -LiteralPath $csv (Join-Path $outDir "a9_$label.csv") } else { Write-Host "missing $csv"; $exit = 1 }
    Write-Host (Invoke-Eval 'return A9.info()')
}
& $probe 'cap 30' -Timeout 20 | Out-Null
Write-Host "out: $outDir"
$compare = Join-Path $PSScriptRoot 'char_agent9_compare.ps1'
if (Test-Path $compare) { & $compare -Dir $outDir | Out-Host }
exit $exit
