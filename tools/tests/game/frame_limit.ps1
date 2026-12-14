<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main, -Level <a level>): what frame limit the game applies at the probe's
    `cap 0` (t.MaxFPS 0), and which setting removes it.

.DESCRIPTION
    os_time.ps1 found the game thread spinning in UE4's max-tick-rate wait at cap 0
    (UpdateTimeAndHandleMaxTickRate: WaitTime = 1/MaxTickRate - DeltaTime, then SleepNoStats(0) until it has
    passed; exe RVA 0x17122e4-0x1712312), and level_fps.ps1 found every Spyro 1 level presenting at 301-320
    FPS, never above. In that function MaxTickRate is the engine's virtual GetMaxTickRate (vtable +0x270), or
    FixedFrameRate (engine +0x754) when bit 6 of the dword at engine +0x750 (bUseFixedFrameRate) is set.

    UEngine::GetMaxTickRate (exe 0x141700450) returns t.MaxFPS when it is above 0, else, with bSmoothFrameRate
    (bit 5 of the same dword; on, from the pak's Windows/WindowsEngine.ini), 1/RunningAverageDeltaTime (engine
    +0xBF0) clamped to SmoothedFrameRateRange (+0x758, both bounds open here): at t.MaxFPS 0 every frame is held
    to the running average of the recent ones.

    This reads them from memory (UE4SS reads one-bit fields as their whole byte), names the GetMaxTickRate the
    vtable points at (exe RVA, for dumpbin), then runs -Steps standing still with the probe in `mode off` and
    measures each for -Seconds. The default: t.MaxFPS 0, smoothing cleared in memory and restored, twice, then
    t.MaxFPS 1000 and 320. The game window is kept topmost (unless -NoTopmost) so PresentMon sees direct flips.
    Per step: the engine's flag and FixedFrameRate, the game's own FPS (probe frame counter), PresentMon FPS, the
    share of frames at 3.10-3.15 ms (320 Hz), the game thread's CPU per frame, the present mode.
    Everything is put back at the end (the flag dword, limit, vsync, cap 30, mode full); the user config's
    GameUserSettings.ini is copied first and restored if anything wrote to it.
#>
param([int] $Seconds = 5, [double] $Settle = 2, [switch] $NoTopmost,
      [string] $Steps = 'cap0=max0,smooth-off=smooth-off,smooth-on=smooth-on,smooth-off2=smooth-off,smooth-on2=smooth-on,max1000=max1000,cap320=max320')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\framelimit\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$summary = [Collections.Generic.List[string]]::new()
function Out-Line([string] $s) { $summary.Add($s); Write-Output $s }
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
$qpcFreq = [Diagnostics.Stopwatch]::Frequency
function Get-QpcMs { [Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / $qpcFreq }
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class GameMem {
    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(int access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr h, IntPtr addr, byte[] buf, IntPtr size, out IntPtr read);
    [DllImport("kernel32.dll")] static extern bool WriteProcessMemory(IntPtr h, IntPtr addr, byte[] buf, IntPtr size, out IntPtr written);
    public static byte[] Read(IntPtr h, long addr, int size) {
        var b = new byte[size]; IntPtr r;
        if (!ReadProcessMemory(h, new IntPtr(addr), b, new IntPtr(size), out r)) throw new Exception("read failed at 0x" + addr.ToString("X"));
        return b;
    }
    public static void Write(IntPtr h, long addr, byte[] b) {
        IntPtr w;
        if (!WriteProcessMemory(h, new IntPtr(addr), b, new IntPtr(b.Length), out w)) throw new Exception("write failed at 0x" + addr.ToString("X"));
    }
}
"@

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
Out-Line "game: $($game.Id) $(try { $game.Path } catch { '?' })"
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
function Get-GtMs { $game.Refresh(); ($game.Threads | Where-Object Id -eq $mainThread).TotalProcessorTime.TotalMilliseconds }
$h = [GameMem]::OpenProcess(0x0438, $false, $game.Id)   # QUERY_INFORMATION | VM_READ | VM_WRITE | VM_OPERATION
if ($h -eq [IntPtr]::Zero) { throw 'OpenProcess failed' }
$exeBase = $game.MainModule.BaseAddress.ToInt64()

Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
$hwnd = [GameWindow]::Find($game.Id)
$wasTopmost = [GameWindow]::IsTopmost($hwnd)
if (-not $NoTopmost) { $null = [GameWindow]::SetTopmost($hwnd, $true) }

$userIni = Join-Path $env:LOCALAPPDATA 'Falcon\Saved\Config\WindowsNoEditor\GameUserSettings.ini'
$iniBefore = if (Test-Path $userIni) { [IO.File]::ReadAllBytes($userIni) } else { $null }

$gus = '(function() local cdo = StaticFindObject("/Script/Engine.Default__GameUserSettings"); return cdo:GetGameUserSettings() end)()'
$engineLua = '(function() local e = UEHelpers.GetEngine and UEHelpers.GetEngine(); if not (e and e:IsValid()) then e = FindFirstOf("GameEngine") end; if not (e and e:IsValid()) then e = FindFirstOf("FalconGameEngine") end; if not (e and e:IsValid()) then return "none" end; return e:GetFullName(), string.format("0x%X", e:GetAddress()) end)()'
function Get-EngineState {
    $b = [GameMem]::Read($h, $script:engine + 0x750, 8)
    $flags = [BitConverter]::ToUInt32($b, 0)
    $r = [GameMem]::Read($h, $script:engine + 0x758, 16)
    $avg = [BitConverter]::ToSingle([GameMem]::Read($h, $script:engine + 0xBF0, 4), 0)
    [pscustomobject]@{ Flags = $flags; Smooth = [bool](($flags -shr 5) -band 1); Fixed = [bool](($flags -shr 6) -band 1); Rate = [BitConverter]::ToSingle($b, 4)
        Range = ('{0}{1}-{2}{3}' -f $(@('[', '(', 'open ')[$r[0]]), [BitConverter]::ToSingle($r, 4), [BitConverter]::ToSingle($r, 12), $(@(']', ')', ' open')[$r[8]])); AvgFps = $(if ($avg -gt 0) { 1 / $avg } else { 0 }) }
}
function Format-Engine { $s = Get-EngineState; 'smooth {0} fixed {1} (rate {2}) range {3} running-average {4:N0} FPS (flags 0x{5:X8})' -f $s.Smooth, $s.Fixed, $s.Rate, $s.Range, $s.AvgFps, $s.Flags }

$csv = Join-Path $outDir 'presentmon.csv'
. "$PSScriptRoot\PresentMonSessions.ps1"; Clear-StalePresentMonSessions $presentMon
$session = "SpyroFrameLimit$PID"
$pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_id', $game.Id, '--timed', 300,
    '--terminate_after_timed', '--no_console_stats', '--qpc_time_ms', '--session_name', $session, '--stop_existing_session', '--output_file', "`"$csv`"")
$marks = @()
$limit0 = $null; $vsync0 = $null; $script:engine = $null; $flags0 = $null
try {
    Out-Line "probe: $((Probe 'mode off').Text)"
    Out-Line "probe: $((Probe 'cap 0').Text)"
    $r = Probe "eval $engineLua"
    Out-Line "engine: $($r.Text)"
    if ($r.Text -match '0x([0-9A-F]+)') { $script:engine = [Convert]::ToInt64($Matches[1], 16) } else { throw 'no engine address' }
    $flags0 = [GameMem]::Read($h, $script:engine + 0x750, 4)
    $vt = [BitConverter]::ToInt64([GameMem]::Read($h, $script:engine, 8), 0)
    $slot = [BitConverter]::ToInt64([GameMem]::Read($h, $vt + 0x270, 8), 0)
    $slot2 = [BitConverter]::ToInt64([GameMem]::Read($h, $vt + 0x288, 8), 0)
    Out-Line ("vtable RVA 0x{0:X}; +0x270 (GetMaxTickRate) -> RVA 0x{1:X}; +0x288 -> RVA 0x{2:X}" -f ($vt - $exeBase), ($slot - $exeBase), ($slot2 - $exeBase))
    Out-Line "engine fields: $(Format-Engine)"
    $r = Probe "eval (function() local g = $gus; return g:GetFullName(), g:GetFrameRateLimit(), g:IsVSyncEnabled() end)()"
    Out-Line "GameUserSettings: $($r.Text)"
    if ($r.Text -match ',\s*([\d.]+),\s*(true|false)') { $limit0 = [double]$Matches[1]; $vsync0 = $Matches[2] -eq 'true' }
    Start-Sleep -Seconds 1

    # Each step is "name=action[+action...]"; actions: max<n> (console t.MaxFPS <n>), smooth-off / smooth-on (bit 5
    # of the engine flags, bSmoothFrameRate), fixed-off (bit 6), limit<n> (GameUserSettings SetFrameRateLimit(n) +
    # ApplyNonResolutionSettings), vsync<0|1> (r.VSync).
    $stepList = [ordered]@{}
    foreach ($s in @($Steps -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) { $n, $acts = $s -split '=', 2; $stepList[$n] = @(if ($acts) { $acts -split '\+' }) }
    foreach ($name in $stepList.Keys) {
        foreach ($c in $stepList[$name]) {
            $s = Get-EngineState
            switch -Regex ($c) {
                '^smooth-(off|on)$' {
                    $want = if ($Matches[1] -eq 'on') { [uint32]($s.Flags -bor [uint32]0x20) } else { [uint32]($s.Flags -band [uint32]4294967263) }
                    [GameMem]::Write($h, $script:engine + 0x750, [BitConverter]::GetBytes($want)); Out-Line "  $name`: $c (flags 0x$('{0:X8}' -f $want))"
                }
                '^fixed-off$' { [GameMem]::Write($h, $script:engine + 0x750, [BitConverter]::GetBytes([uint32]($s.Flags -band [uint32]4294967231))); Out-Line "  $name`: $c" }
                '^max(\d+)$' { Out-Line "  $name`: $((Probe "console t.MaxFPS $($Matches[1])").Text)" }
                '^limit(\d+)$' { Out-Line "  $name`: limit $($Matches[1]) -> $((Probe "eval (function() local g = $gus; g:SetFrameRateLimit($($Matches[1])); g:ApplyNonResolutionSettings(); return g:GetFrameRateLimit() end)()").Text)" }
                '^vsync([01])$' { Out-Line "  $name`: $((Probe "console r.VSync $($Matches[1])").Text)" }
                default { throw "unknown action $c" }
            }
        }
        Start-Sleep -Milliseconds ([int]($Settle * 1000))
        $eng = Format-Engine
        $g0 = Get-GtMs; $q0 = Get-QpcMs; $f0 = Get-Frame; $p0 = Get-QpcMs
        Start-Sleep -Seconds $Seconds
        $f1 = Get-Frame; $p1 = Get-QpcMs; $q1 = Get-QpcMs; $g1 = Get-GtMs
        $fps = if ($null -ne $f0 -and $null -ne $f1) { 1000 * ($f1 - $f0) / ($p1 - $p0) } else { $null }
        $marks += [pscustomobject]@{ step = $name; q0 = $q0; q1 = $q1; fps = $fps; gtMs = $(if ($fps) { ($g1 - $g0) / ($fps * ($q1 - $q0) / 1000) }); engine = $eng }
        Out-Line ("[{0:HH:mm:ss}] {1}: {2:N1} game FPS; {3}" -f (Get-Date), $name, $fps, $eng)
    }
} finally {
    if ($null -ne $flags0) { try { [GameMem]::Write($h, $script:engine + 0x750, $flags0); Out-Line "restored engine flags: $(Format-Engine)" } catch { Out-Line "flag restore failed: $_" } }
    if ($null -ne $limit0) {
        $v = if ($vsync0) { 'true' } else { 'false' }
        $r = Probe "eval (function() local g = $gus; g:SetFrameRateLimit($limit0); g:SetVSyncEnabled($v); g:ApplyNonResolutionSettings(); return g:GetFrameRateLimit(), g:IsVSyncEnabled() end)()"
        Out-Line "restored GameUserSettings: $($r.Text)"
        $null = Probe "console r.VSync $(if ($vsync0) { 1 } else { 0 })"
        if ($null -ne $flags0) { Out-Line "engine after restoring the settings: $(Format-Engine)" }
    }
    $null = Probe 'cap 30'; $null = Probe 'mode full'
    if (-not $NoTopmost) { $null = [GameWindow]::SetTopmost($hwnd, $wasTopmost) }
    $null = Start-Process -FilePath $presentMon -ArgumentList @('--session_name', $session, '--terminate_existing_session') -WindowStyle Hidden -PassThru -Wait
    $null = $pm.WaitForExit(15000)
    if (-not $pm.HasExited) { Stop-Process -Id $pm.Id -Force -ErrorAction SilentlyContinue }
    if ($iniBefore) {
        $iniNow = [IO.File]::ReadAllBytes($userIni)
        if ([Convert]::ToBase64String($iniNow) -ne [Convert]::ToBase64String($iniBefore)) {
            # The player's own settings: this test changes them at runtime only, never on disk.
            $vsBefore = ([Text.Encoding]::UTF8.GetString($iniBefore) -split "`n" | Where-Object { $_ -match '^bUseVSync=' }) -join ''
            $vsNow = ([Text.Encoding]::UTF8.GetString($iniNow) -split "`n" | Where-Object { $_ -match '^bUseVSync=' }) -join ''
            [IO.File]::WriteAllBytes($userIni, $iniBefore)
            Out-Line "FAILED: GameUserSettings.ini was written during the test (bUseVSync '$($vsBefore.Trim())' -> '$($vsNow.Trim())'); restored"
            $script:iniWritten = $true
        } else { Out-Line 'GameUserSettings.ini unchanged' }
    }
}

$rows = if (Test-Path $csv) { @(Import-Csv $csv) } else { @() }
Out-Line ''
Out-Line '| step | game FPS | PresentMon FPS | frame time median / p95 ms | frames at 3.10-3.15 ms | game thread ms a frame | engine | present mode |'
Out-Line '|---|---|---|---|---|---|---|---|'
foreach ($m in $marks) {
    $w = @($rows | Where-Object { $t = [double]$_.CPUStartQPCTime; $t -ge $m.q0 -and $t -lt $m.q1 })
    $ft = @($w | ForEach-Object { [double]$_.FrameTime })
    $pmFps = if ($ft.Count) { 1000 * $ft.Count / ($ft | Measure-Object -Sum).Sum } else { $null }
    $at = if ($ft.Count) { @($ft | Where-Object { $_ -ge 3.095 -and $_ -le 3.155 }).Count / $ft.Count } else { $null }
    $mode = ($w | Group-Object PresentMode | Sort-Object Count -Descending | Select-Object -First 1).Name
    $sorted = @($ft | Sort-Object)
    $pct = if ($sorted.Count) { '{0:N2} / {1:N2}' -f $sorted[[int]($sorted.Count / 2)], $sorted[[int]($sorted.Count * 0.95)] } else { '' }
    Out-Line ('| {0} | {1:N1} | {2:N1} | {3} | {4:P0} | {5:N2} | {6} | {7} |' -f $m.step, $m.fps, $pmFps, $pct, $at, $m.gtMs, ($m.engine -replace ' \(flags.*$', ''), $mode)
}
[IO.File]::WriteAllLines((Join-Path $outDir 'summary.txt'), $summary)
Write-Output "summary: $outDir\summary.txt"
if ($script:iniWritten) { exit 1 }
