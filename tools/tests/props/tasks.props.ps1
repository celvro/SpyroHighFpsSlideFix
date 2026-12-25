# The session task list (tools\tasks.js): its checks and the bugs they catch are in tools\tests\tasks_test.js.
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Write-Host 'skipped: no node'; exit 0 }
& node (Join-Path $PSScriptRoot '..\tasks_test.js')
exit $LASTEXITCODE
