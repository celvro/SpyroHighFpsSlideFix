<#
.SYNOPSIS
    Game-test script (queue it -Exclusive): where the game's CPU time goes, game thread against render thread,
    and how much of the game thread is Lua (UE4SS), with the fix mod on and off.

.DESCRIPTION
    Runs in spare game copy -Copy (default h, not a coordinator slot; its own settings kept), standing still in
    -Level uncapped, once per -Configs entry:
      fix     the fix mod and the probe (probe in `mode replay actors=off`, its cheapest per-frame mode)
      nofix   the probe alone (the fix mod's enabled.txt taken away in the copy for that launch)
    Each launch measures two windows from one PresentMon capture:
      1. -Seconds with nothing attached: FPS, CPUBusy/GPUBusy, and every thread's CPU time per frame
         (Process.Threads), so the game thread (the process's first thread) and the render thread (the busiest
         other one) are told apart.
      2. -Seconds with tools\CpuSampler.cs suspending the game and render threads every ~5-9 ms and walking their
         stacks. Each sample is put in one bucket by its frames:
           lua-vm       the instruction is in Lua's own code (interpreter, GC; LuaRaw in UE4SS's linker map)
           lua-ue4ss    in UE4SS's code, with Lua below it on the stack (bindings: property reads, calls)
           lua-engine   in the game or anything else, with Lua below it (engine code a Lua call ran)
           ue4ss        in UE4SS's code with no Lua below it (its engine hooks)
           driver       in the graphics driver / D3D / DXGI
           os           in ntdll, kernel32/kernelbase, win32u (waits, sleeps, syscalls)
           game         the game exe, not under Lua
         FPS in this window shows what the sampling cost (the sampled thread is held ~0.4 ms per walk).
    Writes build\cpuprofile\<stamp>\summary.txt (also printed) and samples_<config>.json.
#>
param([string] $Copy = 'h', [string] $Level = 'LS102', [string[]] $Configs = @('fix', 'nofix'), [int] $Seconds = 12,
      [string] $Window = '0,0,1296,759')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$dir = Join-Path $copyRoot $Copy
$presentMon = 'C:\Program Files (x86)\CapFrameX\PresentMon\PresentMon-2.2.0-x64.exe'
$map = 'C:\ue4ss\bld\Game__Shipping__Win64\bin\UE4SS.map'
$stamp = Get-Date -Format yyyyMMdd_HHmmss
$outDir = Join-Path $RepoRoot "build\cpuprofile\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$gameIndex = [int]$Level.Substring(2, 1) - 1
$savedEnv = $env:SPYRO_GAME_DIR
Add-Type -Path (Join-Path $RepoRoot 'tools\CpuSampler.cs')

$summary = [Collections.Generic.List[string]]::new()
function Say([string] $s) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
function Out-Line([string] $s) { $summary.Add($s); Write-Host $s }
function Invoke-In([string] $gameDir, [string] $command, [int] $timeout = 30) {
    $old = $env:SPYRO_GAME_DIR
    $env:SPYRO_GAME_DIR = $gameDir
    try { $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim() }
    finally { $env:SPYRO_GAME_DIR = $old }
    return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Write-NoBom([string] $path, [string] $text) { [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false)) }

# UE4SS.dll's functions from the linker map of the build that is deployed (same DLL): RVA, name, and whether it
# is Lua's own code (object files from the LuaRaw library).
$base = 0x180000000
$symList = [Collections.Generic.List[object]]::new()
if (Test-Path $map) {
    foreach ($l in [IO.File]::ReadLines($map)) {
        $m = [regex]::Match($l, '^\s0001:[0-9a-fA-F]{8}\s+(\S+)\s+([0-9a-fA-F]{16})\s+f?\s*(\S*)')
        if ($m.Success) {
            $addr = [uint64]('0x' + $m.Groups[2].Value)
            if ($addr -ge $base) { $symList.Add([pscustomobject]@{ Rva = $addr - $base; Name = $m.Groups[1].Value; Lua = $m.Groups[3].Value -like 'LuaRaw:*' }) }
        }
    }
}
$syms = @($symList | Sort-Object Rva)
$symRvas = [uint64[]]@($syms | ForEach-Object { $_.Rva })
Say "$($syms.Count) UE4SS functions from the map ($(@($syms | Where-Object Lua).Count) of them Lua's)"
function Find-Sym([uint64] $rva) {
    if (-not $symRvas.Count) { return $null }
    $i = [array]::BinarySearch($symRvas, $rva)
    if ($i -lt 0) { $i = (-$i) - 2 }
    if ($i -lt 0) { return $null }
    $syms[$i]
}

$cfgDir = $null
$gc = Get-Content (Join-Path $dir 'gamecopy.json') -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
$fixEnabled = Join-Path $dir 'Falcon\Binaries\Win64\ue4ss\Mods\HighFpsSlidingAndJumpFix\enabled.txt'
$backup = Join-Path $RepoRoot "build\initweak\pristine_$Copy"

function Stop-Copy {
    foreach ($p in Get-GameProcesses -Dir $dir) { $null = $p.CloseMainWindow(); if (-not $p.WaitForExit(20000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    Start-Sleep -Seconds 1
}
function Start-Copy {
    Stop-Copy
    Write-NoBom (Join-Path $dir 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe\resume.txt') "$Level $gameIndex 0`r`n"
    $env:SPYRO_GAME_DIR = $dir
    try { & (Join-Path $RepoRoot 'tools\Restart-Game.ps1') -Wait 150 2>&1 | ForEach-Object { Say "  [restart] $_" } }
    finally { $env:SPYRO_GAME_DIR = $savedEnv }
    $s = Invoke-In $dir 'state' 20
    if (-not ($s.Ok -and $s.Text -match "level=$Level ")) { throw "copy $Copy is not in $Level after the restart: $($s.Text)" }
    $null = Invoke-In $dir 'mode replay actors=off' 10
    $null = Invoke-In $dir 'cap 0' 10
    Start-Sleep -Seconds 5
}

function Get-ThreadTimes($proc) {
    $proc.Refresh()
    $h = @{}
    foreach ($t in $proc.Threads) { try { $h[$t.Id] = [pscustomobject]@{ Ms = $t.TotalProcessorTime.TotalMilliseconds; Start = $t.StartTime } } catch { } }
    $h
}

function Get-Bucket([uint64[]] $frames, $mods, [ref] $selfSym) {
    $selfSym.Value = $null
    $luaBelow = $false
    for ($k = 1; $k -lt $frames.Length; $k++) {
        $pc = $frames[$k]
        if ($pc -ge $mods.UeBase -and $pc -lt $mods.UeEnd) { $s = Find-Sym ($pc - $mods.UeBase); if ($s -and $s.Lua) { $luaBelow = $true; break } }
    }
    $top = $frames[0]
    $mod = $null
    foreach ($m in $mods.List) { if ($top -ge $m.B -and $top -lt $m.E) { $mod = $m.N; break } }
    if ($top -ge $mods.UeBase -and $top -lt $mods.UeEnd) {
        $s = Find-Sym ($top - $mods.UeBase)
        $selfSym.Value = if ($s) { $s.Name } else { '?' }
        if ($s -and $s.Lua) { return 'lua-vm' }
        if ($luaBelow) { return 'lua-ue4ss' }
        return 'ue4ss'
    }
    if ($luaBelow) { return 'lua-engine' }
    if ($mod -match '^(?i)(d3d|dxgi|nvwgf|nvd3d|atidx|aticfx|amdx|igd|nvldumd|nvgpucomp)') { return 'driver' }
    if ($mod -match '^(?i)(ntdll|kernel32|kernelbase|win32u|user32|gdi32)') { return 'os' }
    if ($mod -match '^(?i)Spyro-Win64-Shipping') { return 'game' }
    return "other:$mod"
}

function Measure-Config([string] $config) {
    if ($config -eq 'nofix') { Remove-Item $fixEnabled -ErrorAction SilentlyContinue } else { Write-NoBom $fixEnabled '' }
    Start-Copy
    $proc = @(Get-GameProcesses -Dir $dir -Names 'Spyro-Win64-Shipping')[0]
    if (-not $proc) { throw "no game process in $dir" }
    $mods = [pscustomobject]@{ List = @(); UeBase = [uint64]0; UeEnd = [uint64]0 }
    $mods.List = @($proc.Modules | ForEach-Object { [pscustomobject]@{ N = $_.ModuleName; B = [uint64]$_.BaseAddress.ToInt64(); E = [uint64]$_.BaseAddress.ToInt64() + [uint64]$_.ModuleMemorySize } })
    $ue = $mods.List | Where-Object N -eq 'UE4SS.dll' | Select-Object -First 1
    if ($ue) { $mods.UeBase = $ue.B; $mods.UeEnd = $ue.E }

    $csv = Join-Path $outDir "$config.csv"
    $pm = Start-Process -FilePath $presentMon -PassThru -WindowStyle Hidden -ArgumentList @('--process_name',
        'Spyro-Win64-Shipping.exe', '--timed', (2 * $Seconds + 6), '--terminate_after_timed', '--no_console_stats',
        '--stop_existing_session', '--output_file', "`"$csv`"")
    Start-Sleep -Milliseconds 1500
    # Window 1: nothing attached.
    $a0 = ((Get-Date) - $pm.StartTime).TotalMilliseconds
    $tt0 = Get-ThreadTimes $proc
    Start-Sleep -Seconds $Seconds
    $tt1 = Get-ThreadTimes $proc
    $a1 = ((Get-Date) - $pm.StartTime).TotalMilliseconds
    $threads = @(foreach ($id in $tt1.Keys) { if ($tt0.ContainsKey($id)) {
        [pscustomobject]@{ Id = $id; Ms = $tt1[$id].Ms - $tt0[$id].Ms; Start = $tt1[$id].Start; Name = [CpuSampler]::ThreadName($id) } } })
    $gt = $threads | Sort-Object Start, Id | Select-Object -First 1
    $rt = $threads | Where-Object Id -ne $gt.Id | Sort-Object Ms -Descending | Select-Object -First 1
    # Window 2: sampled.
    $b0 = ((Get-Date) - $pm.StartTime).TotalMilliseconds
    $samples = [CpuSampler]::Sample($proc.Id, [int[]]@($gt.Id, $rt.Id), $Seconds * 1000, 96)
    $b1 = ((Get-Date) - $pm.StartTime).TotalMilliseconds
    $null = $pm.WaitForExit(($Seconds + 30) * 1000)

    $rows = @(Import-Csv $csv | Where-Object { $_.ProcessID -eq "$($proc.Id)" })
    function Get-Window($lo, $hi) {
        $w = @($rows | Where-Object { $t = [double]$_.CPUStartTime; $t -ge $lo -and $t -lt $hi })
        $sum = ($w | ForEach-Object { [double]$_.FrameTime } | Measure-Object -Sum).Sum
        [pscustomobject]@{ Frames = $w.Count; Fps = if ($sum) { 1000 * $w.Count / $sum } else { 0 }
            Cpu = ($w | ForEach-Object { [double]$_.CPUBusy } | Measure-Object -Average).Average
            Gpu = ($w | ForEach-Object { [double]$_.GPUBusy } | Measure-Object -Average).Average }
    }
    $w1 = Get-Window $a0 $a1
    $w2 = Get-Window $b0 $b1
    $frames1 = [math]::Max(1, $w1.Frames)

    Out-Line ''
    Out-Line "== $config ($Level, copy $Copy, uncapped, standing still)"
    Out-Line ("unsampled: {0:N1} FPS, {1:N3} ms a frame, CPUBusy {2:N2} ms, GPUBusy {3:N2} ms" -f $w1.Fps, (1000 / [math]::Max(1, $w1.Fps)), $w1.Cpu, $w1.Gpu)
    Out-Line ("sampled:   {0:N1} FPS (sampling held each thread {1:N0} us per walk)" -f $w2.Fps, [CpuSampler]::WalkMicros)
    Out-Line 'threads, CPU ms per frame (unsampled window):'
    foreach ($t in ($threads | Sort-Object Ms -Descending | Select-Object -First 8)) {
        $role = if ($t.Id -eq $gt.Id) { 'game thread' } elseif ($t.Id -eq $rt.Id) { 'render thread?' } else { '' }
        Out-Line ("  {0,6} {1,7:N3} ms/frame {2,5:N1}% busy  {3} {4}" -f $t.Id, ($t.Ms / $frames1), (100 * $t.Ms / ($a1 - $a0)), $role, $t.Name)
    }
    $json = @()
    foreach ($ti in 0, 1) {
        $label = if ($ti -eq 0) { 'game thread' } else { 'render thread' }
        $busyMs = $(if ($ti -eq 0) { $gt.Ms } else { $rt.Ms }) / $frames1
        $mine = @($samples | Where-Object { $_[0] -eq $ti })
        $counts = @{}; $self = @{}
        foreach ($s in $mine) {
            $fr = [uint64[]]$s[1..($s.Length - 1)]
            $sym = $null
            $b = Get-Bucket $fr $mods ([ref]$sym)
            $counts[$b] = 1 + [int]$counts[$b]
            if ($sym) { $self[$sym] = 1 + [int]$self[$sym] }
            $json += , @($ti, $b, $sym)
        }
        $n = [math]::Max(1, $mine.Count)
        $frameMs = 1000 / [math]::Max(1, $w1.Fps)
        Out-Line ("$label`: {0} samples, busy {1:N3} ms of a {2:N3} ms frame" -f $mine.Count, $busyMs, $frameMs)
        foreach ($k in ($counts.Keys | Sort-Object { -$counts[$_] })) {
            Out-Line ("  {0,-12} {1,5:N1}%  ~{2:N3} ms/frame" -f $k, (100 * $counts[$k] / $n), ($frameMs * $counts[$k] / $n))
        }
        $luaShare = (([int]$counts['lua-vm'] + [int]$counts['lua-ue4ss'] + [int]$counts['lua-engine']) / $n)
        Out-Line ("  all Lua (vm + ue4ss + engine under Lua): {0:N1}%  ~{1:N3} ms/frame" -f (100 * $luaShare), ($frameMs * $luaShare))
        if ($self.Count) {
            Out-Line '  top UE4SS.dll functions (self):'
            foreach ($k in ($self.Keys | Sort-Object { -$self[$_] } | Select-Object -First 12)) { Out-Line ("    {0,5:N1}%  {1}" -f (100 * $self[$k] / $n), $k) }
        }
    }
    $json | ConvertTo-Json -Compress | Set-Content (Join-Path $outDir "samples_$config.json") -Encoding ascii
}

# The main game (the coordinator's slot, ours while this exclusive test runs) waits at 30 meanwhile.
$mainState = (@(& $probe state -Quiet 2>&1) -join ' ')
$mainCap = if ($mainState -match 'cap=(\d+)') { $Matches[1] } else { '0' }
$null = & $probe 'cap 30' -Quiet
try {
    $exists = Test-Path (Join-Path $dir 'gamecopy.json')
    & (Join-Path $RepoRoot 'tools\New-GameCopy.ps1') -Name $Copy -Refresh:$exists -Window $Window -Graphics keep 2>&1 | ForEach-Object { Say "  $_" }
    $gc = Get-Content (Join-Path $dir 'gamecopy.json') -Raw | ConvertFrom-Json
    $cfgDir = Join-Path $gc.savedDir 'Config\WindowsNoEditor'
    if (Test-Path $backup) { Copy-Item (Join-Path $backup '*') $cfgDir -Force }
    foreach ($c in $Configs) { Measure-Config $c }
} finally {
    Write-NoBom $fixEnabled ''
    Stop-Copy
    $null = & $probe "cap $mainCap" -Quiet
    [IO.File]::WriteAllLines((Join-Path $outDir 'summary.txt'), $summary)
    Write-Output "summary: $(Join-Path $outDir 'summary.txt')"
}
