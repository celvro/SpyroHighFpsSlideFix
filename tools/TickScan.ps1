# Shared by Scan-TickSteps.ps1 and Scan-TickEvents.ps1 (docs/scanners.md). Dot-source it.
#
# Invoke-TickScan runs AssetDump's scan mode over the unpacked chunks, writes the ranked rows to
# <OutDir>\<Name>.csv and a readable report to <OutDir>\<Name>.txt, and checks the known cases: each must
# appear, and its rank is the recall measure for the scanner.

. "$PSScriptRoot\Config.ps1"

function Get-AssetDumpExe {
    param([switch]$Rebuild)
    $exe = Join-Path $BuildDir 'AssetDump\AssetDump.exe'
    $src = Join-Path $PSScriptRoot 'AssetDump'
    $newest = Get-ChildItem $src -Filter *.cs | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($Rebuild -or -not (Test-Path $exe) -or (Get-Item $exe).LastWriteTime -lt $newest.LastWriteTime) {
        Write-Host 'Building AssetDump...'
        & dotnet build $src -c Release -o (Join-Path $BuildDir 'AssetDump') --nologo -v quiet | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'AssetDump build failed' }
    }
    $exe
}

function Invoke-TickScan {
    param(
        [Parameter(Mandatory)][ValidateSet('steps', 'events')][string]$Scanner,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][object[]]$Known,  # @{ Label; Asset (regex); Kind, Evidence (regexes, optional) }
        [string]$OutDir,
        [int]$Top = 40,
        [string]$Only,
        [string[]]$Kinds,
        [double]$MinScore = 0,
        [switch]$Rebuild,
        [string]$Header
    )
    if (-not $OutDir) { $OutDir = Join-Path $BuildDir 'scan' }
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    $paks = Join-Path $GameDir 'Falcon\Content\Paks'
    $roots = 'chunk0', 'chunk1', 'chunk2' | ForEach-Object { Join-Path $paks $_ } | Where-Object { Test-Path $_ }
    if (-not $roots) { throw "No unpacked chunks under $paks (see CLAUDE.md, 'Unpacked reference content')" }

    $exe = Get-AssetDumpExe -Rebuild:$Rebuild
    $tsv = Join-Path $OutDir "$Name.tsv"
    $scanArgs = @('--scan', $Scanner, '--out', $tsv)
    if ($Only) { $scanArgs += @('--only', $Only) }
    & $exe @scanArgs @roots | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "AssetDump --scan failed ($LASTEXITCODE)" }

    $rows = @(Import-Csv $tsv -Delimiter "`t" | Where-Object { $_.scanner -eq $Scanner })
    if ($Kinds) { $rows = @($rows | Where-Object { $Kinds -contains $_.kind }) }
    $rows = @($rows | Where-Object { [double]$_.score -ge $MinScore })
    $rank = 0
    $ranked = foreach ($r in $rows) {
        $rank++
        [pscustomobject]@{
            rank = $rank; score = [double]$r.score; kind = $r.kind; visibility = $r.group; asset = $r.asset
            class = $r.class; function = $r.function; offset = [int]$r.offset; entry = $r.entry; evidence = $r.evidence
        }
    }
    $csv = Join-Path $OutDir "$Name.csv"
    $ranked | Export-Csv $csv -NoTypeInformation -Encoding UTF8

    # Known cases: the best rank of any row on the asset (and kind, when given). One asset counts once.
    $knownRows = foreach ($k in $Known) {
        $hit = $ranked | Where-Object { $_.asset -match $k.Asset -and (-not $k.Kind -or $_.kind -match $k.Kind) -and (-not $k.Evidence -or $_.evidence -match $k.Evidence) } | Select-Object -First 1
        [pscustomobject]@{ Label = $k.Label; Rank = if ($hit) { $hit.rank } else { $null }; Hit = $hit }
    }
    $isKnown = { param($row) foreach ($k in $Known) { if ($row.asset -match $k.Asset) { return $true } }; $false }

    # One line per asset for the "new candidates" list: an asset's best row, the others counted.
    $byAsset = $ranked | Group-Object asset | ForEach-Object { [pscustomobject]@{ Best = $_.Group[0]; Count = $_.Count } } |
        Sort-Object { $_.Best.rank }
    $new = @($byAsset | Where-Object { -not (& $isKnown $_.Best) })

    $sb = [Text.StringBuilder]::new()
    $null = $sb.AppendLine("# $Name  ($(Get-Date -Format 'yyyy-MM-dd HH:mm'), $($ranked.Count) rows on $(@($byAsset).Count) assets)")
    if ($Header) { $null = $sb.AppendLine($Header) }
    $null = $sb.AppendLine()
    $found = @($knownRows | Where-Object Rank).Count
    $null = $sb.AppendLine("## Known cases: $found of $($Known.Count) found")
    $assetRank = @{}; $i = 0; foreach ($a in $byAsset) { $i++; $assetRank[$a.Best.asset] = $i }
    foreach ($k in $knownRows) {
        if ($k.Rank) {
            $null = $sb.AppendLine(('  {0,-28} row {1,4}  asset {2,3}  {3} {4} @{5}' -f $k.Label, $k.Rank, $assetRank[$k.Hit.asset], $k.Hit.kind, $k.Hit.function, $k.Hit.offset))
        } else {
            $null = $sb.AppendLine(('  {0,-28} MISSING' -f $k.Label))
        }
    }
    $null = $sb.AppendLine()
    $null = $sb.AppendLine("## Top $Top assets (best row each; * = a known case)")
    $i = 0
    foreach ($a in $byAsset | Select-Object -First $Top) {
        $i++
        $b = $a.Best
        $mark = if (& $isKnown $b) { '*' } else { ' ' }
        $more = if ($a.Count -gt 1) { " (+$($a.Count - 1) more)" } else { '' }
        $null = $sb.AppendLine(('{0,3}{1} {2,5:0.0} {3,-26} {4,-18} {5}{6}' -f $i, $mark, $b.score, $b.kind, $b.visibility, $b.asset, $more))
        $null = $sb.AppendLine("        $($b.function) @$($b.offset)$(if ($b.entry) { "   via $($b.entry)" })")
        $ev = if ($b.evidence.Length -gt 220) { $b.evidence.Substring(0, 220) + '...' } else { $b.evidence }
        $null = $sb.AppendLine("        $ev")
    }
    $null = $sb.AppendLine()
    $null = $sb.AppendLine("## Kinds")
    foreach ($g in $ranked | Group-Object kind | Sort-Object Count -Descending) {
        $null = $sb.AppendLine(('  {0,5}  {1}' -f $g.Count, $g.Name))
    }
    $report = Join-Path $OutDir "$Name.txt"
    [IO.File]::WriteAllText($report, $sb.ToString(), [Text.UTF8Encoding]::new($false))

    Write-Host $sb.ToString()
    Write-Host "Report: $report"
    Write-Host "All rows: $csv"
    [pscustomobject]@{ Rows = $ranked; Known = $knownRows; NewAssets = $new; Report = $report; Csv = $csv }
}
