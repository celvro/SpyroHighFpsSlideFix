<#
.SYNOPSIS
    Records the game window with ffmpeg: by hand (-Start/-Stop) or exactly one level replay (-Replay).

.DESCRIPTION
    ffmpeg films the window of this folder's game alone (tools\Recorder.ps1), so other copies may be open and
    windows may cover it. docs\video.md has the details.

    -Replay plays one take through the probe. The probe marks the frames the take starts and ends in
    record_marks.txt, and the raw recording is cut to that span.

    Every clip gets <clip>.json: take, cap, the frame rate the run reached, the span and the recorder.
    Recording costs frame time, so a clip's own frame rate is not the game's: -Baseline plays the replay
    once more without recording first and puts both frame rates in the metadata.

.PARAMETER Start
    Start recording now (paired with -Stop). -Out names the clip.

.PARAMETER Stop
    Stop the recording -Start began, and write the clip to the -Out given at -Start.

.PARAMETER Replay
    Record one replay of -Take at -Cap, cut to the marks.

.PARAMETER Out
    The clip's path (always written as .mp4). Default build\video\<take>_cap<cap>_<stamp>.mp4.
    Under the game test coordinator a relative -Out goes in the test's done folder
    (build\gametest\done\<id>\), next to its result.

.PARAMETER ClipHeight
    Deliverable size, -ClipFps and -Crf: 480 lines, 30 FPS, x264 CRF 30, no audio by default (docs\video.md,
    "Size"). The recorder films the window's own size at 60 FPS; that raw file is deleted unless -KeepRaw.

.PARAMETER NoSheet
    Skip the contact sheet (<clip>.sheet.jpg, tools\Make-ContactSheet.ps1) written beside every clip.

.PARAMETER Label
    A note for the metadata ("FIX_STEP_UP off", ...); tools\Make-SideBySide.ps1 prints it on the clip.

.PARAMETER Baseline
    With -Replay: play the take once without recording first, and record both frame rates.

.PARAMETER PlayOn
    With -Replay: play on after the replay diverges (the probe's diverge=go).

.EXAMPLE
    .\tools\Record-Clip.ps1 -Replay -Take <id> -Cap 320 -Out ramp_320.mp4 -Label 'fix on' -Baseline

.EXAMPLE
    .\tools\Record-Clip.ps1 -Start -Out build\video\by_hand.mp4
    .\tools\Record-Clip.ps1 -Stop
#>
[CmdletBinding(DefaultParameterSetName = 'Replay')]
param(
    [Parameter(ParameterSetName = 'Start', Mandatory)] [switch] $Start,
    [Parameter(ParameterSetName = 'Stop', Mandatory)] [switch] $Stop,
    [Parameter(ParameterSetName = 'Replay', Mandatory)] [switch] $Replay,
    [Parameter(ParameterSetName = 'Replay', Mandatory)] [string] $Take,
    [Parameter(ParameterSetName = 'Replay', Mandatory)] [int] $Cap,
    [Parameter(ParameterSetName = 'Replay')] [switch] $Baseline,
    [Parameter(ParameterSetName = 'Replay')] [switch] $PlayOn,
    [Parameter(ParameterSetName = 'Replay')] [int] $Timeout = 600,
    [Parameter(ParameterSetName = 'Start')] [Parameter(ParameterSetName = 'Replay')] [string] $Out,
    [Parameter(ParameterSetName = 'Start')] [Parameter(ParameterSetName = 'Replay')] [string] $Label = '',
    [int] $Fps = 60,
    [int] $ClipHeight = 480,
    [int] $ClipFps = 30,
    [int] $Crf = 30,
    [switch] $NoSheet,
    [switch] $KeepRaw
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\Takes.ps1"
if ($Take) { $Take = Resolve-Take $Take }
. "$PSScriptRoot\GameTest.ps1"
. "$PSScriptRoot\Recorder.ps1"

$videoDir = Join-Path $BuildDir 'video'
$rawDir = Join-Path $videoDir 'raw'
$stateFile = Join-Path $videoDir 'recording.json'
$marksFile = Join-Path $ProbeDir 'record_marks.txt'
$noBom = [Text.UTF8Encoding]::new($false)

function Resolve-ClipPath([string] $path, [string] $default) {
    if (-not $path) { $path = $default }
    if (-not [IO.Path]::IsPathRooted($path)) {
        $base = if ($env:SPYRO_GAMETEST_ID -and -not ($path -match '[\\/]')) { Join-Path (Get-GameTestPath 'done') $env:SPYRO_GAMETEST_ID } else { $PWD.Path }
        $path = Join-Path $base $path
    }
    if (-not [IO.Path]::GetExtension($path)) { $path += '.mp4' }
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    return [IO.Path]::GetFullPath($path)
}

function New-RawPath { Join-Path $rawDir ("clip_{0}_{1}.mkv" -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $PID) }

# A game that closes ends its recording: what was filmed until then is still the clip.
function Stop-ClipRecorder($rec) {
    try { Stop-Recorder $rec } catch { Write-Warning "$_"; return "$_" }
}

function Write-Clip($rec, [string] $outPath, [double] $from, [double] $to) {
    $outPath = [IO.Path]::ChangeExtension($outPath, '.mp4')
    Export-ClipSpan $rec.raw $outPath $from $to $ClipHeight $ClipFps $Crf
    if ($KeepRaw) { Move-Item -LiteralPath $rec.raw -Destination ([IO.Path]::ChangeExtension($outPath, '.raw.mkv')) -Force }
    else { Remove-Item -LiteralPath $rec.raw -Force }
    return @{ path = $outPath; bytes = (Get-Item -LiteralPath $outPath).Length }
}

# The sheet's header is read from the metadata, so that is written first.
function Write-Meta([string] $clip, $meta) {
    if (-not $NoSheet) { $meta.sheet = [IO.Path]::ChangeExtension($clip, '.sheet.jpg') }
    [IO.File]::WriteAllText("$clip.json", ($meta | ConvertTo-Json -Depth 6), $noBom)
    if (-not $NoSheet) { $null = & "$PSScriptRoot\Make-ContactSheet.ps1" -Clip $clip -Quiet }
}

# The probe's marks: { start = @{take, cap, trace}, end = @{take, cap, reason, elapsed, frames} }.
function Read-Marks {
    $marks = @{}
    if (-not (Test-Path -LiteralPath $marksFile)) { return $marks }
    try {
        $fs = [IO.File]::Open($marksFile, 'Open', 'Read', 'ReadWrite')
        try { $text = ([IO.StreamReader]::new($fs, $noBom)).ReadToEnd() } finally { $fs.Dispose() }
    } catch { return $marks }
    foreach ($line in ($text -split "`r?`n")) {
        $parts = $line.Split("`t")
        if ($parts[0] -notin 'start', 'end') { continue }
        $fields = @{}
        foreach ($p in $parts[1..($parts.Count - 1)]) { if ($p -match '^([^=]+)=(.*)$') { $fields[$Matches[1]] = $Matches[2] } }
        $marks[$parts[0]] = $fields
    }
    return $marks
}

# Invoke-Probe runs in a job, so this thread can watch the marks. With $rec they get the recording's time.
function Invoke-MarkedReplay($rec) {
    [IO.File]::WriteAllText($marksFile, '', $noBom)
    $command = "replay take=$Take cap=$Cap record=1$(if ($PlayOn) { ' diverge=go' })"
    $job = Start-Job -ScriptBlock {
        param($root, $command, $timeout)
        Set-Location $root
        $text = & "$root\tools\Invoke-Probe.ps1" $command -Timeout $timeout 2>&1 | Out-String
        [pscustomobject]@{ code = $LASTEXITCODE; text = $text.Trim() }
    } -ArgumentList $RepoRoot, $command, $Timeout
    $times = @{}
    $deadline = (Get-Date).AddSeconds($Timeout + 30)
    try {
        while ($true) {
            $marks = Read-Marks
            if ($rec) {
                if ($marks.start -and -not $times.ContainsKey('start')) { $times.start = Get-RecorderSeconds $rec }
                if ($marks.end -and -not $times.ContainsKey('end')) { $times.end = Get-RecorderSeconds $rec }
            }
            if ($job.State -ne 'Running') { break }
            if ((Get-Date) -gt $deadline) { throw "the replay did not finish within $Timeout s" }
            Start-Sleep -Milliseconds 5
        }
        $answer = Receive-Job $job -Wait | Select-Object -Last 1
    } finally { Remove-Job $job -Force -ErrorAction SilentlyContinue }
    $marks = Read-Marks
    $result = [ordered]@{ marks = $marks; times = $times; answer = $answer.text; ok = ($answer.code -eq 0) }
    if ($marks.end -and [double]$marks.end.elapsed -gt 0) {
        $result.fps = [math]::Round([double]$marks.end.frames / [double]$marks.end.elapsed, 1)
        $result.frameMs = [math]::Round(1000.0 * [double]$marks.end.elapsed / [double]$marks.end.frames, 3)
    }
    return $result
}

New-Item -ItemType Directory -Force $rawDir | Out-Null

if ($Start) {
    if (Test-Path -LiteralPath $stateFile) {
        $old = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
        if (Get-RecorderProcess $old) { throw "A clip is already being recorded ($stateFile); -Stop it first" }
    }
    $outPath = Resolve-ClipPath $Out (Join-Path $videoDir ("clip_{0}.mp4" -f (Get-Date -Format 'yyyyMMdd_HHmmss')))
    $rec = Start-Recorder (New-RawPath) $Fps
    $rec.out = $outPath
    $rec.label = $Label
    $rec.started = Get-RecorderSeconds $rec
    $rec.recorded = (Get-Date).ToString('o')
    [IO.File]::WriteAllText($stateFile, ($rec | ConvertTo-Json -Depth 6), $noBom)
    Write-Output "recording to $outPath (-Stop ends it)"
    exit 0
}

if ($Stop) {
    if (-not (Test-Path -LiteralPath $stateFile)) { throw 'No clip is being recorded (no -Start)' }
    $rec = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
    $to = Get-RecorderSeconds $rec
    Remove-Item -LiteralPath $stateFile
    $note = Stop-ClipRecorder $rec
    $clip = Write-Clip $rec $rec.out $rec.started $to
    Write-Meta $clip.path ([ordered]@{ kind = 'manual'; label = $rec.label; started = $rec.recorded
        stopped = (Get-Date).ToString('o'); recorder = $rec.recorder; note = $note; bytes = $clip.bytes })
    Write-Output "clip: $($clip.path)"
    exit 0
}

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outPath = Resolve-ClipPath $Out (Join-Path $videoDir ("{0}_cap{1}_{2}.mp4" -f $Take, $Cap, $stamp))
$meta = [ordered]@{ kind = 'replay'; take = $Take; cap = $Cap; label = $Label; recorded = (Get-Date).ToString('o') }

if ($Baseline) {
    Write-Output "baseline: replaying $Take at $Cap FPS without recording"
    $base = Invoke-MarkedReplay $null
    if (-not $base.ok) { throw "baseline replay failed: $($base.answer)" }
    $meta.baseline = [ordered]@{ fps = $base.fps; frameMs = $base.frameMs; answer = $base.answer }
    Write-Output ("baseline: {0} FPS ({1} ms a frame)" -f $base.fps, $base.frameMs)
}

$rec = Start-Recorder (New-RawPath) $Fps
$run = $null
try { $run = Invoke-MarkedReplay $rec }
finally { $stopped = Get-RecorderSeconds $rec; $note = Stop-ClipRecorder $rec }
if (-not $run.ok) { Write-Warning "the replay did not complete: $($run.answer)" }

$meta.recorder = $rec.recorder
if ($note) { $meta.note = $note }
$meta.fps = $run.fps
$meta.frameMs = $run.frameMs
$meta.trace = $run.marks.start.trace
$meta.reason = $run.marks.end.reason
$meta.gameSeconds = if ($run.marks.end) { [double]$run.marks.end.elapsed } else { $null }
$meta.frames = if ($run.marks.end) { [int]$run.marks.end.frames } else { $null }
$meta.probeAnswer = $run.answer
if ($meta.baseline -and $run.frameMs -and $meta.baseline.frameMs) {
    $meta.recordingCostMs = [math]::Round($run.frameMs - $meta.baseline.frameMs, 3)
}
$from, $to = 0.0, $stopped
if ($null -ne $run.times.start) {
    $from = $run.times.start
    if ($null -ne $run.times.end) { $to = $run.times.end }
    $meta.span = [ordered]@{ fromSeconds = [math]::Round($from, 3); lengthSeconds = [math]::Round($to - $from, 3)
        note = 'recording time when the probe marked replay time 0 and the end (polled every 5 ms)' }
} else {
    Write-Warning 'no start mark seen: the clip is the whole recording'
}
$clip = Write-Clip $rec $outPath $from $to
$meta.cut = $null -ne $run.times.start
$meta.bytes = $clip.bytes
$meta.encode = "${ClipHeight}p $ClipFps fps, x264 crf $Crf, no audio"
Write-Meta $clip.path $meta
Write-Output ("clip: {0}  ({1} FPS reached at cap {2}{3})" -f $clip.path, $run.fps, $Cap,
    $(if ($meta.recordingCostMs -ne $null) { ", recording cost {0} ms a frame against {1} FPS without" -f $meta.recordingCostMs, $meta.baseline.fps } else { '' }))
if (-not $run.ok) { exit 1 }
exit 0
