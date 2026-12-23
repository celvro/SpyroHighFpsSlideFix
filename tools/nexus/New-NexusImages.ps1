<#
.SYNOPSIS
    Composes the Nexus page's main gallery picture, header and description before/after pictures from captures (docs/nexus-page/README.md).
.EXAMPLE
    .\tools\nexus\New-NexusImages.ps1 -Main -Left trail.png -Right with.png -Out main.jpg
    .\tools\nexus\New-NexusImages.ps1 -Header -Scenes s1.png,s2.png,s3.png -FocusX 0.7,0.7,0.7 -FocusY 0.5,0.5,0.5 -Zoom 1.5,1.5,1.5 -Out header.jpg
    .\tools\nexus\New-NexusImages.ps1 -Pair -Left before.jpg -Right after.jpg -CropLeft 600,0,840,840 -CropRight 602,8,840,840 -Guide 143,103 -Out jump.jpg
#>
param([switch] $Main, [string] $Left, [string] $Right, [double] $Split = 0.74, [double] $LeftX = 0.13, [double] $RightX = 0.105,
      [switch] $Header, [string[]] $Scenes, [double[]] $FocusX, [double[]] $FocusY, [double[]] $Zoom,
      [switch] $Pair, [double[]] $CropLeft, [double[]] $CropRight, [switch] $Stack, [double[]] $Guide,
      [Parameter(Mandatory)] [string] $Out, [int] $Quality = 88)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$outPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
function New-Canvas([int] $w, [int] $h) {
    $script:bmp = New-Object Drawing.Bitmap $w, $h
    $script:g = [Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'; $g.SmoothingMode = 'AntiAlias'
}
function Add-Text([string] $text, [double] $x, [double] $y, [double] $size, [string] $color, [string] $align = 'Near') {
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $format = New-Object Drawing.StringFormat; $format.Alignment = $align
    $path.AddString($text, (New-Object Drawing.FontFamily 'Segoe UI Black'), 0, $size, (New-Object Drawing.PointF $x, $y), $format)
    $pen = New-Object Drawing.Pen ([Drawing.Color]::FromArgb(235, 22, 12, 34)), ($size * 0.17); $pen.LineJoin = 'Round'
    $g.DrawPath($pen, $path)
    $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.ColorTranslator]::FromHtml($color))), $path)
}
# A slanted panel: corner x at the top and bottom of each side.
function Add-Panel([string] $file, [double[]] $tb, [Drawing.RectangleF] $source, [Drawing.RectangleF] $dest) {
    $clip = New-Object Drawing.Drawing2D.GraphicsPath
    $clip.AddPolygon([Drawing.PointF[]] @((New-Object Drawing.PointF $tb[0], 0), (New-Object Drawing.PointF $tb[1], 0),
        (New-Object Drawing.PointF $tb[3], $bmp.Height), (New-Object Drawing.PointF $tb[2], $bmp.Height)))
    $g.SetClip($clip); $img = [Drawing.Image]::FromFile((Resolve-Path $file).Path)
    $g.DrawImage($img, $dest, $source, 'Pixel'); $img.Dispose(); $g.ResetClip()
}
function Add-Divider([double] $top, [double] $bottom, [double] $width) {
    $g.DrawLine((New-Object Drawing.Pen ([Drawing.Color]::White), $width), [single] $top, [single] -5, [single] $bottom, [single] ($bmp.Height + 5))
}
if ($Main) {
    New-Canvas 1920 1080
    $slant = -120; $x = 1920 * $Split; $size = [Drawing.Image]::FromFile((Resolve-Path $Left).Path); $sw = $size.Width; $sh = $size.Height; $size.Dispose()
    $k = $sw / 1920
    # Both panels at the captures' own scale, so the Spyros compare one to one.
    Add-Panel $Left @(0, ($x + $slant), 0, ($x - $slant)) (New-Object Drawing.RectangleF ($LeftX * $sw), 0, (($x - $slant) * $k), $sh) (New-Object Drawing.RectangleF 0, 0, ($x - $slant), 1080)
    Add-Panel $Right @(($x + $slant), 1920, ($x - $slant), 1920) (New-Object Drawing.RectangleF ($RightX * $sw), 0, ((1920 - $x - $slant) * $k), $sh) (New-Object Drawing.RectangleF ($x + $slant), 0, (1920 - $x - $slant), 1080)
    Add-Divider ($x + $slant) ($x - $slant) 12
    Add-Text 'HIGH FPS' 30 770 150 '#FFFFFF'
    Add-Text 'WITHOUT MOD' 36 938 80 '#FF5A4F'
    Add-Text 'FIXED' 1900 800 120 '#FFFFFF' 'Far'
    Add-Text 'WITH MOD' 1896 940 60 '#5CFF6E' 'Far'
}
if ($Header) {
    New-Canvas 1300 372
    $n = $Scenes.Count; $slant = if ($n -gt 1) { 26 } else { 0 }
    for ($i = 0; $i -lt $n; $i++) {
        $l = 1300 * $i / $n; $r = 1300 * ($i + 1) / $n
        $tb = @($(if ($i) { $l + $slant } else { 0 }), $(if ($i -lt $n - 1) { $r + $slant } else { 1300 }), $(if ($i) { $l - $slant } else { 0 }), $(if ($i -lt $n - 1) { $r - $slant } else { 1300 }))
        $a = [Math]::Min($tb[0], $tb[2]); $w = [Math]::Max($tb[1], $tb[3]) - $a
        $img = [Drawing.Image]::FromFile((Resolve-Path $Scenes[$i]).Path); $iw = $img.Width; $ih = $img.Height; $img.Dispose()
        $scale = [Math]::Max($w / $iw, 372 / $ih) * $Zoom[$i]; $cw = $w / $scale; $ch = 372 / $scale
        $sx = [Math]::Max(0, [Math]::Min($iw - $cw, $FocusX[$i] * $iw - $cw / 2)); $sy = [Math]::Max(0, [Math]::Min($ih - $ch, $FocusY[$i] * $ih - $ch / 2))
        Add-Panel $Scenes[$i] $tb (New-Object Drawing.RectangleF $sx, $sy, $cw, $ch) (New-Object Drawing.RectangleF $a, 0, $w, 372)
    }
    for ($i = 1; $i -lt $n; $i++) { Add-Divider (1300 * $i / $n + $slant) (1300 * $i / $n - $slant) 5 }
}
if ($Pair) {
    # Both crops (x, y, width, height in the source) must be the same size, so the halves compare one to one.
    if ($CropLeft[2] -ne $CropRight[2] -or $CropLeft[3] -ne $CropRight[3]) { throw 'CropLeft and CropRight differ in size' }
    $pw = if ($Stack) { 1200 } else { 600 }; $ph = [int] ($pw * $CropLeft[3] / $CropLeft[2])
    if ($Stack) { New-Canvas $pw ($ph * 2) } else { New-Canvas ($pw * 2) $ph }
    $halves = @(@($Left, $CropLeft, 'WITHOUT MOD', '#FF5A4F'), @($Right, $CropRight, 'WITH MOD', '#5CFF6E'))
    for ($i = 0; $i -lt 2; $i++) {
        $file, $c, $label, $color = $halves[$i]
        $x = if ($Stack) { 0 } else { $pw * $i }; $y = if ($Stack) { $ph * $i } else { 0 }
        $img = [Drawing.Image]::FromFile((Resolve-Path $file).Path)
        $g.DrawImage($img, (New-Object Drawing.RectangleF $x, $y, $pw, $ph), (New-Object Drawing.RectangleF $c[0], $c[1], $c[2], $c[3]), 'Pixel'); $img.Dispose()
        Add-Text $label ($x + 16) ($y + $ph - 72) 46 $color
    }
    # A guide is a height in the source, drawn across both halves in the colour of the half it belongs to.
    for ($i = 0; $i -lt @($Guide).Count; $i++) {
        $pen = New-Object Drawing.Pen ([Drawing.ColorTranslator]::FromHtml($halves[$i][3])), 4; $pen.DashStyle = 'Dash'
        $gy = [single] (($Guide[$i] - $CropLeft[1]) * $ph / $CropLeft[3]); $g.DrawLine($pen, [single] 0, $gy, [single] $bmp.Width, $gy)
    }
    $white = New-Object Drawing.Pen ([Drawing.Color]::White), 6
    if ($Stack) { $g.DrawLine($white, 0, $ph, $pw, $ph) } else { $g.DrawLine($white, $pw, 0, $pw, $ph) }
}
$codec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq 'image/jpeg'
$params = New-Object Drawing.Imaging.EncoderParameters 1
$params.Param[0] = New-Object Drawing.Imaging.EncoderParameter ([Drawing.Imaging.Encoder]::Quality), ([long] $Quality)
$bmp.Save($outPath, $codec, $params); $g.Dispose(); $bmp.Dispose()
'{0}: {1:N0} KB' -f $outPath, ((Get-Item $outPath).Length / 1KB)
