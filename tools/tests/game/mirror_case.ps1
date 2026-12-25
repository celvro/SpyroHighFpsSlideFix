# A mirror case's window replayed as a pad take (queued by tools\Queue-MirrorCases.ps1, docs/findings/mirror-watcher.md):
# its run trace goes to the case's runs\, and each run is compared with the 30 FPS one of the same fixes.
param([string] $Case, [int] $Cap = 30, [string] $Fixes = 'on', [switch] $Clip)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\GameTest.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
function Invoke-Game([string] $command, [int] $timeout = 30) {
    $text = (@(& $probe -Command $command -Timeout $timeout -Quiet 2>&1 | ForEach-Object { "$_" }) -join ' ').Trim()
    if ($LASTEXITCODE -ne 0) { throw "'$command' failed: $text" }
    return $text
}

$case0 = Get-Content -Raw -LiteralPath (Join-Path $Case 'tests.json') | ConvertFrom-Json
$id = $case0.take
$clips = Join-Path $Case 'clips'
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
    $raw = Join-Path $clips "raw_cap$Cap.mp4"
    if ($Clip) {
        New-Item -ItemType Directory -Force $clips | Out-Null
        & (Join-Path $RepoRoot 'tools\Record-Clip.ps1') -Start -Out $raw
    }
    try { $result = Invoke-Game "pad-replay $id cap=$Cap travel=1 near=1" 400 }
    finally { if ($Clip) { & (Join-Path $RepoRoot 'tools\Record-Clip.ps1') -Stop -NoSheet } }
    Write-Output $result
    if ($Clip) {
        # The take ends as the replay does: keep its length and a second before it.
        . (Join-Path $RepoRoot 'tools\Recorder.ps1')
        $out = Join-Path $clips "cap$Cap.mp4"
        & (Find-Ffmpeg) -y -loglevel error -sseof ("-{0}" -f ([double]$case0.seconds + 1.5).ToString([Globalization.CultureInfo]::InvariantCulture)) -i $raw -an -c:v libx264 -crf 30 $out
        if (-not (Test-Path $out)) { throw "no clip $out" }
        Remove-Item $raw
        @{ take = $id; cap = $Cap; label = "mirror $(Split-Path $Case -Leaf)" } | ConvertTo-Json | Set-Content ([IO.Path]::ChangeExtension($out, '.json')) -Encoding UTF8
    }
    if ($result -notmatch 'trace (.+\.csv)') { throw 'no run trace' }
    $run = Join-Path $runs "${Fixes}_cap$Cap.csv"
    Copy-Item -LiteralPath $Matches[1] $run -Force
    $near = $Matches[1] -replace '\.csv$', '_near.csv'
    if (Test-Path -LiteralPath $near) { Copy-Item -LiteralPath $near (Join-Path $runs "${Fixes}_cap${Cap}_near.csv") -Force }
} finally {
    try { $null = Invoke-Game 'mode full' 10 } catch { Write-Output "$_" }
}

$base = Join-Path $runs "${Fixes}_cap30.csv"
if ($Cap -ne 30 -and (Test-Path $base)) {
    $text = & (Join-Path $RepoRoot 'tools\Compare-MirrorWindow.ps1') -A $base -B $run -Seconds 60 -Report (Join-Path $runs "${Fixes}_cap$Cap.md")
    Write-Output $text
}

# Both caps filmed: side by side with its contact sheet, named in the case report.
$films = @(Get-ChildItem -Path (Join-Path $clips 'cap*.mp4') -ErrorAction SilentlyContinue | Sort-Object { [int]($_.BaseName -replace '\D') })
if ($Clip -and $films.Count -ge 2) {
    $sbs = Join-Path $clips 'side_by_side.mp4'
    & (Join-Path $RepoRoot 'tools\Make-SideBySide.ps1') -Clips @($films.FullName) -Out $sbs -Title "mirror $(Split-Path $Case -Leaf)"
    Add-Content -LiteralPath (Join-Path $Case 'report.md') -Value @('', "Replay clip, 30 FPS left: ``$sbs``; contact sheet ``$($sbs -replace '\.mp4$', '.sheet.jpg')``.") -Encoding UTF8
}
