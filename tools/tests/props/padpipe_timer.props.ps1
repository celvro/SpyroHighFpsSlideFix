# tools/PadPipe/Timer.cs: the hidden pad filter keeps its 1 ms sleep, or it lets go of the stick up to 15 ms late (docs/pad-standard.md).
$ErrorActionPreference = 'Stop'
$folder = Join-Path $PSScriptRoot '..\..\PadPipe'
$source = [IO.File]::ReadAllText((Join-Path $folder 'Timer.cs')).Replace("`r`n", "`n")
$failed = 0

# Runs Start in this process and asks Windows whether it now honours the resolution asked for: control bit 4 set, state bit clear.
$reader = @'
public static class Probe__N__ {
    [StructLayout(LayoutKind.Sequential)] struct T { public uint V, C, S; }
    [DllImport("kernel32.dll")] static extern bool GetProcessInformation(IntPtr p, int k, ref T t, int n);
    [DllImport("kernel32.dll")] static extern bool SetProcessInformation(IntPtr p, int k, ref T t, int n);
    public static bool Run() {
        var h = System.Diagnostics.Process.GetCurrentProcess().Handle;
        var t = new T { V = 1 };
        SetProcessInformation(h, 4, ref t, 12); // Windows decides again, as for a new process
        Timer1Ms__N__.Start();
        t = new T { V = 1 };
        return GetProcessInformation(h, 4, ref t, 12) && (t.C & 4) == 4 && (t.S & 4) == 0;
    }
}
'@
$script:n = 0
function Test-Timer([string] $code) {
    $script:n++
    $all = "using System; using System.Linq; using System.IO; using System.Threading; using System.Collections.Generic;`n" + $code + "`n" + $reader.Replace('Timer1Ms__N__', 'Timer1Ms')
    $all = $all.Replace('Timer1Ms', "Timer1Ms$($script:n)").Replace('__N__', "$($script:n)")
    Add-Type -TypeDefinition $all
    Invoke-Expression "[Probe$($script:n)]::Run()"
}

if (-not (Test-Timer $source)) { Write-Host 'FAIL a hidden pad filter may be given 15.6 ms sleeps'; $failed++ }
$breaks = @(
    @('ControlMask = IgnoreTimerResolution', 'ControlMask = 0'),
    @('StateMask = 0', 'StateMask = IgnoreTimerResolution')
)
foreach ($b in $breaks) {
    if (-not $source.Contains($b[0])) { Write-Host "FAIL text not found: $($b[0])"; $failed++; continue }
    if (Test-Timer $source.Replace($b[0], $b[1])) { Write-Host "FAIL passes with the bug put back: $($b[1])"; $failed++ }
}
$program = [IO.File]::ReadAllText((Join-Path $folder 'Program.cs'))
if ($program -notmatch '(?m)^Timer1Ms\.Start\(\);') { Write-Host 'FAIL Program.cs must start the 1 ms timer in every mode'; $failed++ }
Write-Host "1 property, $failed failed"
exit [Math]::Min($failed, 1)
