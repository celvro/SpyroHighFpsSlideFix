# Usage: Bentley's Outpost (LS324) push block, Nexus bug 1195499 ("pushing boxes with Bentley is incredibly slow",
#   docs/reports/inbox.md): Bentley pushes Pushblock1 along Y with W held for -Seconds by real keys, both ways, at each
#   cap, and the block's distance is printed with how many frames it stood still. Prints "RESULT cap <n>: ..." per cap.
#   Queue it: tools\Request-GameTest.ps1 -Script tools\tests\game\bentley_push.ps1 -Level LS324 -HighCap
#   -Clip '<label>': a video clip of each cap's first push (build\video, queue -Exclusive).
#   -Regression: REGRESSION lines (push200, seconds to push the block 200 units, within 10% of the 30 FPS run).
param([string] $Caps = '30,320', [int] $Runs = 2, [double] $Seconds = 3, [string] $Block = 'Pushblock1', [switch] $Dump, [switch] $Regression, [string] $Clip)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\npcwalk_go.ps1"
$inv = [Globalization.CultureInfo]::InvariantCulture
$lua = (Resolve-Path "$PSScriptRoot\bentley_push.lua").Path -replace '\\', '/'

Go-Level 'LS324'
$null = Invoke-P 'console r.VSync 0'
$null = Invoke-P "eval return require('tools.charbentley') and 'charseq'"
for ($i = 0; $i -lt 30 -and (Invoke-P "eval return pawn:GetClass():GetFName():ToString()") -notmatch 'Bentley'; $i++) {
    if ($i -eq 0) { Write-Host (Invoke-P 'play-as Bentley' 60) }
    Start-Sleep -Seconds 2
}
if ((Invoke-P "eval return pawn:GetClass():GetFName():ToString()") -notmatch 'Bentley') { Write-Output 'RESULT error: Bentley never took over'; exit 1 }
Wait-Settled
$null = Invoke-P "eval if BENTLEY_PUSH then BENTLEY_PUSH.recording = false end return dofile('$lua')"
$null = Invoke-P 'mode replay actors=off'
$end = $Seconds + 0.5
$rows = @()
foreach ($cap in ($Caps -split ',' | ForEach-Object { [int] $_ })) {
    $null = Invoke-P "cap $cap"
    Start-Sleep -Seconds 2
    for ($run = 1; $run -le $Runs; $run++) {
        foreach ($yaw in 90, 270) {
            Write-Host "block: $(Invoke-P "eval return BENTLEY_PUSH.toStart('$Block', $yaw)")"
            $null = Invoke-P "eval return BENTLEY_PUSH.place('$Block', $yaw, 130)"
            Start-Sleep -Seconds 1
            $null = Invoke-P "eval return BENTLEY_PUSH.record('$Block')"
            $clipping = $Clip -and $run -eq 1 -and $yaw -eq 90
            if ($clipping) { & "$PSScriptRoot\..\..\Record-Clip.ps1" -Start -Out "bentley_push_cap$cap.mp4" -Label "$Clip, cap $cap" | Out-Host }
            $null = Invoke-P "charseq name=push$yaw keys=0:dW,$($Seconds.ToString($inv)):uW,$($end.ToString($inv)):end" 60
            if ($clipping) { & "$PSScriptRoot\..\..\Record-Clip.ps1" -Stop | Out-Host }
            $summary = Invoke-P 'eval return BENTLEY_PUSH.summary()'
            $moved = Invoke-P "eval return BENTLEY_PUSH.moved('$Block')"
            $t200 = Invoke-P 'eval return BENTLEY_PUSH.timeTo(200)'
            if ($Dump) { Write-Host (Invoke-P "eval return BENTLEY_PUSH.dump('cap${cap}_yaw${yaw}_run$run')") }
            $fps = if ($summary -match 'frames (\d+) over ([\d.]+) s') { [int]([double]$Matches[1] / [double]::Parse($Matches[2], $inv)) } else { 0 }
            $dist = if ($moved -match 'moved ([\d.]+)') { [double]::Parse($Matches[1], $inv) } else { [double]::NaN }
            Write-Host "cap $cap yaw $yaw ($fps FPS): $moved | $summary"
            $time = if ($t200 -match '([\d.]+)\s*$') { [double]::Parse($Matches[1], $inv) } else { $null }
            Write-Host "  200 units in $(if ($time) { '{0:N3} s' -f $time } else { 'never' })"
            $rows += [pscustomobject]@{ Cap = $cap; Fps = $fps; Moved = $dist; T200 = $time }
        }
    }
}
$null = Invoke-P 'mode full'
$null = Invoke-P 'cap 30'
foreach ($cap in ($rows.Cap | Sort-Object -Unique)) {
    $mine = @($rows | Where-Object Cap -eq $cap)
    Write-Output ("RESULT cap {0}: block moved {1:N1} units in {2} s (mean of {3}), {4:N0} FPS" -f $cap,
        ($mine.Moved | Measure-Object -Average).Average, $Seconds, $mine.Count, ($mine.Fps | Measure-Object -Average).Average)
}
if ($Regression) {
    $ref = @($rows | Where-Object { $_.Cap -eq 30 -and $_.T200 })
    $refMean = if ($ref) { ($ref.T200 | Measure-Object -Average).Average } else { $null }
    foreach ($cap in ($rows.Cap | Sort-Object -Unique | Where-Object { $_ -ne 30 })) {
        $mine = @($rows | Where-Object Cap -eq $cap)
        $fps = [int](($mine.Fps | Measure-Object -Average).Average)
        if (-not $refMean) { Write-Output "REGRESSION $cap push200 - - ERROR no 30 FPS push reached 200 units"; continue }
        $limit = '{0:N3}' -f (0.1 * $refMean)
        if (@($mine | Where-Object { -not $_.T200 }).Count) {
            Write-Output "REGRESSION $cap push200 never $limit FAIL a push never reached 200 units ($fps FPS)"; continue
        }
        $diff = ($mine.T200 | Measure-Object -Average).Average - $refMean
        $result = if ([math]::Abs($diff) -le 0.1 * $refMean) { 'PASS' } else { 'FAIL' }
        Write-Output ("REGRESSION {0} push200 {1:+0.000;-0.000} {2} {3} {4:N3} s against {5:N3} at 30 ({6} FPS)" -f $cap, $diff, $limit, $result,
            ($mine.T200 | Measure-Object -Average).Average, $refMean, $fps)
    }
}
exit 0
