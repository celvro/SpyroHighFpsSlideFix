<#
.SYNOPSIS
    Looks into a test that another session runs: a screenshot, a clip or its log lines (docs/gametest.md).

.DESCRIPTION
    Without -Level, -Test or -Script the next running test is used, usually within 2 s. With them it waits for a test that
    matches, however long that takes (-Hours). The test isn't touched: nothing is sent to its game.
    -Video leaves alone the tests that need their framerate (exclusive, high cap, by hand) unless -Measuring is given.
    A clip is encoded, and a log cut out, when the test's script ends.

.EXAMPLE
    .\tools\Watch-GameTest.ps1 -Log -Level LS204 -Pattern 'error|replay:'
.EXAMPLE
    .\tools\Watch-GameTest.ps1 -Shot
.EXAMPLE
    .\tools\Watch-GameTest.ps1 -Video -Seconds 15 -Level LS224 -Delay 5 -Async
.EXAMPLE
    .\tools\Watch-GameTest.ps1 -List
#>
param(
    [Parameter(ParameterSetName = 'Log', Mandatory)] [switch] $Log,
    [Parameter(ParameterSetName = 'Shot', Mandatory)] [switch] $Shot,
    [Parameter(ParameterSetName = 'Video', Mandatory)] [switch] $Video,
    [Parameter(ParameterSetName = 'List', Mandatory)] [switch] $List,
    [Parameter(ParameterSetName = 'Result', Mandatory)] [string] $Result,
    [Parameter(ParameterSetName = 'Remove', Mandatory)] [string] $Remove,
    [ValidatePattern('^LS\d+$')] [string] $Level,
    # Part of the test's id, and of its script's path.
    [string] $Test,
    [string] $Script,
    [Parameter(ParameterSetName = 'Log')] [string] $Pattern,
    # Seconds in the level before the picture or clip.
    [Parameter(ParameterSetName = 'Shot')] [Parameter(ParameterSetName = 'Video')] [double] $Delay = 0,
    [Parameter(ParameterSetName = 'Video')] [ValidateRange(1, 120)] [int] $Seconds = 10,
    [Parameter(ParameterSetName = 'Video')] [switch] $Measuring,
    # A hook that nothing matched is dropped after this long.
    [double] $Hours = 24,
    [switch] $Async,
    [int] $Wait = 7200
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"
. "$PSScriptRoot\TestHooks.ps1"
$dir = Get-GameTestPath 'hooks'
$null = New-Item -ItemType Directory -Force $dir
foreach ($f in Get-ChildItem $dir -Filter *.json -File) {
    $h = Read-JsonObject $f.FullName
    if ($h.expires -and [datetime] $h.expires -lt (Get-Date)) { Remove-Item -LiteralPath $f.FullName -ErrorAction SilentlyContinue }
}

function Show-HookResult([string] $id) {
    $res = Read-JsonObject (Join-Path (Get-HookPath 'done') "$id\result.json")
    if (-not $res.id) { Write-Host "${id}: nothing yet"; return 2 }
    Write-Host "test $($res.test) $($res.level) ($($res.script))$(if ($res.note) { ": $($res.note)" })"
    $res.files | ForEach-Object { Write-Host $_ }
    if ($res.ok) { return 0 }
    return 1
}

if ($List) {
    foreach ($f in Get-ChildItem $dir -Filter *.json -File) {
        $h = Read-JsonObject $f.FullName
        "$($h.id): $($h.action) $($h.level) $($h.test) $($h.script), until $($h.expires)"
    }
    exit 0
}
if ($Remove) { Remove-Item -LiteralPath (Join-Path $dir "$Remove.json"); exit 0 }
if ($Result) { exit (Show-HookResult $Result) }

$id = '{0:yyyyMMdd_HHmmss_fff}_{1}' -f (Get-Date), $PID
Write-JsonAtomic (Join-Path $dir "$id.json") ([ordered]@{ id = $id; action = $PSCmdlet.ParameterSetName.ToLower(); level = $Level; test = $Test; script = $Script
    pattern = $Pattern; delay = $Delay; seconds = $Seconds; measuring = [bool] $Measuring; expires = (Get-Date).AddHours($Hours).ToString('o') })
Write-Host "hook $id (-Result $id shows what it got)"
if (-not (Get-GameTestCoordinator)) { Write-Host 'no coordinator runs: it waits for the next test' }
if ($Async) { exit 0 }
$deadline = (Get-Date).AddSeconds($Wait)
while (-not (Test-Path -LiteralPath (Join-Path (Get-HookPath 'done') "$id\result.json"))) {
    if ((Get-Date) -gt $deadline) { Write-Host 'nothing yet; the hook stays'; exit 2 }
    Start-Sleep -Seconds 1
}
exit (Show-HookResult $id)
