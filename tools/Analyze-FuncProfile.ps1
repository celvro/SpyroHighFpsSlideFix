<#
.SYNOPSIS
    Offline report of a tools\tests\game\func_profile.ps1 run: the game thread's time by exe function (self and
    inclusive), each top function's callers and callees, a call tree, and the census of what ticks.

.DESCRIPTION
    Function bounds come from the exe's .pdata (tools\FuncProfile.cs). Names, best first: tools\funcprofile-names.tsv
    (kept by hand: "<rva hex>`t<name>"), then the run's names.tsv (UFunction native thunks, GNatives, UE4SS's
    anchors) and vtables.tsv (class default objects' vtables: "Class::vslotN" for the class highest up with that
    function in that slot), else sub_<rva>. -Exe: a copy with the decrypted .text finds leaf functions' starts
    (tools\Read-GameVtables.ps1 -OutExe); the default looks for build\exe\decrypted.exe here and in the main
    checkout, else the installed exe.
    Writes report_<level>.txt into the run's folder and prints it.
#>
param([Parameter(Mandatory)] [string] $Dir, [string] $Exe, [int] $Top = 40, [double] $TreeMin = 1.0, [string] $NamesDir)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
Add-Type -Path (Join-Path $PSScriptRoot 'FuncProfile.cs') -ReferencedAssemblies System.Core
if (-not $Exe) {
    $main = Split-Path -Parent (git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir)
    $Exe = @((Join-Path $RepoRoot 'build\exe\decrypted.exe'), (Join-Path $main 'build\exe\decrypted.exe'),
             (Join-Path $GameDir 'Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe')) | Where-Object { Test-Path $_ } | Select-Object -First 1
}
$pe = [PeFunctions]::Load($Exe)
Write-Host ("exe {0}: {1} .pdata entries, .text readable: {2}" -f $Exe, $pe.Begin.Length, $pe.TextReadable)
$info = Get-Content (Join-Path $Dir 'info.json') -Raw | ConvertFrom-Json
$modules = [Collections.Generic.List[FuncProfile+Module]]::new()
foreach ($l in [IO.File]::ReadAllLines((Join-Path $Dir 'modules.tsv'))) {
    $p = $l -split "`t"; $m = [FuncProfile+Module]::new(); $m.Name = $p[0]; $m.Base = [Convert]::ToUInt64($p[1], 16); $m.Size = [Convert]::ToUInt64($p[2], 16); $modules.Add($m)
}
$exeName = Split-Path -Leaf $info.exe
if (-not $NamesDir) { $NamesDir = $Dir }

function New-Profile {
    $fp = [FuncProfile]::new()
    $hand = Join-Path $PSScriptRoot 'funcprofile-names.tsv'
    if (Test-Path $hand) { foreach ($l in [IO.File]::ReadAllLines($hand)) { if ($l -match '^([0-9A-Fa-f]+)\t(.+)$') { $fp.AddName([Convert]::ToUInt32($Matches[1], 16), $Matches[2], $true) } } }
    $nf = Join-Path $NamesDir 'names.tsv'
    if (Test-Path $nf) {
        # Several UFunctions can share a thunk: the first name plus how many more.
        $byRva = @{}
        foreach ($l in [IO.File]::ReadAllLines($nf)) {
            $p = $l -split "`t", 3
            $n = switch ($p[1]) { 'native' { ($p[2] -replace '^\S+\s+/Script/[^.]+\.', '') -replace ':', '::exec' } 'gnatives' { $p[2] } default { $p[2] } }
            if ($p[1] -eq 'gnatives') { $op = [Convert]::ToInt32(($p[2] -replace '.*0x([0-9A-F]+).*', '$1'), 16); if ([FuncProfile]::Opcodes[$op]) { $n = "VM $([FuncProfile]::Opcodes[$op])" } }
            if (-not $byRva.ContainsKey($p[0])) { $byRva[$p[0]] = [Collections.Generic.List[string]]::new() }
            $byRva[$p[0]].Add($n)
        }
        foreach ($k in $byRva.Keys) { $v = $byRva[$k]; $fp.AddName([Convert]::ToUInt32($k, 16), $(if ($v.Count -gt 20) { "thunk shared by $($v.Count) UFunctions (e.g. $($v[0]))" } elseif ($v.Count -gt 1) { "$($v[0]) (+$($v.Count - 1) more)" } else { $v[0] }), $false) }
    }
    $vf = Join-Path $NamesDir 'vtables.tsv'
    if (Test-Path $vf) {
        $tables = [Collections.Generic.List[FuncProfile+VTable]]::new()
        foreach ($l in [IO.File]::ReadAllLines($vf)) {
            $p = $l -split "`t"
            $t = [FuncProfile+VTable]::new(); $t.Class = ($p[0] -replace '^/Script/[^.]+\.', ''); $t.Super = ($p[1] -replace '^/Script/[^.]+\.', '')
            $t.Slots = [uint32[]]@(if ($p[3]) { $p[3] -split ',' | ForEach-Object { [Convert]::ToUInt32($_, 16) } }); $tables.Add($t)
        }
        $fp.AddVTables($tables)
    }
    $fp
}

foreach ($lv in $info.levels) {
    $file = Join-Path $Dir "samples_$($lv.level).txt"
    if (-not (Test-Path $file)) { continue }
    $byThread = @{ 0 = [Collections.Generic.List[uint64[]]]::new(); 1 = [Collections.Generic.List[uint64[]]]::new() }
    foreach ($l in [IO.File]::ReadLines($file)) {
        $p = $l.Split(' ')
        $a = [uint64[]]::new($p.Length - 1)
        for ($i = 1; $i -lt $p.Length; $i++) { $a[$i - 1] = [Convert]::ToUInt64($p[$i], 16) }
        $byThread[[int][Convert]::ToUInt64($p[0], 16)].Add($a)
    }
    $out = [Collections.Generic.List[string]]::new()
    $out.Add(("{0}: {1} FPS unsampled ({2} ms a frame), game thread {3} ms, render thread {4} ms; {5} FPS while sampled ({6} us a walk); census: {7}" -f $lv.level, $lv.fps, $lv.frameMs, $lv.gameMs, $lv.renderMs, $lv.sampledFps, $lv.walkMicros, $lv.census))
    foreach ($ti in 0, 1) {
        $fp = New-Profile
        $fp.Analyze($pe, $modules, $exeName, $byThread[$ti], [int]$info.maxFrames)
        $out.Add($fp.Report($(if ($ti -eq 0) { "$($lv.level) game thread" } else { "$($lv.level) render thread" }), [double]$lv.frameMs, $(if ($ti -eq 0) { $Top } else { 20 }), $TreeMin))
    }
    # Census: per class, how many, how many tick, with an interval; skeletal meshes and particles in detail.
    $cf = Join-Path $Dir "census_$($lv.level).tsv"
    if (Test-Path $cf) {
        $rows = @(Import-Csv $cf -Delimiter "`t" -Header kind, class, owner, tick, interval, x1, x2, x3)
        foreach ($kind in 'actor', 'component', 'skel', 'particle') {
            $g = @($rows | Where-Object kind -eq $kind | Group-Object class | ForEach-Object {
                $t = @($_.Group | Where-Object tick -eq '1')
                [pscustomobject]@{ class = $_.Name; n = $_.Count; tick = $t.Count; interval = @($t | Where-Object { $_.interval -ne '?' -and [double]$_.interval -gt 0 }).Count
                    x1 = @($_.Group | Where-Object x1 -eq '1').Count; x2 = @($_.Group | Where-Object x2 -eq '1').Count; x1v = (($_.Group | Group-Object x1 | ForEach-Object { "$($_.Name)x$($_.Count)" }) -join ' ') }
            } | Sort-Object tick, n -Descending)
            $tot = ($g | Measure-Object n -Sum).Sum; $tt = ($g | Measure-Object tick -Sum).Sum
            $out.Add(("census {0}: {1} objects, {2} with tick enabled, {3} classes; top 25 by ticking:" -f $kind, $tot, $tt, $g.Count))
            foreach ($c in ($g | Select-Object -First 25)) {
                $extra = switch ($kind) { 'skel' { "  update flag {0}, URO {1}, rendered {2}" -f $c.x1v, $c.x2, @($rows | Where-Object { $_.kind -eq 'skel' -and $_.class -eq $c.class -and $_.x3 -eq '1' }).Count } 'particle' { "  active {0}, rendered {1}" -f $c.x1, $c.x2 } default { '' } }
                $out.Add(("  {0,5} {1,5} tick {2,4} w/interval  {3}{4}" -f $c.n, $c.tick, $c.interval, $c.class, $extra))
            }
        }
    }
    $report = Join-Path $Dir "report_$($lv.level).txt"
    [IO.File]::WriteAllLines($report, $out)
    $out | ForEach-Object { Write-Output $_ }
}
