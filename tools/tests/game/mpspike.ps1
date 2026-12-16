<#
.SYNOPSIS
    Game-test script (queue -Exclusive -Main -Level LS106): can one game run several test "players" at once, and what
    does each add to the frame? docs/findings/multiplayer-spike.md.
.DESCRIPTION
    One window per step, through mpspike.lua:
      base, base2        as loaded, and with the extra players removed
      paused             the world stopped: the frame's fixed cost
      extra1..3          1, 2, 3 extra local players; extra3-moving: walking in circles
      inst1, inst2       1 and 2 extra copies of the level's gameplay sublevels, -InstanceDx apart in X
      inst2+extra@boss1  an extra player walked at copy 1's boss (-Boss) from -ApproachFrom units
      inst2+fight0       player 0 walked at the original boss
      fight0-only        the copies unloaded, the original fight still on
#>
param([int] $Seconds = 6, [double] $Settle = 3, [double] $InstanceDx = 300000,
      [string] $Skip = 'Cinematics,Music,SFX,Voice,Lighting,Transport', [switch] $NoInstances,
      [string] $Boss = 'BP_CBS1000_Toasty_C', [int] $ApproachFrom = 700)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$luaFile = Join-Path $PSScriptRoot 'mpspike.lua'

function Probe([string] $command, [int] $timeout = 30) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Text = $text }
}
function Say([string] $s) { Write-Output ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $s) }
function Lua([string] $expr, [int] $timeout = 30) {
    $r = Probe "eval return $expr" $timeout
    if (-not $r.Ok) { Say "  eval '$expr' failed: $($r.Text)" }
    $r.Text
}

$game = @(Get-GameProcesses -Names 'Spyro-Win64-Shipping')[0]
if (-not $game) { Write-Output "game not running in $GameDir"; exit 1 }
Say "game pid $($game.Id) in $GameDir"
$mainThread = ($game.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id

function Get-ThreadTimes {
    $game.Refresh(); $h = @{}
    foreach ($t in $game.Threads) { try { $h[$t.Id] = $t.TotalProcessorTime.TotalMilliseconds } catch { } }
    $h
}
function Get-Frame { $p = Probe 'ping' 5; if ($p.Text -match 'frame=(\d+)') { [int64]$Matches[1] } else { $null } }
# CPU ms used by every other process so far (game copies loading ahead, other sessions): the noise next to us.
function Get-OtherCpu {
    $sum = 0.0
    foreach ($p in Get-Process) { if ($p.Id -ne $game.Id -and $p.Id -ne 0) { try { $sum += $p.TotalProcessorTime.TotalMilliseconds } catch { } } }
    $sum
}

$results = [Collections.Generic.List[object]]::new()
function Measure-Step([string] $label) {
    Start-Sleep -Milliseconds ([int]($Settle * 1000))
    $f0 = Get-Frame; $sw = [Diagnostics.Stopwatch]::StartNew(); $t0 = Get-ThreadTimes; $p0 = $game.TotalProcessorTime.TotalMilliseconds; $o0 = Get-OtherCpu
    Start-Sleep -Seconds $Seconds
    $t1 = Get-ThreadTimes; $game.Refresh(); $p1 = $game.TotalProcessorTime.TotalMilliseconds; $f1 = Get-Frame; $o1 = Get-OtherCpu
    $ms = $sw.Elapsed.TotalMilliseconds
    if ($f0 -eq $null -or $f1 -eq $null -or $f1 -le $f0) { Say "$label`: no frame count"; return }
    $frames = $f1 - $f0
    $deltas = foreach ($id in $t1.Keys) { if ($t0.ContainsKey($id)) { [pscustomobject]@{ Id = $id; Ms = $t1[$id] - $t0[$id] } } }
    $gt = ($deltas | Where-Object Id -eq $mainThread).Ms
    $rt = ($deltas | Where-Object Id -ne $mainThread | Sort-Object Ms -Descending | Select-Object -First 1).Ms
    $row = [pscustomobject]@{
        Step = $label; Fps = 1000 * $frames / $ms; FrameMs = $ms / $frames
        GtMs = $gt / $frames; RtMs = $rt / $frames; ProcMs = ($p1 - $p0) / $frames; GtBusy = 100 * $gt / $ms; Others = 100 * ($o1 - $o0) / $ms / [Environment]::ProcessorCount
    }
    $results.Add($row)
    Say ("{0,-14} {1,6:N1} FPS  frame {2:N3} ms  game thread {3:N3} ms ({4:N0}% busy)  render thread {5:N3} ms  process {6:N2} ms  others {7:N1}% of the machine" -f
        $row.Step, $row.Fps, $row.FrameMs, $row.GtMs, $row.GtBusy, $row.RtMs, $row.ProcMs, $row.Others)
}

$path = $luaFile -replace '\\', '/'
$r = Probe "eval local f = io.open([[$path]], 'r') local s = f:read('a') f:close() _G.MPSPIKE = load(s, '=mpspike')() return _G.MPSPIKE.version"
Say "load: $($r.Text)"
# The eval's own environment is thrown away after the call, so the module lives in _G.
$check = Lua 'MPSPIKE.version'
if (-not $r.Ok -or $check -notmatch 'mpspike') { Say "module not kept: $check"; exit 1 }
Say "state: $((Probe 'state').Text)"
Say "info: $(Lua 'MPSPIKE.info()')"
Say (Lua 'MPSPIKE.remember()')
Say "probe: $((Probe 'mode off').Text); $((Probe 'cap 0').Text)"
$null = Lua 'MPSPIKE.mark()'

Measure-Step 'base'
Say "pause: $(Lua 'MPSPIKE.pause(true)')"
Measure-Step 'paused'
Say "unpause: $(Lua 'MPSPIKE.pause(false)')"
Measure-Step 'base-b'
$created = 0
foreach ($id in 1, 2, 3) {
    $t = Lua "MPSPIKE.create($id)" 60
    Say $t
    if ($t -match 'pawn=nil|no controller|failed') { Say "  (player $id did not come with a pawn)" }
    if ($t -match '^create') { $created++ }
    Measure-Step "extra$id"
}
Say "info: $(Lua 'MPSPIKE.info()')"
Say "before moving: $(Lua 'MPSPIKE.where()')"
Say (Lua 'MPSPIKE.move(true)')
Start-Sleep -Seconds 2
Say "moving 2 s:    $(Lua 'MPSPIKE.where()')"
Measure-Step 'extra3-moving'
Measure-Step 'extra3-moving-b'
Say "after window:  $(Lua 'MPSPIKE.where()')"
Say (Lua 'MPSPIKE.move(false)')
Say "player 0 now:  $((Probe 'state').Text)"
foreach ($id in 3, 2, 1) { Say (Lua "MPSPIKE.remove($id)") }
Say "info: $(Lua 'MPSPIKE.info()')"
Measure-Step 'base2'

if (-not $NoInstances) {
    foreach ($k in 1, 2) {
        $loaded = Lua "MPSPIKE.loadInstances($($InstanceDx * $k), '$Skip')" 60
        Say $loaded
        if ($loaded -notmatch '^instance') { break }
        $deadline = (Get-Date).AddSeconds(60)
        do {
            Start-Sleep -Seconds 2
            $ready = Lua "MPSPIKE.instancesReady($k)"
        } while ((Get-Date) -lt $deadline -and -not ($ready -match 'loaded=(\d+) visible=(\d+) total=(\d+)' -and $Matches[1] -eq $Matches[3] -and $Matches[2] -eq $Matches[3]))
        Say "instance $k`: $ready"
        Measure-Step "inst$k"
        if ($k -eq 2) { Measure-Step 'inst2-b' }
    }
    Say (Lua 'MPSPIKE.ticks(0)')
    Say (Lua 'MPSPIKE.ticks(1)')
    Say (Lua 'MPSPIKE.ticks(2)')
    # The boss of each copy idle, then an extra player at copy 1's boss, then player 0 at the original one.
    Say "bosses: $(Lua "MPSPIKE.findBosses('$Boss')")"
    Say (Lua 'MPSPIKE.create(1)' 60)
    Say (Lua "MPSPIKE.approach(1, 1, $ApproachFrom)")
    Start-Sleep -Seconds 4
    Say "distances: $(Lua 'MPSPIKE.distances()')"
    Say "bosses:    $(Lua 'MPSPIKE.bosses()')"
    Say "extra in copy 1: $(Lua 'MPSPIKE.ticks(1)')"
    Measure-Step 'inst2+extra@boss1'
    Say "bosses:    $(Lua 'MPSPIKE.bosses()')"
    Say (Lua "MPSPIKE.approach(0, 0, $ApproachFrom)")
    Start-Sleep -Seconds 4
    Say "distances: $(Lua 'MPSPIKE.distances()')"
    Say "bosses:    $(Lua 'MPSPIKE.bosses()')"
    Measure-Step 'inst2+fight0'
    Say "bosses:    $(Lua 'MPSPIKE.bosses()')"
    Say "player 0:  $((Probe 'state').Text)"
    Say (Lua 'MPSPIKE.remove(1)')
    Say (Lua 'MPSPIKE.unloadInstances()')
    Start-Sleep -Seconds 5
    Measure-Step 'fight0-only'
    Say "bosses:    $(Lua 'MPSPIKE.bosses()')"
}

Say "probe: $((Probe 'cap 30').Text); $((Probe 'mode full').Text)"
Say "info: $(Lua 'MPSPIKE.info()')"
Write-Output ''
Write-Output '| step | FPS | frame ms | game thread ms | GT busy | render thread ms | process ms | other processes, % of the machine |'
Write-Output '|---|---|---|---|---|---|---|---|'
foreach ($row in $results) {
    Write-Output ('| {0} | {1:N1} | {2:N3} | {3:N3} | {4:N0}% | {5:N3} | {6:N2} | {7:N1} |' -f $row.Step, $row.Fps, $row.FrameMs, $row.GtMs, $row.GtBusy, $row.RtMs, $row.ProcMs, $row.Others)
}
exit 0
