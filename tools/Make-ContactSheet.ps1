<#
.SYNOPSIS
    One labelled grid of frames from a clip (a "contact sheet"): the cheap way for Claude (or a reader) to see a
    clip without watching it.

.DESCRIPTION
    Picks -Frames frames spread evenly over the clip (or over -From..-To, or exactly at -At), tiles them
    -Columns wide at -TileWidth each, stamps every tile with its time and puts the clip's label on top
    (cap, the frame rate the run reached and Record-Clip.ps1's -Label, from <clip>.json). Record-Clip.ps1
    clips start at replay time 0, so a tile's time is replay time: put -At on the moment the trace diverges.

    One 960x580 JPEG sheet costs about as much to look at as one full frame (image tokens grow with pixels,
    about width x height / 750), so a 3x3 sheet reads at roughly a ninth of the cost of nine frames.
    docs\video.md ("Size") has the numbers.

.PARAMETER Clip
    The clip (an .mp4 from Record-Clip.ps1 or Make-SideBySide.ps1).

.PARAMETER Out
    Default: <clip without extension>.sheet.jpg.

.PARAMETER At
    Exact times (seconds into the clip) instead of an even spread.

.PARAMETER Quiet
    Print only the sheet's path.

.EXAMPLE
    .\tools\Make-ContactSheet.ps1 -Clip ls224_cap320_fixoff.mp4 -From 1.2 -To 2.8
#>
param(
    [Parameter(Mandatory)] [string] $Clip,
    [string] $Out,
    [int] $Frames = 9,
    [int] $Columns = 3,
    [int] $TileWidth = 320,
    [double] $From = -1,
    [double] $To = -1,
    [double[]] $At,
    [string] $Label,
    [switch] $Quiet
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Obs.ps1"
$ffmpeg = Find-Ffmpeg
$ffprobe = Find-Ffmpeg 'ffprobe'
if (-not $ffmpeg) { throw 'ffmpeg not found (winget install Gyan.FFmpeg)' }
$Clip = (Resolve-Path -LiteralPath $Clip).Path
if (-not $Out) { $Out = [IO.Path]::ChangeExtension($Clip, '.sheet.jpg') }
$inv = [Globalization.CultureInfo]::InvariantCulture

$d = & $ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 $Clip
$duration = [double]::Parse(($d | Select-Object -First 1), $inv)
if (-not $At) {
    $a = if ($From -ge 0) { $From } else { 0 }
    $b = if ($To -ge 0) { [math]::Min($To, $duration) } else { $duration }
    $At = @(0..($Frames - 1) | ForEach-Object { $a + ($_ + 0.5) * ($b - $a) / $Frames })
}
$At = @($At | Where-Object { $_ -lt $duration } | Sort-Object)
if (-not $At) { throw "no frame time inside the clip ($duration s)" }
$rows = [int][math]::Ceiling($At.Count / $Columns)
$cols = [math]::Min($Columns, $At.Count)

if (-not $Label -and (Test-Path -LiteralPath "$Clip.json")) {
    $meta = Get-Content -LiteralPath "$Clip.json" -Raw | ConvertFrom-Json
    if ($meta.cap) {
        $Label = "$($meta.take)  cap $($meta.cap)"
        if ($meta.fps) { $Label += "  (ran {0:0} FPS)" -f [double]$meta.fps }
        if ($meta.label) { $Label += "  $($meta.label)" }
    } elseif ($meta.title) { $Label = $meta.title }
}
if (-not $Label) { $Label = [IO.Path]::GetFileNameWithoutExtension($Clip) }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("sheet_{0}" -f [guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory -Force $tmp | Out-Null
$noBom = [Text.UTF8Encoding]::new($false)
$labelFile = Join-Path $tmp 'label.txt'
[IO.File]::WriteAllText($labelFile, $Label, $noBom)
$lf = ($labelFile -replace '\\', '/') -replace ':', '\:'
$font = if (Test-Path 'C:\Windows\Fonts\arialbd.ttf') { 'C\:/Windows/Fonts/arialbd.ttf' } else { 'C\:/Windows/Fonts/arial.ttf' }

# Each wanted time picks the first frame at or after it.
$pick = ($At | ForEach-Object { "gte(t\,{0})*lt(prev_t\,{0})" -f $_.ToString('0.###', $inv) }) -join '+'
$stamp = "drawtext=fontfile='$font':text='t %{eif\:floor(t)\:d}.%{eif\:mod(floor(t*100)\,100)\:d\:2} s':" +
    "x=6:y=h-th-6:fontsize=16:fontcolor=white:box=1:boxcolor=black@0.6:boxborderw=4"
$graph = "[0:v]select='$pick',scale=${TileWidth}:-2,$stamp,tile=${cols}x${rows}:padding=2:color=black," +
    "pad=iw:ih+34:0:34:black,drawtext=fontfile='$font':textfile='$lf':x=8:y=8:fontsize=18:fontcolor=white[v]"
$graphFile = Join-Path $tmp 'graph.txt'
[IO.File]::WriteAllText($graphFile, $graph, $noBom)
try {
    & $ffmpeg -hide_banner -loglevel error -y -i $Clip '-/filter_complex' $graphFile -map '[v]' -frames:v 1 -fps_mode vfr -q:v 5 $Out
    if ($LASTEXITCODE -ne 0) { throw "ffmpeg failed ($LASTEXITCODE); filter graph: $graphFile" }
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
if ($Quiet) { Write-Output $Out }
else { Write-Output ("sheet: {0} ({1} frames, {2:N0} KB)" -f $Out, $At.Count, ((Get-Item -LiteralPath $Out).Length / 1KB)) }
