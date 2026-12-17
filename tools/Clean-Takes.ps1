<#
.SYNOPSIS
    Deletes unused recorded takes and old replay runs, and compresses the rest in place.

.DESCRIPTION
    A take with a name in tools\takes\names.txt stays. One without a name goes once nothing of it was written for
    -Days days. Of each take at each cap the newest -KeepRuns runs stay, and any older run that holds the only
    record of a character's death at that cap (Get-DefeatMatrix.ps1 counts those).

    Deleted files can't be brought back: look at the list it prints without -Apply first, and name what must stay.
    What stays is compressed by Windows (compact /exe:lzx); every program reads a compressed file as before.

    Without -Apply it only says what it would do.

.PARAMETER Apply
    Do it. Close the games or leave them idle first: a replay being written is skipped, not waited for.

.PARAMETER Days
    Days without a new file before an unnamed take counts as unused. Default 2.

.PARAMETER KeepRuns
    Runs to keep per take and cap. Default 3.

#>
param([switch] $Apply, [double] $Days = 2, [int] $KeepRuns = 3)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\Takes.ps1"

$sub = 'Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
$games = [ordered]@{ main = Join-Path $InstallDir $sub }
Get-ChildItem 'C:\SpyroCopies' -Directory -ErrorAction SilentlyContinue | ForEach-Object { $games[$_.Name] = Join-Path $_.FullName $sub }
$named = @{}
(Read-TakeNames).Values | ForEach-Object { $named[$_.id] = $true }

function Get-Deaths([IO.FileInfo[]] $files) {
    $seen = @{}
    foreach ($f in $files) { if ($f.Name -like '*_actors.csv') { foreach ($l in (findstr.exe /b /c:'# death,' $f.FullName)) { $seen[$l.Split(',')[3]] = $true } } }
    $seen
}
function Remove-Files([IO.FileInfo[]] $files) {
    foreach ($f in $files) { try { Remove-Item -LiteralPath $f.FullName -Force } catch { Write-Warning "$($f.Name): $($_.Exception.Message)" } }
}

foreach ($game in $games.Keys) {
    $dir = $games[$game]
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    $takes = @{}
    foreach ($f in Get-ChildItem $dir -File) {
        $t = Get-TakeFile $f.Name
        if (-not $t) { continue }
        if (-not $takes[$t.id]) { $takes[$t.id] = @() }
        $takes[$t.id] += [pscustomobject]@{ file = $f; cap = $t.cap; stamp = $t.stamp }
    }
    $gone = @(); $files = @()
    foreach ($id in @($takes.Keys | Sort-Object)) {
        $all = $takes[$id]
        $newest = ($all.file | Measure-Object LastWriteTime -Maximum).Maximum
        if (-not $named[$id] -and $newest -lt (Get-Date).AddDays(-$Days)) { $gone += $id; $files += $all.file; continue }
        foreach ($cap in ($all | Where-Object cap | Group-Object cap)) {
            $old = Select-OldRuns @($cap.Group.stamp) $KeepRuns
            if (-not $old.Count) { continue }
            $seen = Get-Deaths @($cap.Group | Where-Object { $old -notcontains $_.stamp }).file
            foreach ($stamp in $old) {
                $run = @($cap.Group | Where-Object stamp -eq $stamp).file
                $new = @((Get-Deaths $run).Keys | Where-Object { -not $seen[$_] })
                if ($new.Count) { $new | ForEach-Object { $seen[$_] = $true } } else { $files += $run }
            }
        }
    }
    Write-Output ('{0}: {1} of {2} takes unused, {3} files ({4:N0} MB) to delete' -f $game, $gone.Count, $takes.Count, $files.Count, (($files | Measure-Object Length -Sum).Sum / 1MB))
    if ($gone.Count) { Write-Output "  unused: $($gone -join ' ')" }
    if ($Apply -and $files.Count) { Remove-Files $files }
    $index = Join-Path $dir 'replay_takes.txt'
    if ($Apply -and $gone.Count -and (Test-Path -LiteralPath $index)) {
        $left = @(Get-Content -LiteralPath $index | Where-Object { $gone -notcontains ($_.Trim() -split '\s+')[-1] })
        [IO.File]::WriteAllLines($index, [string[]]$left, [Text.UTF8Encoding]::new($false))
    }
}
if ($Apply) {
    foreach ($dir in $games.Values) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        foreach ($kind in 'replay_*.csv', 'pad_*.csv') {
            $total = compact.exe /c /i /exe:lzx (Join-Path $dir $kind) | Select-String 'total bytes' | Select-Object -Last 1
            if ($total -and "$total".Trim() -notmatch '^0 ') { Write-Output "compressed ${dir}\${kind}: $("$total".Trim())" }
        }
    }
} else { Write-Output 'nothing was changed: -Apply does it' }
