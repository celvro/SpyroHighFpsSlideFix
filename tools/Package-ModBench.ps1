<#
.SYNOPSIS
    Packs tools\mod-bench, the Mod bug board's desktop extension, into build\release\mod-bench-<version>.mcpb.

.DESCRIPTION
    Open the file to install it over the old version in the Claude desktop app (docs\phone-workflow.md).
#>
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\Zip.ps1"
$src = Join-Path $PSScriptRoot 'mod-bench'
$version = (Get-Content -LiteralPath "$src\manifest.json" -Raw | ConvertFrom-Json).version
$out = Join-Path $BuildDir "release\mod-bench-$version.mcpb"
New-ZipFromEntries -Path $out -Entries ([ordered]@{ 'manifest.json' = "$src\manifest.json"; 'server/index.js' = "$src\server\index.js" })
$out
