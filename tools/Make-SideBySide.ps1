<#
.SYNOPSIS
    Puts clips of the same replay take side by side, aligned on replay time, each labelled with its cap,
    the frame rate the run reached and its -Label (from tools\Record-Clip.ps1's metadata).

.DESCRIPTION
    Clips from Record-Clip.ps1 -Replay all start at replay time 0 (the probe's start mark), so aligning
    them is starting them together: each is scaled to 1/N of the width, a clip that ends early holds its
    last frame, and the result runs as long as the longest. -Slow plays it slower (2 = half speed), for
    a moment that is over in a few frames. The probe's replay overlay ("[PLAY] <take> @<cap> fps play
    t/T s") is in every clip, so the alignment can be checked by eye.

    Needs ffmpeg (winget install Gyan.FFmpeg); tools\Recorder.ps1's Find-Ffmpeg finds it.

.PARAMETER Clips
    Two or more clips, left to right. Each may have <clip>.json beside it (Record-Clip.ps1 writes it).

.PARAMETER Labels
    Labels instead of the metadata's, one per clip.

.PARAMETER Out
    The output .mp4 (default: next to the first clip, <first>_sbs.mp4).

.PARAMETER Slow
    Slow-motion factor (1 = real time).

.PARAMETER Title
    A line across the top (e.g. the bug's name).

.PARAMETER Width
    Total width (1280: two 640x360 clips), -OutFps 30 and x264 -Crf 30, no audio: small enough to hand around
    (docs\video.md, "Size"). A contact sheet (<out>.sheet.jpg) is written too unless -NoSheet.

.EXAMPLE
    .\tools\Make-SideBySide.ps1 -Clips ramp_30.mp4, ramp_320_fixoff.mp4, ramp_320_fixon.mp4 -Title 'Cloud Temples ramp beam' -Slow 2
#>
param(
    [Parameter(Mandatory)] [string[]] $Clips,
    [string[]] $Labels,
    [string] $Out,
    [double] $Slow = 1,
    [string] $Title = '',
    [int] $Width = 1280,
    [int] $OutFps = 30,
    [int] $Crf = 30,
    [switch] $NoSheet
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Recorder.ps1"

$ffmpeg = Find-Ffmpeg
$ffprobe = Find-Ffmpeg 'ffprobe'
if (-not $ffmpeg) { throw 'ffmpeg not found (winget install Gyan.FFmpeg)' }
if ($Clips.Count -lt 2) { throw 'Give at least two clips' }
$paths = @($Clips | ForEach-Object { (Resolve-Path -LiteralPath $_).Path })
if (-not $Out) { $Out = [IO.Path]::ChangeExtension($paths[0], $null).TrimEnd('.') + '_sbs.mp4' }
$Out = [IO.Path]::GetFullPath($Out)

$n = $paths.Count
$cell = [int]([math]::Floor($Width / $n / 2) * 2)
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("sbs_{0}" -f [guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory -Force $tmp | Out-Null
$noBom = [Text.UTF8Encoding]::new($false)
# drawtext's textfile avoids escaping the label; the font path's colon is escaped for the filter graph.
$font = 'C\:/Windows/Fonts/arialbd.ttf'
if (-not (Test-Path 'C:\Windows\Fonts\arialbd.ttf')) { $font = 'C\:/Windows/Fonts/arial.ttf' }

function Get-Duration([string] $path) {
    $d = & $ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 $path
    return [double]::Parse(($d | Select-Object -First 1), [Globalization.CultureInfo]::InvariantCulture)
}

$filters = New-Object Collections.Generic.List[string]
$inputs = @()
$longest = 0
$metaOut = @()
for ($i = 0; $i -lt $n; $i++) {
    $meta = $null
    if (Test-Path -LiteralPath "$($paths[$i]).json") { $meta = Get-Content -LiteralPath "$($paths[$i]).json" -Raw | ConvertFrom-Json }
    $label = if ($Labels -and $Labels.Count -gt $i) { $Labels[$i] } elseif ($meta -and $meta.cap) {
        $text = "cap $($meta.cap)"
        if ($meta.fps) { $text += "  (ran {0:0} FPS)" -f [double]$meta.fps }
        if ($meta.label) { $text += "`n$($meta.label)" }
        $text
    } else { [IO.Path]::GetFileNameWithoutExtension($paths[$i]) }
    $labelFile = Join-Path $tmp "label$i.txt"
    [IO.File]::WriteAllText($labelFile, $label, $noBom)
    $lf = ($labelFile -replace '\\', '/') -replace ':', '\:'
    $longest = [math]::Max($longest, (Get-Duration $paths[$i]))
    $inputs += @('-i', $paths[$i])
    $fontSize = [int][math]::Max(18, $cell / 32)
    $pattern = "[{0}:v]setpts=PTS-STARTPTS,scale={1}:-2,tpad=stop_mode=clone:stop_duration=3600," +
        "drawtext=fontfile='{2}':textfile='{3}':x=12:y=12:fontsize={4}:fontcolor=white:box=1:boxcolor=black@0.65:boxborderw=8:line_spacing=6[c{0}]"
    $filters.Add(($pattern -f $i, $cell, $font, $lf, $fontSize))
    $metaOut += [ordered]@{ clip = $paths[$i]; label = $label }
}
$stack = (0..($n - 1) | ForEach-Object { "[c$_]" }) -join ''
$last = "[s]"
$filters.Add("${stack}hstack=inputs=$n$last")
if ($Title) {
    $titleFile = Join-Path $tmp 'title.txt'
    [IO.File]::WriteAllText($titleFile, $Title, $noBom)
    $tf = ($titleFile -replace '\\', '/') -replace ':', '\:'
    $filters.Add(("{0}pad=iw:ih+56:0:56:black,drawtext=fontfile='{1}':textfile='{2}':x=(w-tw)/2:y=14:fontsize=30:fontcolor=white[t]" -f $last, $font, $tf))
    $last = '[t]'
}
$speed = if ($Slow -ne 1) { ",setpts={0}*PTS" -f $Slow.ToString([Globalization.CultureInfo]::InvariantCulture) } else { '' }
$filters.Add("${last}null${speed},fps=$OutFps[v]")
$graphFile = Join-Path $tmp 'graph.txt'
[IO.File]::WriteAllText($graphFile, ($filters -join ";`n"), $noBom)
$duration = ($longest * $Slow).ToString('0.###', [Globalization.CultureInfo]::InvariantCulture)
try {
    & $ffmpeg -hide_banner -loglevel error -y @inputs "-/filter_complex" $graphFile -map '[v]' -t $duration `
        -c:v libx264 -preset slow -crf $Crf -pix_fmt yuv420p -an -movflags +faststart $Out
    if ($LASTEXITCODE -ne 0) { throw "ffmpeg failed ($LASTEXITCODE); filter graph: $graphFile" }
    Remove-Item -Recurse -Force $tmp
} catch { throw }
[IO.File]::WriteAllText("$Out.json", ([ordered]@{ kind = 'side-by-side'; slow = $Slow; title = $Title; clips = $metaOut } | ConvertTo-Json -Depth 4), $noBom)
$sheet = if (-not $NoSheet) { & "$PSScriptRoot\Make-ContactSheet.ps1" -Clip $Out -Quiet -Label $(if ($Title) { $Title } else { 'side by side' }) }
Write-Output ("side by side: {0} ({1} clips, {2} s, {3:N0} KB){4}" -f $Out, $n, $duration, ((Get-Item -LiteralPath $Out).Length / 1KB), $(if ($sheet) { ", sheet $sheet" } else { '' }))
