# Game-test script: Agent 9's basic moves at each cap with identical real keys, recorded by char_agent9.lua into
# build\char_agent9\<stamp>\ for char_agent9_compare.ps1. Queue: -Level LS333 -Exclusive. docs/findings/char-agent9.md
param([string] $Caps = '30,320', [string] $Level = 'LS333', [switch] $Map, [string] $Only = '', [switch] $Regression, [Alias('Video')] [switch] $Clip, [string] $ClipLabel = '')
# -Clip (or -Video): a clip per cap; queue -Exclusive -Main. The coordinator looks for "video" in the arguments.
# -Only firehold,jumphold: just those phases.
$onlyList = @($Only -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
. (Join-Path $PSScriptRoot 'Sp3Char.ps1')
Initialize-Sp3Char -Family 'Agent9' -Level $Level -Regression:$Regression
$repo = $script:Sp3Repo
$probe = $script:Sp3Probe
$luaFile = Join-Path $PSScriptRoot 'char_agent9.lua'

$window = Get-Sp3Window
if ($window -eq [IntPtr]::Zero) { Write-Host "no game window for $GameExe"; exit 1 }

# The schedule: @(time s, 'd'|'u', key). Phases are labelled for the comparison.
$schedule = [System.Collections.Generic.List[object]]::new()
$phaseList = [System.Collections.Generic.List[object]]::new()
$script:at = 1.0
function Phase([string] $name, [object[]] $events, [double] $length, [double] $rest) {
    if ($onlyList.Count -and $onlyList -notcontains $name) { return }
    $phaseList.Add([pscustomobject]@{ name = $name; start = $script:at; length = $length })
    foreach ($e in $events) { $schedule.Add([pscustomobject]@{ t = $script:at + $e[0]; kind = $e[1]; key = $e[2] }) }
    $script:at += $length + $rest
}
Phase 'walk' @(@(0, 'd', 'W'), @(2.5, 'u', 'W')) 2.5 2.0
Phase 'back' @(@(0, 'd', 'S'), @(2.5, 'u', 'S')) 2.5 2.0
Phase 'right' @(@(0, 'd', 'D'), @(1.5, 'u', 'D')) 1.5 1.5
Phase 'left' @(@(0, 'd', 'A'), @(1.5, 'u', 'A')) 1.5 1.5
Phase 'runturn' @(@(0, 'd', 'W'), @(1.2, 'd', 'D'), @(2.7, 'u', 'D'), @(2.7, 'u', 'W')) 2.7 2.0
Phase 'jumptap' @(@(0, 'd', 'Space'), @(0.08, 'u', 'Space')) 0.08 1.8
Phase 'jumphold' @(@(0, 'd', 'Space'), @(0.8, 'u', 'Space')) 0.8 1.5
Phase 'runjump' @(@(0, 'd', 'S'), @(1.0, 'd', 'Space'), @(1.5, 'u', 'Space'), @(2.4, 'u', 'S')) 2.4 2.0
Phase 'firetap' @(@(0, 'd', 'X'), @(0.08, 'u', 'X'), @(1.0, 'd', 'X'), @(1.08, 'u', 'X'), @(2.0, 'd', 'X'), @(2.08, 'u', 'X')) 2.08 1.5
Phase 'firehold' @(@(0, 'd', 'X'), @(3.0, 'u', 'X')) 3.0 1.5
Phase 'firewalk' @(@(0, 'd', 'W'), @(0.3, 'd', 'X'), @(2.3, 'u', 'X'), @(2.5, 'u', 'W')) 2.5 2.0
Phase 'Q' @(@(0, 'd', 'Q'), @(1.0, 'u', 'Q')) 1.0 1.2
Phase 'E' @(@(0, 'd', 'E'), @(1.0, 'u', 'E')) 1.0 1.2
Phase 'Two' @(@(0, 'd', 'Two'), @(1.0, 'u', 'Two')) 1.0 1.2
Phase 'X' @(@(0, 'd', 'X'), @(1.0, 'u', 'X')) 1.0 1.2
Phase 'freelook' @(@(0, 'd', 'F'), @(0.8, 'd', 'D'), @(1.8, 'u', 'D'), @(2.2, 'd', 'X'), @(2.28, 'u', 'X'), @(3.0, 'u', 'F'), @(3.4, 'd', 'F'), @(3.48, 'u', 'F')) 3.48 1.5
$total = $script:at
$sorted = $schedule | Sort-Object t

$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path $repo "build\char_agent9\$stamp"
New-Item -ItemType Directory -Force $outDir | Out-Null
$phaseList | Export-Csv -NoTypeInformation (Join-Path $outDir 'phases.csv')

Write-Host (Invoke-Eval "return dofile([[$luaFile]])")
$err = Enter-Sp3Character 60
if ($err) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $err; exit 1 }
$info = Invoke-Eval 'return A9.info()'
Write-Host "start: $info"
Write-Host (Invoke-Eval 'return A9.hook()')
# The ground at his start is a narrow walkway over water, so the moves run on the probe's test room floor, over the same
# X/Y so the float32 position grid is the level's.
if (-not $Map) {
    $err = Enter-Sp3Room
    if ($err) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $err; exit 1 }
} else {
    Write-Host (Invoke-Eval ('local l = pawn:K2_GetActorLocation(); local r = pawn:K2_GetActorRotation(); local c = pc:GetControlRotation(); ' +
        'A9.home = { x = l.X, y = l.Y, z = l.Z, yaw = r.Yaw, cyaw = c.Yaw, cpitch = c.Pitch }; return string.format("home %.1f %.1f %.1f yaw %.1f ctrl %.1f/%.1f", l.X, l.Y, l.Z, r.Yaw, c.Yaw, c.Pitch)'))
}
if ($Map) {
    foreach ($spec in @(@(1500, 100), @(3750, 250))) {
        $res = Invoke-Eval ("local h = A9.home; return A9.groundMap(h.x, h.y, h.z, $($spec[0]), $($spec[1]))") -Timeout 60
        Write-Host "== ground map radius $($spec[0]) step $($spec[1]) (row 1 = +Y, columns +X to the right; @ = Agent 9)"
        (($res -replace '^ok:\s*', '') -split '\|') | ForEach-Object { Write-Host "  |$_|" }
    }
    Write-Host (Invoke-Eval 'local out = {}; for _, b in ipairs(A9.water or {}) do out[#out+1] = string.format("x %.0f..%.0f y %.0f..%.0f z %.0f..%.0f", b[1], b[2], b[3], b[4], b[5], b[6]) end; return "water: " .. table.concat(out, " ; ")')
    Write-Host (Invoke-Eval ('local h = A9.home; local out = {}; for _, c in ipairs(FindAllOf("Character") or {}) do if c:IsValid() and c:GetAddress() ~= pawn:GetAddress() then ' +
        'local l = c:K2_GetActorLocation(); local d = math.sqrt((l.X-h.x)^2 + (l.Y-h.y)^2); if d < 4000 then out[#out+1] = string.format("%s d=%.0f at %+.0f %+.0f %+.0f", c:GetClass():GetFName():ToString(), d, l.X-h.x, l.Y-h.y, l.Z-h.z) end end end; ' +
        'return "characters within 4000: " .. table.concat(out, " ; ")') -Timeout 60)
    exit 0
}

$exit = 0
$run = 0
foreach ($cap in ($Caps -split ',')) {
    $run++
    # A run that leaves the level (water, a death) hands the controller back to Spyro in the hub: stop there.
    $who = Invoke-Eval 'return A9.info()'
    if ($who -notmatch 'Agent9') { Write-Host "Agent 9 is no longer playing before cap $cap ($who); stopping"; $exit = 1; break }
    & $probe "cap $cap" -Timeout 20 | Out-Null
    if (-not (Reset-Sp3Home)) { Write-Host "Agent 9 cannot move before cap $cap; stopping"; $exit = 1; break }
    Start-Sleep -Seconds 2
    [void](Reset-Sp3Home) # again: the camera settles behind him after the first
    Start-Sleep -Seconds 1.5
    Write-Host (& $probe "mode replay actors=off" -Timeout 20 2>&1 | Out-String).Trim()
    $label = "run${run}_cap$cap"
    # The recorder first: starting it takes a moment, and the phase windows count from the recorder's start
    if ($Clip) { & (Join-Path $RepoRoot 'tools\Record-Clip.ps1') -Start -Out "a9_$label.mp4" -Label "Agent 9 cap $cap $ClipLabel" | Out-Host }
    Write-Host "== cap $cap -> $(Invoke-Eval "return A9.start('$label')")"
    $log = Send-Sp3Keys $window $sorted ($total + 0.5)
    if ($Clip) { & (Join-Path $RepoRoot 'tools\Record-Clip.ps1') -Stop | Out-Host }
    $csv = Invoke-Eval 'return A9.stop()'
    $csv = ($csv -replace '^(ok|done):\s*', '').Trim()
    Write-Host "recorded $csv"
    & $probe "mode full" -Timeout 20 | Out-Null
    Set-Content -Path (Join-Path $outDir "keys_$label.csv") -Value (@('t,kind,key,sent') + $log) -Encoding ascii
    if (Test-Path -LiteralPath $csv) { Copy-Item -LiteralPath $csv (Join-Path $outDir "a9_$label.csv") } else { Write-Host "missing $csv"; $exit = 1 }
    Write-Host (Invoke-Eval 'return A9.info()')
}
# The spot's own ceiling: 3 s uncapped, standing, same probe mode.
if (-not $exit -and @($Caps -split ',' | Where-Object { [int]$_ -gt 60 }).Count) {
    & $probe 'cap 0' -Timeout 20 | Out-Null
    & $probe 'mode replay actors=off' -Timeout 20 | Out-Null
    Start-Sleep -Seconds 1
    Invoke-Eval "return A9.start('ceiling')" | Out-Null
    Start-Sleep -Seconds 3
    $csv = (Invoke-Eval 'return A9.stop()') -replace '^(ok|done):\s*', ''
    & $probe 'mode full' -Timeout 20 | Out-Null
    if (Test-Path -LiteralPath $csv.Trim()) {
        Copy-Item -LiteralPath $csv.Trim() (Join-Path $outDir 'ceiling_uncapped.csv')
        $dts = @(Get-Content -LiteralPath $csv.Trim() | Select-Object -Skip 1 | Where-Object { $_ -notlike '#*' } |
            ForEach-Object { [double]::Parse($_.Split(',')[1], [Globalization.CultureInfo]::InvariantCulture) } | Where-Object { $_ -gt 0 } | Sort-Object)
        if ($dts.Count) {
            Write-Host ('ceiling: uncapped, standing in the test room, mode replay actors=off: mean {0:F1} FPS, median {1:F1} ({2} frames)' -f
                ($dts.Count / ($dts | Measure-Object -Sum).Sum), (1 / $dts[[int]($dts.Count / 2)]), $dts.Count)
        }
    }
}
if (-not $Map) { Exit-Sp3Room }
& $probe 'cap 30' -Timeout 20 | Out-Null
Write-Host "out: $outDir"
$compare = Join-Path $PSScriptRoot 'char_agent9_compare.ps1'
if (Test-Path $compare) {
    if ($Regression) { & $compare -Dir $outDir -Regression | ForEach-Object { if ("$_" -like 'REGRESSION *') { Write-Output "$_" } else { Write-Host "$_" } } }
    else { & $compare -Dir $outDir | Out-Host }
}
exit $exit
