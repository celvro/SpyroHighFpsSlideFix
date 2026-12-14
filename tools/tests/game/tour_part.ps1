# Game-test script: plays the world tour's stops of one level (or one slice of them) at the given caps,
# then copies the tour's CSVs out of the probe folder. One short coordinator request per level and cap,
# instead of Tour-Unattended.ps1 holding the game for hours.
#
#   .\tools\Request-GameTest.ps1 -Script tools\tests\game\tour_part.ps1 -Level LS305 -Exclusive `
#       -Arguments '-Level','LS305','-Caps','320','-Part','1/2'
#
# Output: build\s3tour\<Level>_<caps>[_p<K>of<N>]\autotest.csv, autotest_anims.csv, autotest.log (the
# tour's log lines). Stops after -Budget seconds (autotest.stop), keeping whatever was played; exit 0 when
# the tour said "done", 1 when it was cut short or failed.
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
                              # dies (tools/worldtour/kill.lua); output under build\kills
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..\..").Path
. "$root\tools\Config.ps1"

# The coordinator stops a script at 420 s (exclusive) or 600 s; keep a margin for the copy-out.
if ($Budget -le 0) { $Budget = 320 }   # the coordinator's 420 s (600 shared) includes the ~60 s restart; pass -Budget 480 when not -Exclusive
if (-not $OutRoot) { $OutRoot = Join-Path $root $(if ($Kill) { 'build\kills' } else { 'build\s3tour' }) }
$tag = "{0}_{1}" -f ($Level -replace ",", "+"), ($Caps -replace ',', '-')
if ($Part) { $tag += '_p' + ($Part -replace '/', 'of') }
if ($Suffix) { $tag += '_' + $Suffix }
$out = Join-Path $OutRoot $tag
$null = New-Item -ItemType Directory -Force $out

$log = Join-Path $GameDir 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
$started = Get-Date
$offset = if (Test-Path $log) { (Get-Item $log).Length } else { 0 }
Remove-Item (Join-Path $ProbeDir 'autotest.stop') -Force -ErrorAction SilentlyContinue

$options = "restart caps=$Caps level=$Level"
# Lead stops (Spyro's own flame, charge, hop, glide) are added per level after slicing: keep them in
# the first slice only, so two slices never write the same stop twice at one cap.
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
