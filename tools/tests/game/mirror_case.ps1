# A mirror case's window replayed as a pad take (queued by tools\Queue-MirrorCases.ps1, docs/findings/mirror-watcher.md):
# its run trace goes to the case's runs\, and each run is compared with the 30 FPS one of the same fixes.
param([string] $Case, [int] $Cap = 30, [string] $Fixes = 'on')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\GameTest.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
function Invoke-Game([string] $command, [int] $timeout = 30) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    if ($LASTEXITCODE -ne 0) { throw "'$command' failed: $text" }
    return $text
}

$id = (Get-Content -Raw -LiteralPath (Join-Path $Case 'tests.json') | ConvertFrom-Json).take
$inputs = Get-Content -Raw -LiteralPath (Join-Path $Case "pad_$id.csv")
if ($inputs.Contains('__CHAR__')) {
    $answer = Invoke-Game 'eval pawn:GetClass():GetFName():ToString()'
    if ($answer -notmatch '(BP_\w+_C)') { throw "no character class in: $answer" }
    $inputs = $inputs.Replace('__CHAR__', $Matches[1])
}
Set-Content -LiteralPath (Join-Path $ProbeDir "pad_$id.csv") -Value $inputs -NoNewline -Encoding ascii
Copy-Item (Join-Path $Case "pad_${id}_ref.csv") $ProbeDir -Force

# The deploy copies the pad helper only from a checkout that built it: a worktree borrows the main one.
if (-not (Test-Path (Join-Path $ProbeDir 'PadPipe\PadPipe.exe'))) {
    Copy-Item (Join-Path $MainRepoRoot 'build\PadPipe') (Join-Path $ProbeDir 'PadPipe') -Recurse -Force
}

$runs = Join-Path $Case 'runs'
New-Item -ItemType Directory -Force $runs | Out-Null
try {
    $null = Invoke-Game 'mode replay actors=off'
    $result = Invoke-Game "pad-replay $id cap=$Cap travel=1" 400
    Write-Output $result
    if ($result -notmatch 'trace (.+\.csv)') { throw 'no run trace' }
    $run = Join-Path $runs "${Fixes}_cap$Cap.csv"
    Copy-Item -LiteralPath $Matches[1] $run -Force
} finally {
    try { $null = Invoke-Game 'mode full' 10 } catch { Write-Output "$_" }
}

$base = Join-Path $runs "${Fixes}_cap30.csv"
if ($Cap -ne 30 -and (Test-Path $base)) {
    $text = & (Join-Path $RepoRoot 'tools\Compare-MirrorWindow.ps1') -A $base -B $run -Seconds 60 -Report (Join-Path $runs "${Fixes}_cap$Cap.md")
    Write-Output $text
}
