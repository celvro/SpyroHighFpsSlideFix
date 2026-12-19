# Usage: dot-sourced by a character test (char_*.ps1, subjump.ps1) after Initialize-Sp3Char -Family <name> -Level LS###.
# Shared steps for a playable character's moves by real keys at each cap, every value judged against the 30 FPS run:
#   Enter-Sp3Character   settle, press through conversations, play-as when Spyro is still playing; why not, or nothing
#   Enter-Sp3Room        the probe's sky test room (tools/sp3char.lua): no talk triggers, the level's own float32 grid; why not, or nothing
#   Reset-Sp3Home        back on the start spot, camera behind, out of free look; false when he can no longer move
#   Invoke-Sp3Caps       a block per cap (it returns 'stop' to end; its other output is dropped), the probe in its light
#                        mode throughout, cap 30 and mode full afterwards
#   Send-Sp3Keys         a timed schedule of posted key and mouse messages, logged with when each was sent
#   Compare-Sp3To30      REGRESSION lines: each cap's mean against the 30 FPS mean
$ErrorActionPreference = 'Stop'
$script:Sp3Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $script:Sp3Repo 'tools\Config.ps1')
$script:Sp3Probe = Join-Path $script:Sp3Repo 'tools\Invoke-Probe.ps1'
$script:Sp3Inv = [Globalization.CultureInfo]::InvariantCulture

function Initialize-Sp3Char([string] $Family, [string] $Level, [switch] $Regression) {
    $script:Sp3Family = $Family
    $script:Sp3Level = $Level
    $script:Sp3Regression = [bool] $Regression
}

function Invoke-P([string] $command, [int] $timeout = 30) { return (& $script:Sp3Probe $command -Timeout $timeout 2>&1 | Out-String).Trim() }
function Invoke-Eval([string] $lua, [int] $timeout = 20) { return Invoke-P "eval $lua" $timeout }
# The eval's value without the probe's "ok:" prefix.
function Get-Sp3Value([string] $lua, [int] $timeout = 20) { return ((Invoke-Eval $lua $timeout) -replace '^(ok|done):\s*', '').Trim() }

# A REGRESSION line goes to the output (Test-Regressions.ps1 reads it) with -Regression, to the host otherwise.
function Write-Sp3Regression([string] $cap, [string] $check, [string] $value, [string] $limit, [string] $result, [string] $note) {
    $line = 'REGRESSION {0} {1} {2} {3} {4} {5}' -f $cap, $check, $value, $limit, $result, $note
    if ($script:Sp3Regression) { Write-Output $line } else { Write-Host $line }
}

function Get-Sp3Who { return Get-Sp3Value "return require('tools.sp3char').who(pawn)" }

function Enter-Sp3Character([int] $timeoutSeconds = 90) {
    Write-Host (Invoke-P "settle level=$($script:Sp3Level) quiet=2 timeout=150" 170)
    $deadline = (Get-Date).AddSeconds($timeoutSeconds)
    $playAsTried = $false
    while ($true) {
        $who = Get-Sp3Who
        if ($who -like "$($script:Sp3Family) *") { break }
        if ((Get-Date) -gt $deadline) { return "$($script:Sp3Family) never took the controller ($who)" }
        if (-not $playAsTried -and $who -like 'Spyro *') {
            Write-Host "playing $who; play-as $($script:Sp3Family)"
            Write-Host (Invoke-P "play-as $($script:Sp3Family)" 60)
            $playAsTried = $true
            continue
        }
        # Continue as a player presses it: Enter on a text box, Space otherwise (Space is also Jump).
        Invoke-Eval "local d = require('lib.dialogue'); local rk = require('lib.realkeys'); rk.start(); if not rk.ready() then return 'keys not ready' end; if d.open() then rk.tap(rk.ENTER) else rk.tap(rk.SPACE) end; return 'tap'" | Out-Null
        Start-Sleep -Milliseconds 900
    }
    Write-Host "playing: $(Get-Sp3Who)"
    Write-Host (Invoke-P "settle level=$($script:Sp3Level) quiet=2 timeout=60" 80)
}

function Enter-Sp3Room {
    Write-Host (Get-Sp3Value "return require('tools.sp3char').enterRoom(pawn, pc)" 60)
    Start-Sleep -Seconds 2
    $on = Get-Sp3Value "return require('tools.sp3char').standing(pawn)"
    if ($on -ne 'standing') { return "$($script:Sp3Family) is not on the test room floor ($on)" }
    Write-Host (Get-Sp3Value "return require('tools.sp3char').saveHome(pawn, pc)")
}

function Exit-Sp3Room { Write-Host (Get-Sp3Value "return require('tools.sp3char').leaveRoom(pawn)") }

function Reset-Sp3Home {
    for ($try = 1; $try -le 2; $try++) {
        $ready = Get-Sp3Value "return require('tools.sp3char').ready(pawn, '$($script:Sp3Family)')"
        if ($ready -eq 'free look') {
            # F toggles it; a second press leaves it.
            Invoke-Eval "local rk = require('lib.realkeys'); rk.start(); rk.tap(70); return 'F'" | Out-Null
            Start-Sleep -Milliseconds 500
            continue
        }
        if ($ready -notlike 'ready*') { Write-Host "  cannot move: $ready"; return $false }
        Get-Sp3Value "return require('tools.sp3char').home(pawn, pc)" | Out-Null
        return $true
    }
    Write-Host '  still in free look'
    return $false
}

# Runs $body with the cap as its argument, per cap; both caps in the probe's light mode, so they differ only in the cap.
function Invoke-Sp3Caps([string] $Caps, [scriptblock] $Body) {
    Write-Host (Invoke-P 'mode replay actors=off')
    try {
        foreach ($cap in ($Caps -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            Write-Host "== cap $cap"
            Write-Host (Invoke-P "cap $cap")
            Start-Sleep -Milliseconds 500
            if ((& $Body ([int] $cap)) -eq 'stop') { break }
        }
    } finally {
        Invoke-P 'cap 30' | Out-Null
        Write-Host (Invoke-P 'mode full')
    }
}

# $Rows: objects with cap and the named value (and fps when known). Every cap but 30 against the 30 FPS mean, in percent.
# -ExpectDiffer passes a cap that differs by more than the tolerance (a run with the fix off).
function Compare-Sp3To30([object[]] $Rows, [string] $Value, [string] $Check, [double] $TolerancePercent, [string] $What = '', [switch] $ExpectDiffer) {
    $ref = @($Rows | Where-Object { [int] $_.cap -eq 30 })
    if (-not $ref.Count) { Write-Sp3Regression '-' $Check '-' '-' 'ERROR' "no 30 FPS $What"; return }
    $refMean = ($ref | Measure-Object $Value -Average).Average
    foreach ($g in ($Rows | Where-Object { [int] $_.cap -ne 30 } | Group-Object cap)) {
        $mean = ($g.Group | Measure-Object $Value -Average).Average
        $pct = if ($refMean) { ($mean - $refMean) / [math]::Abs($refMean) * 100 } else { 0 }
        $ok = if ($ExpectDiffer) { [math]::Abs($pct) -gt $TolerancePercent } else { [math]::Abs($pct) -le $TolerancePercent }
        $limit = if ($ExpectDiffer) { ">+-$TolerancePercent%" } else { "+-$TolerancePercent%" }
        $fps = @($g.Group | Where-Object { $_.PSObject.Properties['fps'] -and $_.fps }) | Measure-Object fps -Average
        $note = '{0} {1} vs {2} at 30 FPS{3}' -f $What, $mean.ToString('0.###', $script:Sp3Inv), $refMean.ToString('0.###', $script:Sp3Inv),
            $(if ($fps.Count) { '; run at {0:F0} FPS' -f $fps.Average } else { '' })
        Write-Sp3Regression $g.Name $Check ($pct.ToString('+0.0;-0.0', $script:Sp3Inv) + '%') $limit $(if ($ok) { 'PASS' } else { 'FAIL' }) $note.Trim()
    }
}

Add-Type -TypeDefinition @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class Sp3Input {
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
'@ -ErrorAction SilentlyContinue

$script:Sp3VK = @{ W = 0x57; A = 0x41; S = 0x53; D = 0x44; Space = 0x20; F = 0x46; Q = 0x51; E = 0x45; Two = 0x32; X = 0x58; Enter = 0x0D; Shift = 0x10; Control = 0x11 }

# The game window of this slot's exe ($GameExe from Config.ps1, a copy's under the coordinator), or zero.
function Get-Sp3Window {
    $game = Get-Process Spyro-Win64-Shipping -ErrorAction SilentlyContinue |
        Where-Object { try { $_.Path -ieq $GameExe } catch { $false } } | Select-Object -First 1
    if (-not $game) { return [IntPtr]::Zero }
    return [Sp3Input]::UnrealWindow([uint32] $game.Id)
}

function Send-Sp3Key([IntPtr] $window, [string] $key, [bool] $down) {
    if ($key -eq 'LMB') { [void][Sp3Input]::Mouse($window, $down) } else { [void][Sp3Input]::Key($window, [uint32] $script:Sp3VK[$key], $down) }
}

# $Schedule: objects with t (s from the start), kind ('d' or 'u') and key. Returns 't,kind,key,sent' lines;
# every key is released at the end, so a later run never starts with one held.
function Send-Sp3Keys([IntPtr] $window, [object[]] $Schedule, [double] $Total) {
    $t0 = [Diagnostics.Stopwatch]::StartNew()
    $log = [System.Collections.Generic.List[string]]::new()
    foreach ($e in ($Schedule | Sort-Object t)) {
        while ($t0.Elapsed.TotalSeconds -lt $e.t) { Start-Sleep -Milliseconds 1 }
        Send-Sp3Key $window $e.key ($e.kind -eq 'd')
        $log.Add(('{0:F3},{1},{2},{3:F3}' -f $e.t, $e.kind, $e.key, $t0.Elapsed.TotalSeconds))
    }
    foreach ($k in @($script:Sp3VK.Keys) + 'LMB') { if ($k -notin 'F', 'Control', 'Enter') { Send-Sp3Key $window $k $false } }
    while ($t0.Elapsed.TotalSeconds -lt $Total) { Start-Sleep -Milliseconds 20 }
    return $log
}
