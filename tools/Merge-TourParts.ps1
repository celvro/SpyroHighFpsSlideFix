<#
.SYNOPSIS
    Merges world-tour pieces run one level per game test (tools\tests\game\tour_part.ps1) into one tour
    folder, and runs the tour's comparisons on it.

.DESCRIPTION
    A tour run by Tour-Unattended.ps1 holds the game for hours; under the game test coordinator it is
    split instead into short requests, one level (or one slice of a level) and one set of caps each, each
    leaving autotest.csv and autotest_anims.csv in build\s3tour\<level>_<caps>[_p<K>of<N>]\. This joins
    them into build\tour\<stamp>_<Name>\ -- the shape Compare-Autotest.ps1, Compare-Anims.ps1,
    Compare-Tours.ps1 and Get-Coverage.ps1 read.

    The comparisons tell passes apart by the `pass` column alone, and every piece numbers its own passes
    from 1, so a 320 FPS piece's pass 1 would land on a 30 FPS piece's pass 1. Passes are renumbered here:
    each (cap, pass) pair gets one global pass number, lowest cap first (30/1 -> 1, 30/2 -> 2, 320/1 -> 3).

.PARAMETER Parts
    Folders holding the pieces (default: the checkout's build\s3tour).

.PARAMETER TourRoot
    Where the merged tour folder goes (default: the main checkout's build\tour, so Get-Coverage.ps1 and
    Compare-Tours.ps1 find it from any worktree).

.EXAMPLE
    .\tools\Merge-TourParts.ps1 -Name s3
#>
param(
    [string] $Parts = (Join-Path $PSScriptRoot '..\build\s3tour'),
    [string] $Name = 'parts',
    [string] $TourRoot = ''
)
$ErrorActionPreference = 'Stop'

if (-not $TourRoot) {
    $common = (git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir 2>$null)
    $mainRoot = if ($common) { Split-Path $common -Parent } else { Join-Path $PSScriptRoot '..' }
    $TourRoot = Join-Path $mainRoot 'build\tour'
}
$out = Join-Path $TourRoot ((Get-Date).ToString('yyyyMMdd_HHmmss') + "_$Name")
$null = New-Item -ItemType Directory -Force $out

$dirs = Get-ChildItem $Parts -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'autotest.csv') }
if (-not $dirs) { throw "No pieces with an autotest.csv under $Parts" }

# Every (cap, pass) pair seen, for the global numbering.
$pairs = @{}
foreach ($d in $dirs) {
    $lines = [IO.File]::ReadAllLines((Join-Path $d.FullName 'autotest.csv'))
    $cols = $lines[0] -split ','
    $capAt = [array]::IndexOf($cols, 'cap'); $passAt = [array]::IndexOf($cols, 'pass')
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $f = $lines[$i] -split ',', -1
        if ($f.Count -eq $cols.Count) { $pairs["$([int]$f[$capAt])|$([int]$f[$passAt])"] = $true }
    }
}
$order = @($pairs.Keys | Sort-Object { [int] ($_ -split '\|')[0] }, { [int] ($_ -split '\|')[1] })
$map = @{}
for ($i = 0; $i -lt $order.Count; $i++) { $map[$order[$i]] = $i + 1 }
Write-Host ("passes: " + (($order | ForEach-Object { "{0} -> {1}" -f $_, $map[$_] }) -join ', '))

foreach ($file in @('autotest.csv', 'autotest_anims.csv')) {
    $writer = [IO.StreamWriter]::new((Join-Path $out $file), $false, [Text.UTF8Encoding]::new($false))
    $header = $null
    $count = 0
    try {
        foreach ($d in $dirs) {
            $path = Join-Path $d.FullName $file
            if (-not (Test-Path $path)) { continue }
            $lines = [IO.File]::ReadAllLines($path)
            if ($lines.Count -lt 2) { continue }
            $cols = $lines[0] -split ','
            $capAt = [array]::IndexOf($cols, 'cap')
            $passAt = [array]::IndexOf($cols, 'pass')
            if (-not $header) { $header = $lines[0]; $writer.WriteLine($header) }
            elseif ($lines[0] -ne $header) { throw "$path has another header than the first piece" }
            for ($i = 1; $i -lt $lines.Count; $i++) {
                $f = $lines[$i] -split ',', -1
                if ($f.Count -ne $cols.Count) { continue } # a row cut short by the copy or the stop
                $f[$passAt] = [string] $map["$([int]$f[$capAt])|$([int]$f[$passAt])"]
                $writer.WriteLine(($f -join ','))
                $count++
            }
        }
    } finally { $writer.Dispose() }
    Write-Host "$file`: $count row(s) from $($dirs.Count) piece(s)"
}
$dirs | ForEach-Object { $_.Name } | Set-Content (Join-Path $out 'pieces.txt') -Encoding ascii

Write-Host 'comparing positions and camera (Compare-Autotest.ps1)'
& "$PSScriptRoot\Compare-Autotest.ps1" -Path (Join-Path $out 'autotest.csv') -Anims (Join-Path $out 'autotest_anims.csv') `
    -OutCsv (Join-Path $out 'findings-autotest.csv') *> (Join-Path $out 'compare-autotest.txt')
Write-Host 'comparing animations (Compare-Anims.ps1)'
& "$PSScriptRoot\Compare-Anims.ps1" -Path (Join-Path $out 'autotest_anims.csv') `
    -OutCsv (Join-Path $out 'findings-anims.csv') *> (Join-Path $out 'compare-anims.txt')
Write-Host "merged tour: $out"
