# Usage: Bentley's Outpost (LS324) push block, Nexus bug 1195499 ("pushing boxes with Bentley is incredibly slow",
#   docs/reports/inbox.md): Bentley pushes Pushblock1 along Y with W held for -Seconds by real keys, both ways, at each
#   cap, and the block's distance is printed with how many frames it stood still. Prints "RESULT cap <n>: ..." per cap.
#   Queue it: tools\Request-GameTest.ps1 -Script tools\tests\game\bentley_push.ps1 -Level LS324 -HighCap
param([string] $Caps = '30,320', [int] $Runs = 2, [double] $Seconds = 3, [string] $Block = 'Pushblock1', [switch] $Dump)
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
            $null = Invoke-P "eval return BENTLEY_PUSH.place('$Block', $yaw, 130)"
            Start-Sleep -Seconds 1
            $null = Invoke-P "eval return BENTLEY_PUSH.record('$Block')"
            $null = Invoke-P "charseq name=push$yaw keys=0:dW,$($Seconds.ToString($inv)):uW,$($end.ToString($inv)):end" 60
            $summary = Invoke-P 'eval return BENTLEY_PUSH.summary()'
            $moved = Invoke-P "eval return BENTLEY_PUSH.moved('$Block')"
            if ($Dump) { Write-Host (Invoke-P "eval return BENTLEY_PUSH.dump('cap${cap}_yaw${yaw}_run$run')") }
            $fps = if ($summary -match 'frames (\d+) over ([\d.]+) s') { [int]([double]$Matches[1] / [double]::Parse($Matches[2], $inv)) } else { 0 }
            $dist = if ($moved -match 'moved ([\d.]+)') { [double]::Parse($Matches[1], $inv) } else { [double]::NaN }
            Write-Host "cap $cap yaw $yaw ($fps FPS): $moved | $summary"
            $rows += [pscustomobject]@{ Cap = $cap; Fps = $fps; Moved = $dist }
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
exit 0
