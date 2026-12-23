# Usage: plays the world tour's stops of one level (or a slice, -Part 1/2) at the given caps; exit 0 when the tour said "done".
#   -Level LS305 -Exclusive -Arguments '-Level','LS305','-Caps','320','-Part','1/2'
# Output: build\s3tour\<Level>_<caps>[_p<K>of<N>]\autotest.csv, autotest_anims.csv, autotest.log. Stops after -Budget seconds.
param(
    [Parameter(Mandatory)] [string] $Level,
    [string] $Caps = '30',
    [string] $Part = '',
    [int] $Budget = 0,
    [string] $OutRoot = '',
    [string] $Stops = '',     # route ids (comma list): only these stops
    [switch] $NoLead,         # leave out Spyro's own lead stops
    [string] $Suffix = '',    # folder name suffix
    [switch] $Kill            # kill mode: one stop per enemy class, attacked by its weakness until it
                              # dies (tools/worldtour/kill.lua); output in the main checkout's build\kills
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..\..").Path
. "$root\tools\Config.ps1"
. "$root\tools\GameTest.ps1"
. "$root\tools\TestRuns.ps1"

if ($Budget -le 0) { $Budget = 320 } # the coordinator stops a script at 420 s (600 not -Exclusive: pass -Budget 480)
$tag = "{0}_{1}" -f ($Level -replace ",", "+"), ($Caps -replace ',', '-')
if ($Part) { $tag += '_p' + ($Part -replace '/', 'of') }
if ($Suffix) { $tag += '_' + $Suffix }
# A tour's pieces stay in the checkout until Merge-TourParts.ps1 joins them into the main one.
if ($Kill -and -not $OutRoot) { $out = New-ResultFolder 'kills' $tag }
else {
    $out = Join-Path $(if ($OutRoot) { $OutRoot } else { Join-Path $root 'build\s3tour' }) $tag
    $null = New-Item -ItemType Directory -Force $out
}

$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$started = Get-Date
$offset = if (Test-Path $log) { (Get-Item $log).Length } else { 0 }
Remove-Item (Join-Path $ProbeDir 'autotest.stop') -Force -ErrorAction SilentlyContinue

# The tour needs the probe's full mode; its trace CSV is the one costly part it does not read.
if (@($Caps -split ',' | Where-Object { [int] $_ -eq 0 -or [int] $_ -gt 60 }).Count) {
    & "$root\tools\Invoke-Probe.ps1" "eval require('lib.trace').writeRow = function() end" -Timeout 30
    if ($LASTEXITCODE -ne 0) { Write-Host "could not turn the trace CSV off ($LASTEXITCODE)"; exit 3 }
}

$options = "restart caps=$Caps level=$Level"
# Lead stops are added per level after slicing: keep them in the first slice only, or two slices write the same stop twice.
if ($Part) {
    $options += " part=$Part"
    if ($Part -notmatch '^1/') { $options += ' nolead' }
}
if ($Stops) { $options += " stops=$Stops" }
if ($Kill) { $options += ' kill' }
if ($NoLead -and $options -notmatch 'nolead') { $options += ' nolead' }
Write-Host "tour: $options (budget $Budget s, game $GameDir)"
& "$root\tools\Invoke-Probe.ps1" "trigger autotest $options" -Timeout 30
if ($LASTEXITCODE -ne 0) { Write-Host "trigger failed ($LASTEXITCODE)"; exit 3 }

function Read-NewLog {
    if (-not (Test-Path $log)) { return '' }
    $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
    try {
        if ($fs.Length -lt $offset) { $script:offset = 0 }
        $null = $fs.Seek($offset, 'Begin')
        $reader = New-Object IO.StreamReader($fs)
        return $reader.ReadToEnd()
    } finally { $fs.Dispose() }
}

$state = 'cut'
while ($true) {
    Start-Sleep -Seconds 3
    $text = Read-NewLog
    if ($text -match 'autotest: done') { $state = 'done'; break }
    if ($text -match 'autotest error:') { $state = 'error'; break }
    if ($text -match '(?m)autotest: stopped\s*$') { $state = 'stopped'; break }
    if (((Get-Date) - $started).TotalSeconds -gt $Budget) {
        Write-Host "budget reached: stopping the tour"
        [IO.File]::WriteAllText((Join-Path $ProbeDir 'autotest.stop'), '')
        $deadline = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $deadline -and ((Read-NewLog) -notmatch '(?m)autotest: stopped\s*$')) { Start-Sleep 1 }
        $state = 'cut'
        break
    }
}

$text = Read-NewLog
$lines = $text -split "`r?`n" | Where-Object { $_ -match 'autotest' }
[IO.File]::WriteAllLines((Join-Path $out 'autotest.log'), [string[]] $lines)

# The tour's CSVs are stamped per launch; the ones written since this test started are this run's.
foreach ($kind in @(@{ Pattern = 'autotest_anims_*.csv'; Name = 'autotest_anims.csv' },
                    @{ Pattern = 'autotest_2*.csv'; Name = 'autotest.csv' })) {
    $files = Get-ChildItem $ProbeDir -Filter $kind.Pattern -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -ge $started.AddSeconds(-5) } | Sort-Object LastWriteTime
    if (-not $files) { Write-Host "no $($kind.Pattern) written"; continue }
    $dest = Join-Path $out $kind.Name
    $fs = [IO.File]::Open($files[-1].FullName, 'Open', 'Read', 'ReadWrite')
    try {
        $w = [IO.File]::Create($dest)
        try { $fs.CopyTo($w) } finally { $w.Dispose() }
    } finally { $fs.Dispose() }
    Write-Host ("copied {0} -> {1}" -f $files[-1].Name, $dest)
}

# The framerate each cap really reached, from the stops' own lines.
function Get-ReachedFps([string[]] $Lines) {
    $byCap = [ordered]@{}
    foreach ($line in $Lines) {
        if ($line -notmatch 'autotest (\d+) FPS LS\d+ stop .*, ran at (\d+) FPS') { continue }
        $cap = $Matches[1]; $fps = [int] $Matches[2]
        if ($fps -le 0) { continue }
        if (-not $byCap.Contains($cap)) { $byCap[$cap] = @() }
        $byCap[$cap] += $fps
    }
    foreach ($cap in $byCap.Keys) {
        $s = @($byCap[$cap] | Sort-Object)
        [pscustomobject]@{ Cap = [int] $cap; Stops = $s.Count; Median = $s[[int][Math]::Floor($s.Count / 2)]; Lowest = $s[0]
                           Short = [int] $cap -gt 0 -and $s[0] -lt 0.95 * [int] $cap }
    }
}
foreach ($f in Get-ReachedFps $lines) {
    Write-Host ("reached at cap {0}: median {1} FPS, lowest stop {2}, {3} stop(s){4}" -f $f.Cap, $f.Median, $f.Lowest, $f.Stops,
        $(if ($f.Short) { '  BELOW THE CAP' } else { '' }))
}

$csv = Join-Path $out 'autotest.csv'
if (Test-Path $csv) {
    $rows = Import-Csv $csv
    foreach ($g in ($rows | Group-Object cap)) {
        $stops = ($g.Group | Select-Object -ExpandProperty stop -Unique).Count
        $dts = $g.Group | ForEach-Object { [double] $_.tActual } | Where-Object { $_ -gt 0 }
        Write-Host ("cap {0}: {1} stops, {2} rows" -f $g.Name, $stops, $g.Count)
    }
}
$lines | Where-Object { $_ -match 'autotest: (done|stopped|part|\d+ stops|LS\d+ at|kill)|skipped|gave up|error' } |
    ForEach-Object { Write-Host $_ }
Write-Host "state: $state, $([int]((Get-Date) - $started).TotalSeconds) s, output $out"
if ($state -eq 'done') { exit 0 } else { exit 1 }
