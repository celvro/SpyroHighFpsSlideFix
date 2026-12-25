# The Mod bug board's server and documents (tools\board): the checks and the bugs they catch are in tools\tests\board_test.js.
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Write-Host 'skipped: no node'; exit 0 }
& node (Join-Path $PSScriptRoot '..\board_test.js')
exit $LASTEXITCODE
