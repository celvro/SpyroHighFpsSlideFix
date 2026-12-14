<#
.SYNOPSIS
    Game-test script (queue it -Exclusive -Main): records where the game thread spends its time, function by
    function, in the level(s) given, for tools\Analyze-FuncProfile.ps1.

.DESCRIPTION
    In the main game (the coordinator's slot), per level in -Levels (travel and the probe's `settle` when not
    already there; measured only while lib/gamestate reads 3, in play), with the probe in `mode off`, cap 0 and
    r.VSync 0, standing at the level's start:
      1. census: what ticks (tools/profdump.lua census: every actor and component, tick enabled and interval,
         skeletal meshes' update flag and URO, particle systems active and rendered), census_<level>.tsv
      2. -Unsampled s with nothing attached: FPS (the probe's frame counter) and game/render thread CPU ms a frame
      3. -Seconds s of stack samples of the game and render threads (tools\CpuSampler.cs, every 2-4 ms, up to
         -MaxFrames frames deep), samples_<level>.txt: one line per sample, thread index then hex addresses
    Once per run (-NoNames skips): names for the exe's code from the running game, names.tsv and vtables.tsv:
      - every UFunction's native thunk (UFunction::Func, 0xB0 in 4.19) with the function's full name
      - every native class default object's vtable (UClass::ClassDefaultObject 0xF8), with the super class
      - GNatives (the Blueprint VM's opcode table) and the functions UE4SS's log names
    and -Stats: screenshots of the game window before and after each `stat <name>` (shipping builds compile
    most stats out; the pictures show which draw anything).
    Writes build\funcprofile\<stamp>\ (modules.tsv, info.json, the files above).
#>
param([string[]] $Levels, [int] $Seconds = 20, [double] $Unsampled = 5, [int] $MaxFrames = 220, [int] $Budget = 380,
      [int] $TravelTimeout = 90, [int] $SettleTimeout = 60, [switch] $NoNames, [switch] $NoCensus,
      [string] $Stats = 'unit,game,anim,particles')
$ErrorActionPreference = 'Stop'
$scriptStart = Get-Date
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\funcprofile\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
function Say([string] $s) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
$qpcFreq = [Diagnostics.Stopwatch]::Frequency
function Get-QpcMs { [Diagnostics.Stopwatch]::GetTimestamp() * 1000.0 / $qpcFreq }
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }
function Get-Level { ((Probe 'state').Text | Select-String -Pattern 'level=(LS\d+)' | ForEach-Object { $_.Matches[0].Groups[1].Value }) | Select-Object -First 1 }
function Get-GameState {
    for ($i = 0; $i -lt 3; $i++) { $v = ((Probe "eval require('lib.gamestate').current(pawn)").Text -replace '^ok:\s*', '').Trim(); if ($v -match '^\d+$') { return $v }; Start-Sleep -Milliseconds 1100 }
    "unreadable ($v)"
}
Add-Type -Path (Join-Path $RepoRoot 'tools\CpuSampler.cs')
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class GameMem {
    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(int access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr h, IntPtr addr, byte[] buf, IntPtr size, out IntPtr read);
    [DllImport("ntdll.dll")] static extern int NtQueryInformationThread(IntPtr h, int cls, out IntPtr info, int len, IntPtr ret);
    [DllImport("kernel32.dll")] static extern IntPtr OpenThread(int access, bool inherit, int id);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    public static byte[] Read(IntPtr h, long addr, int size) {
        var b = new byte[size]; IntPtr r;
        return ReadProcessMemory(h, new IntPtr(addr), b, new IntPtr(size), out r) ? b : null;
    }
    public static long ReadPtr(IntPtr h, long addr) { var b = Read(h, addr, 8); return b == null ? 0 : BitConverter.ToInt64(b, 0); }
    public static long ThreadStart(int tid) {
        IntPtr h = OpenThread(0x0040, false, tid);
        if (h == IntPtr.Zero) return 0;
        try { IntPtr a; return NtQueryInformationThread(h, 9, out a, IntPtr.Size, IntPtr.Zero) == 0 ? a.ToInt64() : 0; }
        finally { CloseHandle(h); }
    }
}
"@
Add-Type -AssemblyName System.Drawing
Add-Type -Path (Join-Path $RepoRoot 'tools\GameWindow.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
[GameWindow]::SetProcessDPIAware() | Out-Null

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Say 'game not running'; exit 1 }
$hwnd = [GameWindow]::Find($game.Id)
$h = [GameMem]::OpenProcess(0x0410, $false, $game.Id)
$exeMod = $game.MainModule
$base = $exeMod.BaseAddress.ToInt64(); $exeEnd = $base + $exeMod.ModuleMemorySize
$modules = @($game.Modules | ForEach-Object { [pscustomobject]@{ Name = $_.ModuleName; Base = $_.BaseAddress.ToInt64(); Size = $_.ModuleMemorySize } })
[IO.File]::WriteAllLines((Join-Path $outDir 'modules.tsv'), [string[]]@($modules | ForEach-Object { "{0}`t{1:X}`t{2:X}" -f $_.Name, $_.Base, $_.Size }))
# .text bounds from the in-memory header.
$hdr = [GameMem]::Read($h, $base, 0x1000)
$pe = [BitConverter]::ToInt32($hdr, 0x3C); $nsec = [BitConverter]::ToUInt16($hdr, $pe + 6); $optSize = [BitConverter]::ToUInt16($hdr, $pe + 20)
$textLo = 0; $textHi = 0
for ($i = 0; $i -lt $nsec; $i++) { $o = $pe + 24 + $optSize + 40 * $i; if ([Text.Encoding]::ASCII.GetString($hdr, $o, 8).TrimEnd([char]0) -eq '.text') { $textLo = $base + [BitConverter]::ToUInt32($hdr, $o + 12); $textHi = $textLo + [BitConverter]::ToUInt32($hdr, $o + 8) } }
function In-Text([long] $a) { $a -ge $textLo -and $a -lt $textHi }
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
function Get-ThreadTimes { $game.Refresh(); $t = @{}; foreach ($x in $game.Threads) { try { $t[$x.Id] = $x.TotalProcessorTime.TotalMilliseconds } catch { } }; $t }
Say ("game {0}, started {1:HH:mm:ss}, exe base 0x{2:X}, .text 0x{3:X}-0x{4:X}; game thread {5}" -f $game.Id, $game.StartTime, $base, ($textLo - $base), ($textHi - $base), $mainThread)
$info = [ordered]@{ pid = $game.Id; gameStarted = $game.StartTime.ToString('o'); base = ('{0:X}' -f $base); exe = $exeMod.FileName
    exeSize = (Get-Item $exeMod.FileName).Length; exeTime = (Get-Item $exeMod.FileName).LastWriteTimeUtc.ToString('o'); maxFrames = $MaxFrames; levels = @() }

function Save-Window([string] $path) {
    $r = [GameWindow]::Rect($hwnd)
    $w = $r.R - $r.L; $hh = $r.B - $r.T
    $bmp = New-Object Drawing.Bitmap $w, $hh
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size)
    $g.Dispose(); $bmp.Save($path, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}

$wasTopmost = [GameWindow]::IsTopmost($hwnd)
$null = [GameWindow]::SetTopmost($hwnd, $true)
$failed = $null; $bad = 0
try {
    # Names, once.
    if (-not $NoNames) {
        $t0 = Get-Date
        $namesLua = (Join-Path $outDir 'names_lua.tsv') -replace '\\', '/'
        $r = Probe "eval return require('tools.profdump').names('$namesLua')" 180
        Say ("names: {0} ({1:N0} s)" -f $r.Text, ((Get-Date) - $t0).TotalSeconds)
        $names = [Collections.Generic.List[string]]::new()
        $vt = [Collections.Generic.List[string]]::new()
        $classes = @{}
        $seenVt = @{}
        foreach ($line in [IO.File]::ReadLines($namesLua)) {
            $p = $line -split "`t"
            if ($p[0] -eq 'F') {
                $func = [GameMem]::ReadPtr($h, [Convert]::ToInt64($p[1], 16) + 0xB0)
                if (In-Text $func) { $names.Add(("{0:X}`tnative`t{1}" -f ($func - $base), $p[2])) }
            } elseif ($p[0] -eq 'C') { $classes[$p[1]] = $p }
        }
        foreach ($c in $classes.Values) {
            if ($c[4] -notlike 'Class /Script/*') { continue }   # Blueprint classes share their native parent's vtable
            $cdo = [Convert]::ToInt64($c[2], 16); if (-not $cdo) { continue }
            $vtab = [GameMem]::ReadPtr($h, $cdo)
            if (-not $vtab -or $seenVt.ContainsKey($vtab)) { continue }
            $seenVt[$vtab] = 1
            $bytes = [GameMem]::Read($h, $vtab, 8 * 700)
            if (-not $bytes) { $bytes = [GameMem]::Read($h, $vtab, 8 * 200) }
            if (-not $bytes) { continue }
            $slots = [Collections.Generic.List[string]]::new()
            for ($k = 0; $k -lt $bytes.Length / 8; $k++) { $f = [BitConverter]::ToInt64($bytes, 8 * $k); if (-not (In-Text $f)) { break }; $slots.Add(('{0:X}' -f ($f - $base))) }
            $super = $classes[$c[3]]
            $vt.Add(("{0}`t{1}`t{2:X}`t{3}" -f ($c[4] -replace '^Class ', ''), $(if ($super) { $super[4] -replace '^Class ', '' } else { '' }), ($vtab - $base), ($slots -join ',')))
        }
        # GNatives and UE4SS's own anchors, from this launch's UE4SS.log.
        # The game holds the log open for writing: read it with sharing allowed.
        $fs = [IO.File]::Open((Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'), 'Open', 'Read', 'ReadWrite')
        try { $log = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
        $gn = [regex]::Matches($log, 'Found GNatives: 0x([0-9a-fA-F]+)') | Select-Object -Last 1
        if ($gn) {
            $tbl = [GameMem]::Read($h, [Convert]::ToInt64($gn.Groups[1].Value, 16), 8 * 256)
            for ($k = 0; $k -lt 256; $k++) { $f = [BitConverter]::ToInt64($tbl, 8 * $k); if (In-Text $f) { $names.Add(("{0:X}`tgnatives`tGNatives[0x{1:X2}]" -f ($f - $base), $k)) } }
        }
        foreach ($m in [regex]::Matches($log, '(?m)(?:Found ([^:\r\n]+): 0x([0-9a-fA-F]+)|^\S+ \S+ ([A-Za-z_:]+) address (?:\(vtable: 0x[0-9a-fA-F]+; scan: )?0x([0-9a-fA-F]+))')) {
            $n = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[3].Value }
            $a = [Convert]::ToInt64($(if ($m.Groups[2].Success) { $m.Groups[2].Value } else { $m.Groups[4].Value }), 16)
            if (In-Text $a) { $names.Add(("{0:X}`tue4ss`t{1}" -f ($a - $base), $n)) }
        }
        [IO.File]::WriteAllLines((Join-Path $outDir 'names.tsv'), [string[]]($names | Select-Object -Unique))
        [IO.File]::WriteAllLines((Join-Path $outDir 'vtables.tsv'), [string[]]$vt)
        Say ("names: {0} native thunks and anchors, {1} native vtables ({2:N0} s)" -f $names.Count, $vt.Count, ((Get-Date) - $t0).TotalSeconds)
    }

    $levelList = @(if ($Levels) { $Levels | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ } } else { Get-Level })
    $perLevel = 25 + $Unsampled + $Seconds * 1.6 + 10
    $first = $true
    foreach ($lv in $levelList) {
        if (((Get-Date) - $scriptStart).TotalSeconds + $perLevel -gt $Budget) { Say "budget $Budget s: not started $lv"; break }
        if ($lv -ne (Get-Level)) {
            $null = Probe 'mode full'
            $tr = Probe "travel $lv" $TravelTimeout
            if (-not $tr.Ok) { Say "$lv INVALID, travel failed: $($tr.Text)"; $bad++; continue }
            $st = Probe "settle level=$lv quiet=1.5 timeout=$SettleTimeout" ($SettleTimeout + 10)
            if (-not $st.Ok) { Say "$lv INVALID, not settled: $($st.Text)"; $bad++; continue }
        }
        $gs = Get-GameState
        if ($gs -ne '3') { Say "$lv INVALID, game state $gs (3 is in play)"; $bad++; continue }
        $null = Probe 'mode off'; $null = Probe 'cap 0'; $null = Probe 'console r.VSync 0'
        $lvInfo = [ordered]@{ level = $lv }
        if (-not $NoCensus) {
            $t0 = Get-Date
            $cpath = (Join-Path $outDir "census_$lv.tsv") -replace '\\', '/'
            $r = Probe "eval return require('tools.profdump').census('$cpath')" 120
            $lvInfo.census = $r.Text
            Say ("{0} census: {1} ({2:N1} s)" -f $lv, $r.Text, ((Get-Date) - $t0).TotalSeconds)
        }
        if ($first -and $Stats) { try {
            Start-Sleep -Seconds 1
            Save-Window (Join-Path $outDir "stat_none_$lv.png")
            foreach ($s in ($Stats -split ',')) {
                $null = Probe "console stat $s"; Start-Sleep -Milliseconds 1200
                Save-Window (Join-Path $outDir "stat_${s}_$lv.png")
                $null = Probe "console stat $s"; Start-Sleep -Milliseconds 400
            }
            Say "stat screenshots: $($Stats -split ',' -join ', ')"
        } catch { Say "stat screenshots failed: $_" } }
        Start-Sleep -Seconds 2
        $a = Get-ThreadTimes; $f0 = Get-Frame; $q0 = Get-QpcMs
        Start-Sleep -Milliseconds ([int]($Unsampled * 1000))
        $f1 = Get-Frame; $q1 = Get-QpcMs; $b = Get-ThreadTimes
        $fps = 1000 * ($f1 - $f0) / ($q1 - $q0); $frames = $fps * ($q1 - $q0) / 1000
        $d = @{}; foreach ($id in $b.Keys) { if ($a.ContainsKey($id)) { $d[$id] = $b[$id] - $a[$id] } }
        $render = $d.Keys | Where-Object { $_ -ne $mainThread -and ($s0 = [GameMem]::ThreadStart($_)) -ge $base -and $s0 -lt $exeEnd } | Sort-Object { $d[$_] } -Descending | Select-Object -First 1
        $lvInfo.fps = [math]::Round($fps, 1); $lvInfo.gameMs = [math]::Round($d[$mainThread] / $frames, 3); $lvInfo.renderMs = [math]::Round($d[$render] / $frames, 3)
        $lvInfo.frameMs = [math]::Round(1000 / $fps, 3); $lvInfo.renderThread = $render
        Say ("{0}: {1:N1} FPS unsampled, game thread {2:N3} ms, render thread {3:N3} ms a frame" -f $lv, $fps, $lvInfo.gameMs, $lvInfo.renderMs)
        $f0 = Get-Frame; $q0 = Get-QpcMs
        $samples = [CpuSampler]::Sample($game.Id, [int[]]@($mainThread, $render), $Seconds * 1000, $MaxFrames)
        $f1 = Get-Frame; $q1 = Get-QpcMs
        $lvInfo.sampledFps = [math]::Round(1000 * ($f1 - $f0) / ($q1 - $q0), 1); $lvInfo.walkMicros = [math]::Round([CpuSampler]::WalkMicros)
        $lines = [Collections.Generic.List[string]]::new($samples.Count)
        foreach ($s in $samples) { $lines.Add(($s | ForEach-Object { '{0:X}' -f $_ }) -join ' ') }
        [IO.File]::WriteAllLines((Join-Path $outDir "samples_$lv.txt"), $lines)
        $lvInfo.samples = $samples.Count
        Say ("{0}: {1} samples, {2:N1} FPS while sampled, {3} us a walk" -f $lv, $samples.Count, $lvInfo.sampledFps, $lvInfo.walkMicros)
        $null = Probe 'mode full'
        $gs = Get-GameState
        if ($gs -ne '3') { $lvInfo.note = "INVALID: game state $gs after sampling"; $bad++; Say "$lv $($lvInfo.note)" }
        $info.levels += $lvInfo
        $first = $false
    }
} catch { $failed = "$_"; Say "FAILED: $_" } finally {
    $null = Probe 'cap 30'; $null = Probe 'mode full'
    $null = [GameWindow]::SetTopmost($hwnd, $wasTopmost)
    $info | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $outDir 'info.json') -Encoding ascii
}
Say "out: $outDir (report: tools\Analyze-FuncProfile.ps1 -Dir $outDir)"
if ($failed -or $bad) { exit 1 }
