<#
.SYNOPSIS
    Game-test script (queue -Exclusive, -Level <a level>): what the game's busiest threads do inside Windows and
    the graphics driver, by function, standing uncapped with the probe in `mode off`; optionally once per
    console setting (-Variants).

.DESCRIPTION
    cpu_profile.ps1 files every sample whose innermost frame is in ntdll/kernel32/kernelbase/win32u/user32/gdi32
    under "os", and it samples a thread whether it runs or waits, so its "os" share mixes Windows work with
    waiting. This splits it. Per variant:
      1. -Seconds unsampled: CPU per game frame (user and kernel) of the game thread (the process's first thread)
         and the next -Threads busiest, frames from the probe's frame counter (`ping`).
      2. -Seconds sampled (tools\CpuSampler.cs): each sample's innermost frame names a module. A sample in a
         Windows module (under %windir%, graphics driver DLLs apart) whose innermost function is a wait
         (NtWaitFor*, NtDelayExecution, the vblank wait, ...) counts as waiting and is left out of the CPU shares.
      3. Per thread: the share of its running samples by module kind (game, windows, driver, ue4ss, other), scaled
         to ms per frame by step 1; the Windows functions it was in (innermost, from export names, since no PDBs
         are fetched); the Windows API the thread called to get there (the outermost Windows frame), the module
         that called it, and the first frame outside Windows and the driver (module+offset: who asked).
    Writes build\ostime\<stamp>\summary.txt.

.PARAMETER Variants
    Comma-separated "label=console command[;command...]" run in order after an as-is pass, each keeping the
    ones before (e.g. 'vsync0=r.VSync 0,vsync1=r.VSync 1'). The coordinator restarts the game per test, so
    nothing outlives the run.
#>
param([int] $Seconds = 8, [double] $Settle = 2.5, [int] $Threads = 3, [int] $Top = 12, [string] $Variants = '')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\ostime\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$summary = [Collections.Generic.List[string]]::new()
function Out-Line([string] $s) { $summary.Add($s); Write-Output $s }
function Probe([string] $command, [int] $timeout = 20) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }

Add-Type -Path (Join-Path $RepoRoot 'tools\CpuSampler.cs')
$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output 'game not running'; exit 1 }
$gamePid = $game.Id
function Get-ThreadTimes {
    $game.Refresh(); $h = @{}
    foreach ($t in $game.Threads) { try { $h[$t.Id] = @($t.TotalProcessorTime.TotalMilliseconds, $t.UserProcessorTime.TotalMilliseconds, $t.PrivilegedProcessorTime.TotalMilliseconds) } catch { } }
    $h
}
$windir = $env:windir.TrimEnd('\') + '\'
$waitRx = '^(Nt|Zw)(WaitFor|DelayExecution|RemoveIoCompletion|SignalAndWait|UserMsgWaitForMultipleObjects|WaitForAlertByThreadId|WaitForWorkViaWorkerFactory|AlertThreadByThreadId)|^(NtUserGetMessage|NtUserWaitMessage|NtGdiDdDDIWaitForVerticalBlankEvent2?|NtGdiDdDDIWaitForSynchronizationObject\w*)$'
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id

function Measure-Variant([string] $label) {
    Start-Sleep -Milliseconds ([int]($Settle * 1000))
    $a = Get-ThreadTimes; Start-Sleep -Milliseconds 1500; $b = Get-ThreadTimes
    $busy = @($b.Keys | Where-Object { $a.ContainsKey($_) } | ForEach-Object { [pscustomobject]@{ Id = $_; Ms = $b[$_][0] - $a[$_][0] } } | Sort-Object Ms -Descending)
    $tids = @($mainThread) + @($busy | Where-Object { $_.Id -ne $mainThread } | Select-Object -First ($Threads - 1) | ForEach-Object { $_.Id })

    # 1. Unsampled window.
    $t0 = Get-ThreadTimes; $f0 = Get-Frame; $sw = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Seconds $Seconds
    $t1 = Get-ThreadTimes; $f1 = Get-Frame; $wall = $sw.Elapsed.TotalMilliseconds
    $frames = $f1 - $f0
    Out-Line ''
    Out-Line ("######## {0}: {1} game frames in {2:N1} s, {3:N1} FPS (probe frame counter)" -f $label, $frames, ($wall / 1000), (1000 * $frames / $wall))
    $per = @{}
    foreach ($id in $tids) {
        $d = @(0, 1, 2 | ForEach-Object { $t1[$id][$_] - $t0[$id][$_] })
        $per[$id] = $d[0] / $frames
        $name = if ($id -eq $mainThread) { 'game thread' } else { "thread $id" }
        Out-Line ("  {0,-12} {1,6} {2:N3} ms/frame  (user {3:N3}, kernel {4:N3})  {5:N1}% busy" -f $name, $id, $per[$id], ($d[1] / $frames), ($d[2] / $frames), (100 * $d[0] / $wall))
    }
    $procMs = ($t1.Keys | Where-Object { $t0.ContainsKey($_) } | ForEach-Object { $t1[$_][0] - $t0[$_][0] } | Measure-Object -Sum).Sum
    Out-Line ("  whole process {0:N3} ms/frame" -f ($procMs / $frames))

    # 2. Sampled window.
    $game.Refresh()
    $mods = @($game.Modules | ForEach-Object {
        $base = [uint64]$_.BaseAddress.ToInt64()
        [pscustomobject]@{ N = $_.ModuleName; B = $base; E = $base + [uint64]$_.ModuleMemorySize; P = $_.FileName }
    } | Sort-Object B)
    function Get-Mod([uint64] $pc) {
        $lo = 0; $hi = $mods.Count - 1
        while ($lo -le $hi) {
            $mid = [int](($lo + $hi) / 2); $m = $mods[$mid]
            if ($pc -lt $m.B) { $hi = $mid - 1 } elseif ($pc -ge $m.E) { $lo = $mid + 1 } else { return $m }
        }
        $null
    }
    function Get-Kind($m) {
        if (-not $m) { return 'unknown' }
        if ($m.N -match '^(?i)(d3d|dxgi|nvwgf|nvd3d|nvldumd|nvgpucomp|nvapi|nvoglv)') { return 'driver' }
        if ($m.N -match '^(?i)Spyro-Win64-Shipping') { return 'game' }
        if ($m.N -match '^(?i)UE4SS') { return 'ue4ss' }
        if ($m.P -and $m.P.StartsWith($windir, [StringComparison]::OrdinalIgnoreCase)) { return 'windows' }
        return 'other'
    }
    $f2 = Get-Frame; $sw.Restart()
    $samples = [CpuSampler]::Sample($gamePid, [int[]]$tids, $Seconds * 1000, 64)
    $f3 = Get-Frame; $wall2 = $sw.Elapsed.TotalMilliseconds
    Out-Line ("  sampled {0:N1} s: {1} samples, {2:N1} FPS while sampling (each walk held a thread {3:N0} us)" -f ($wall2 / 1000), $samples.Count, (1000 * ($f3 - $f2) / $wall2), [CpuSampler]::WalkMicros)

    $rows = foreach ($s in $samples) {
        $leafMod = Get-Mod $s[1]; $kind = Get-Kind $leafMod
        $entry = $null; $caller = $null; $origin = $null
        if ($kind -eq 'windows' -or $kind -eq 'driver') {
            $k = 1
            if ($kind -eq 'windows') { while ($k + 1 -lt $s.Length -and (Get-Kind (Get-Mod $s[$k + 1])) -eq 'windows') { $k++ } }
            $entry = $s[$k]
            $cm = if ($k + 1 -lt $s.Length) { Get-Mod $s[$k + 1] } else { $null }
            $caller = if ($cm) { $cm.N } else { '?' }
            for ($j = $k + 1; $j -lt $s.Length; $j++) {
                $om = Get-Mod $s[$j]; $ok = Get-Kind $om
                if ($ok -ne 'windows' -and $ok -ne 'driver') { $origin = if ($om) { '{0}+0x{1:x}' -f $om.N, ($s[$j] - $om.B) } else { '?' }; break }
            }
        }
        [pscustomobject]@{ T = [int]$s[0]; Kind = $kind; Leaf = $s[1]; LeafMod = $(if ($leafMod) { $leafMod.N } else { '?' }); Entry = $entry; EntryMod = $(if ($entry) { (Get-Mod $entry).N }); Caller = $caller; Origin = $(if ($origin) { $origin } else { '-' }) }
    }
    $addrs = @($rows | Where-Object { $_.Kind -eq 'windows' } | ForEach-Object { $_.Leaf; $_.Entry } | Sort-Object -Unique)
    $names = @{}
    if ($addrs.Count) {
        $resolved = [CpuSampler]::Resolve($gamePid, [uint64[]]$addrs)
        for ($i = 0; $i -lt $addrs.Count; $i++) { $names[$addrs[$i]] = if ($resolved[$i]) { $resolved[$i] -replace '\+0x[0-9a-f]+$', '' } else { '?' } }
    }
    foreach ($r in $rows) {
        if ($r.Kind -ne 'windows') { continue }
        $r | Add-Member LeafName ("{0}!{1}" -f $r.LeafMod, $names[$r.Leaf])
        $r | Add-Member EntryName ("{0}!{1}" -f $r.EntryMod, $names[$r.Entry])
        if ($names[$r.Leaf] -match $waitRx) { $r.Kind = 'waiting' }
    }
    function Get-Origins($group) {
        (($group.Group | Group-Object Origin | Sort-Object Count -Descending | Select-Object -First 3 | ForEach-Object { '{0} {1:N0}%' -f $_.Name, (100 * $_.Count / $group.Count) }) -join ', ')
    }

    for ($ti = 0; $ti -lt $tids.Count; $ti++) {
        $id = $tids[$ti]
        $mine = @($rows | Where-Object { $_.T -eq $ti })
        $running = @($mine | Where-Object { $_.Kind -ne 'waiting' })
        if (-not $running.Count) { continue }
        $scale = $per[$id] / $running.Count
        $name = if ($id -eq $mainThread) { 'game thread' } else { "thread $id" }
        Out-Line ''
        Out-Line ("== {0} ({1}): {2} samples, {3:N1}% waiting; running samples by module, ms per frame of its {4:N3}:" -f $name, $id, $mine.Count, (100 * ($mine.Count - $running.Count) / [math]::Max(1, $mine.Count)), $per[$id])
        foreach ($g in ($running | Group-Object Kind | Sort-Object Count -Descending)) {
            Out-Line ("  {0,-10} {1,5:N1}%  {2:N3} ms" -f $g.Name, (100 * $g.Count / $running.Count), ($g.Count * $scale))
        }
        foreach ($g in ($running | Where-Object { $_.Kind -eq 'other' -or $_.Kind -eq 'driver' } | Group-Object LeafMod | Sort-Object Count -Descending | Select-Object -First 6)) {
            Out-Line ("    {0,-28} {1:N3} ms  from {2}" -f $g.Name, ($g.Count * $scale), (Get-Origins $g))
        }
        $win = @($running | Where-Object { $_.Kind -eq 'windows' })
        if ($win.Count) {
            Out-Line '  in Windows, innermost function:'
            foreach ($g in ($win | Group-Object LeafName | Sort-Object Count -Descending | Select-Object -First $Top)) {
                Out-Line ("    {0:N3} ms  {1}" -f ($g.Count * $scale), $g.Name)
            }
            Out-Line '  in Windows, the API called (outermost Windows frame) <- calling module, from (first frame outside Windows and the driver):'
            foreach ($g in ($win | Group-Object { "$($_.EntryName) <- $($_.Caller)" } | Sort-Object Count -Descending | Select-Object -First $Top)) {
                Out-Line ("    {0:N3} ms  {1}  from {2}" -f ($g.Count * $scale), $g.Name, (Get-Origins $g))
            }
        }
        $waits = @($mine | Where-Object { $_.Kind -eq 'waiting' })
        if ($waits.Count) {
            Out-Line '  waiting (share of all its samples): innermost function <- API called <- calling module, from:'
            foreach ($g in ($waits | Group-Object { "$($_.LeafName) <- $($_.EntryName) <- $($_.Caller)" } | Sort-Object Count -Descending | Select-Object -First 6)) {
                Out-Line ("    {0,5:N1}%  {1}  from {2}" -f (100 * $g.Count / $mine.Count), $g.Name, (Get-Origins $g))
            }
        }
    }
}

try {
    Out-Line "probe: $((Probe 'mode off').Text)"
    Out-Line "probe: $((Probe 'cap 0').Text)"
    Measure-Variant 'as-is'
    foreach ($v in @($Variants -split ',' | Where-Object { $_.Trim() })) {
        $label, $commands = $v -split '=', 2
        foreach ($c in @($commands -split ';' | Where-Object { $_.Trim() })) { Out-Line "probe console $($c.Trim()): $((Probe "console $($c.Trim())").Text)" }
        Measure-Variant $label.Trim()
    }
}
finally {
    $null = Probe 'cap 30'
    $null = Probe 'mode full'
    [IO.File]::WriteAllLines((Join-Path $outDir 'summary.txt'), $summary)
    Write-Output "summary: $outDir\summary.txt"
}
