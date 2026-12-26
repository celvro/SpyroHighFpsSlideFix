<#
.SYNOPSIS
    Game test of the probe's cross-game sync (tools/sync.lua, docs/findings/mirror-sync.md). Queue it -Exclusive:
      .\tools\Request-GameTest.ps1 -Script tools\tests\game\mirror_sync.ps1 -Arguments '-Level','LS102' -Exclusive -Wait
    Starts two spare game copies (not coordinator slots: a test cannot start those) in -Level, the source at 30 FPS and
    the target at -Cap. Collects gems, breaks a chest, kills an enemy and moves Spyro in the source, and collects other
    gems in the target. Then one sync, and each category is checked in the target. In LS201 also a sync out of the
    water and one into it, both by L2 on the virtual pad, then a run by both and the drift it leaves. In LS302 also syncs
    onto and off the skateboard, with the lizard challenge's enemies if it runs, and presses in quick succession.
    -Via LS312,LS331: the target travels there and back until its level lies at another height than the source's.
    REGRESSION lines: 1 is right, 0 wrong.
#>
param([string] $Level = 'LS102', [int] $Cap = 320, [string] $Source = 'g', [string] $Target = 'h', [int] $Gems = 4,
    [string] $Reload = 'auto', [string[]] $Via = @(), [switch] $KeepOpen)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\..\Config.ps1"
. "$PSScriptRoot\..\..\GameTest.ps1"
. "$PSScriptRoot\..\..\TestRuns.ps1"
$probe = Join-Path $RepoRoot 'tools\Invoke-Probe.ps1'
$copyRoot = if ($env:SPYRO_COPIES_ROOT) { $env:SPYRO_COPIES_ROOT } else { 'C:\SpyroCopies' }
$a = Join-Path $copyRoot $Source
$b = Join-Path $copyRoot $Target
$outDir = New-ResultFolder 'mirror' ("sync_{0}_{1}" -f $Level, (Get-Date -Format yyyyMMdd_HHmmss))

. "$PSScriptRoot\TwoCopies.ps1"
$bad = 0
function Check([string] $name, [bool] $ok, [string] $note) {
    if (-not $ok) { $script:bad++ }
    Write-Output ('REGRESSION {0} {1} {2} 1 {3} {4}' -f $Cap, $name, [int] $ok, $(if ($ok) { 'PASS' } else { 'FAIL' }), $note)
}

# What stays apart where running quests forbid a reload: the one enemy only the target killed, its weapon and its treasure.
function Hide-OwnKill([string] $answer) {
    $answer -replace 'counters 1 of (\d+) differ \(collected item 1: [^;|]*\)', 'counters ok ($1)' `
        -replace 'enemies 1 of (\d+) differ \([^;|]* alive only in the source\)', 'enemies ok ($1)' `
        -replace 'level actors 1 of (\d+) differ \([^;|]* only in the source\)', 'level actors ok ($1)'
}

# The level in a line: gems left, chests, enemies, counters, quest scripts.
$summaryLua = "require('tools.sync').describe(pawn, pc, cmc)"

$saved = $env:SPYRO_GAME_DIR
$started = @()
try {
    # The coordinator watches its own slot's game, which stands still while the two copies work.
    $null = & $probe 'wait 400 the sync test runs in two other game copies' -Quiet 2>&1
    # One save in both: what a level counts as collected comes from the save's records, which no sync can take away.
    $saves = $a, $b | ForEach-Object { Join-Path (Get-Content (Join-Path $_ 'gamecopy.json') -Raw | ConvertFrom-Json).savedDir 'SaveGames' }
    if ((Test-Path $saves[0]) -and (Test-Path $saves[1])) { Copy-Item (Join-Path $saves[0] '*') $saves[1] -Force }
    foreach ($pair in @(@($a, $Source), @($b, $Target))) { Start-Copy $pair[0] $pair[1]; $started += $pair[0] }
    Wait-InLevel $a $Source
    Wait-InLevel $b $Target
    $null = Invoke-In $a 'cap 30'
    $null = Invoke-In $b "cap $Cap"
    foreach ($d in $a, $b) { $null = Invoke-In $d 'mode replay actors=off' }
    Start-Sleep -Seconds 2
    Say "source: $((Invoke-In $a 'state' 10).Text)"
    Say "target: $((Invoke-In $b 'state' 10).Text)"
    $height = "(function() local _, o = require('lib.levels').current(pawn) return string.format('height=%.0f', o.Z) end)()"
    if ($Via) {
        $sourceAt = Eval-In $a $height
        foreach ($stop in ($Via -split ",")) {
            foreach ($level in $stop, $Level) {
                $null = Invoke-In $b "travel $level" 90
                $null = Invoke-In $b "settle level=$level" 90
            }
            $targetAt = Eval-In $b $height
            Say "level height: source $sourceAt, target $targetAt after $stop"
            if ($targetAt -ne $sourceAt) { break }
        }
        Check 'otherHeight' ($targetAt -ne $sourceAt) 'the two games have the level at different heights'
    }
    $points = "(function() local n = require('lib.skillpoints').note(pawn, '$Level') local t = {} for id, had in pairs(n and n.ids or {}) do t[#t + 1] = id .. '=' .. tostring(had) end table.sort(t) return 'points ' .. table.concat(t, ' ') end)()"
    $pointsBefore = Eval-In $b $points
    Say "source before: $(Eval-In $a $summaryLua)"
    Say "target before: $(Eval-In $b $summaryLua)"

    # The source plays on: gems, a chest, an enemy, and Spyro somewhere else.
    Say "source: $((Invoke-In $a "sync-test gems=$Gems chest=1 enemy=1 from=1" 120).Text)"
    # The target has gone its own way too: a chest and an enemy the source still has.
    Say "target: $((Invoke-In $b 'sync-test chest=3 enemy=3' 120).Text)"
    Start-Sleep -Seconds 2
    Say "source changed: $(Eval-In $a $summaryLua)"
    Say "target changed: $(Eval-In $b $summaryLua)"

    $export = Invoke-In $a "sync-export $outDir" 30
    Say "export: $($export.Text)"
    if ($export.Text -notmatch 'file=(.+?\.txt)') { throw 'no state file' }
    $file = $Matches[1]

    $before = Invoke-In $b "sync-diff $file" 30
    Say "target against the file, before: $($before.Text)"
    Check 'differsBefore' ($before.Text -match '^(\d+) categor' -and [int] $Matches[1] -ge 3) 'the two games are apart before the sync'

    $import = Invoke-In $b "sync-import reload=$Reload $file" 150
    Say "import: $($import.Text)"
    Check 'imported' $import.Ok 'the import ran to its end'
    $seconds = if ($import.Text -match ' (\d+\.\d) s') { [double] $Matches[1] } else { 999 }
    Check 'importTime' ($seconds -lt 16) "$seconds s"
    $events = Join-Path $outDir 'sync_events.txt'
    function Read-Events([string] $kind) { if (Test-Path $events) { @(Get-Content $events | Where-Object { $_ -match "`t$kind`t" }) } else { @() } }
    $questsKept = "$(Read-Events 'import-start')" -match 'not reloading: its quests would start over'
    $answer = $import.Text
    if ($questsKept) { Say 'quests kept running: the enemy the target killed stays dead there'; $answer = Hide-OwnKill $answer }
    foreach ($category in 'spyro', 'counters', 'spirit', 'gems', 'chests', 'enemies', 'characters', 'spawned loot', 'level actors') {
        $ok = $answer -match ([regex]::Escape($category) + ' ok \((\d+)\)')
        $note = if ($ok) { "$($Matches[1]) compared" } elseif ($answer -match ([regex]::Escape($category) + ' (\d+ of \d+ differ \([^|]*\))')) { $Matches[1] } else { 'not in the answer' }
        Check ($category -replace ' ', '') $ok $note
    }
    Start-Sleep -Seconds 3
    $after = Invoke-In $b "sync-diff $file" 30
    Say "target against the file, 3 s later: $($after.Text)"
    $sourceNow, $targetNow = (Eval-In $a $summaryLua), (Eval-In $b $summaryLua)
    Say "source after: $sourceNow"
    Say "target after: $targetNow"
    # Spyro 3: a level's NPCs talk and walk only while its quest script runs, and a sublevel reload ends it.
    $quests = $sourceNow, $targetNow | ForEach-Object { if ("$_" -match 'quests=(\d+/\d+)') { $Matches[1] } else { '?' } }
    Check 'quests' ($quests[0] -ne '?' -and $quests[0] -eq $quests[1]) "quest scripts running: source $($quests[0]), target $($quests[1])"
    $pointsAfter = Eval-In $b $points
    Check 'skillPoints' ($pointsAfter -eq $pointsBefore) "target before: $pointsBefore; after: $pointsAfter"
    $state = (Invoke-In $b 'state' 10).Text
    Check 'stands' ($state -match 'mode=Walking') "target: $state"
    Say "target fps: $state"
    Check 'events' ((Read-Events 'export').Count -eq 1 -and (Read-Events 'import-done').Count -eq 1) 'one export and one import-done line in sync_events.txt'

    # The player's way: both games in mirror mode, the source goes on, one press of the probe's key in the source.
    Say "source: $((Invoke-In $a "sync-test gems=2 from=$($Gems + 12)" 120).Text)"
    Say "source: $((Invoke-In $a "mirror role=source dir=$outDir" 20).Text)"
    Say "target: $((Invoke-In $b "mirror role=target dir=$outDir" 20).Text)"
    $key = if ((Invoke-In $a 'keys' 10).Text -match '\b(INS\w*)\b') { $Matches[1] } else { 'INS' }
    $press = Invoke-In $a "key $key" 20
    Say "source: key $key, $($press.Text)"
    $deadline = (Get-Date).AddSeconds(40)
    while ((Get-Date) -lt $deadline -and (Read-Events 'import-done').Count + (Read-Events 'import-failed').Count -lt 2) { Start-Sleep -Milliseconds 500 }
    $done = @(Read-Events 'import-done')
    $last = if ($done.Count -ge 2) { $done[-1] } else { '' }
    Check 'keyImported' ($done.Count -eq 2) 'a press in the source made the target import'
    if ($questsKept) { $last = Hide-OwnKill $last }
    Check 'keyMatches' ($last -match "`t[\d.]+ s[^,]*, \d+ categor" -and $last -notmatch ' of \d+ differ') ($last -replace '^.*\t', '')
    $times = @((Read-Events 'export')[-1], (Read-Events 'import-start')[-1] | ForEach-Object { if ($_ -match "`tutc=(\d+\.\d+)`t") { [double] $Matches[1] } })
    $gap = if ($times.Count -eq 2) { [Math]::Round($times[1] - $times[0], 3) } else { 999 }
    Check 'sharedClock' ($gap -ge 0 -and $gap -lt 1.5) "the target started $gap s after the source's export, on the shared clock"
    # Until there are more finished imports than $n.
    function Wait-Import([int] $n) {
        $until = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $until -and (Read-Events 'import-done').Count -le $n) { Start-Sleep -Milliseconds 200 }
    }
    if ($Level -eq 'LS201') {
        # Both games read the one virtual pad; only the source acts on L2.
        $spyro = "(function() local s = require('lib.spyroplace').read(pawn, pc, cmc, {x=0,y=0,z=0}) return string.format('mode=%d jumping=%s swimming=%s z=%.0f', s.mode, tostring(s.jumping), tostring(s.swimming), s.z) end)()"
        $land = 'teleport -98.9 -3211.9 -170 rel'
        $water = 'teleport 777 -2248 -200 rel'
        function Sync-ByPad([string] $name) {
            $n = (Read-Events 'import-done').Count
            Say "${name}: source $(Eval-In $a $spyro) | target $(Eval-In $b $spyro)"
            Say "pad: $((Invoke-In $a 'pad-press 0 lt=1 hold=0.2' 20).Text)"
            Wait-Import $n
            Check "${name}Pad" ((Read-Events 'import-done').Count -eq $n + 1) 'one press of L2 made one import'
            Start-Sleep -Seconds 2
            $script:s, $script:t = (Eval-In $a $spyro), (Eval-In $b $spyro)
            Say "$name after 2 s: source $s | target $t"
        }
        Start-VirtualPad $a
        # Drift: both run by the one pad, stop, and the target is put onto the source; a large gap is only reported.
        $place = "(function() local _, o = require('lib.levels').current(pawn) local s = require('lib.spyroplace').read(pawn, pc, cmc, {x=o.X,y=o.Y,z=o.Z}) return string.format('%.2f %.2f %.2f %.2f %.2f', s.x, s.y, s.z, s.yaw, s.camYaw or 0) end)()"
        function Read-Place([string] $dir) { , @([regex]::Matches((Eval-In $dir $place), '-?\d+\.\d+') | ForEach-Object { [double] $_.Value }) }
        function Get-Gap { $p, $q = (Read-Place $a), (Read-Place $b); [Math]::Round([Math]::Sqrt([Math]::Pow($p[0] - $q[0], 2) + [Math]::Pow($p[1] - $q[1], 2) + [Math]::Pow($p[2] - $q[2], 2)), 2) }
        # camera_turn.ps1's spot: the widest flat ground in the player's recordings.
        foreach ($d in $a, $b) {
            $null = Invoke-In $d 'teleport -1025 -2475 -6 yaw=0 rel'
            $null = Eval-In $d '(function() pc:SetControlRotation({Pitch=0,Yaw=0,Roll=0}) pawn.FollowCamera:SetCameraYaw(0) return 1 end)()'
        }
        Start-Sleep -Seconds 3
        $n = (Read-Events 'nudge').Count
        # One short push: longer runs part them by more than drift (docs/findings/mirror-sync.md).
        $null = Invoke-In $a 'pad-press 0 lx=1 hold=0.3' 10
        Start-Sleep -Seconds 2
        $gap = Get-Gap
        $nudges = @(Read-Events 'nudge' | Select-Object -Skip $n | ForEach-Object { ($_ -split "`t")[-1] })
        Say "drift: source $(Eval-In $a $spyro) | target $(Eval-In $b $spyro)"
        Check 'driftOnLand' (((Eval-In $a $spyro), (Eval-In $b $spyro) -match 'mode=1 jumping=0').Count -eq 2) 'both ended the run standing on land'
        Check 'driftNudged' ($nudges.Count -ge 1 -and $gap -lt 1) "$gap units apart after a run; nudges: $($nudges -join ' | ')"
        $n = (Read-Events 'nudge').Count
        Start-Sleep -Seconds 6
        Check 'driftQuiet' ((Read-Events 'nudge').Count -eq $n) 'no further nudge while both stand'
        # A nudge that tilts the target's camera sets off the next one.
        $tilts = @($a, $b | ForEach-Object { [double] (Eval-In $_ "string.format('%.2f', (pc:GetControlRotation().Pitch + 180) % 360 - 180)") })
        Check 'driftTilt' ([Math]::Abs($tilts[0] - $tilts[1]) -lt 1) "camera tilt: source $($tilts[0]), target $($tilts[1])"
        $far = (Read-Events 'apart').Count
        $null = Invoke-In $b $land
        Start-Sleep -Seconds 3
        $gap = Get-Gap
        Check 'farLeft' ($gap -gt 1000 -and (Read-Events 'apart').Count -eq $far + 1) "$gap units apart: reported once, not moved"

        $null = Invoke-In $a $land; $null = Invoke-In $b $water
        Start-Sleep -Seconds 4
        Check 'targetSwims' ((Eval-In $b $spyro) -match 'swimming=1') 'the target is in the water before the sync'
        # The control: the movement mode only copied, as before spyroplace let him land.
        $null = Eval-In $b "(function() require('lib.spyroplace').landing = false return 'off' end)()"
        Sync-ByPad 'control'
        Check 'controlFalls' ("$t" -match 'mode=1 jumping=1') "without the landing he stands there falling: $t"
        # A sync of that stuck Spyro frees him.
        $null = Eval-In $b "(function() require('lib.spyroplace').landing = true return 'on' end)()"
        Sync-ByPad 'freed'
        Check 'freed' ("$t" -match 'mode=1 jumping=0 swimming=0') "the next sync ends the fall: $t"
        $null = Invoke-In $b $water
        Start-Sleep -Seconds 4
        Sync-ByPad 'outOfWater'
        Check 'outOfWater' ("$t" -match 'mode=1 jumping=0 swimming=0') "the target stands on land: $t"
        $null = Invoke-In $a $water; $null = Invoke-In $b $land
        Start-Sleep -Seconds 4
        Sync-ByPad 'intoWater'
        Check 'intoWater' ("$s" -match 'mode=5 .*swimming=1' -and "$t" -match 'mode=5 jumping=0 swimming=1') "the target swims as the source does: $t against $s"

    }
    if ($Level -eq 'LS302') {
        $skate = "(function() local s = require('lib.spyroplace').read(pawn, pc, cmc, {x=0,y=0,z=0}) return string.format('mode=%d/%d skating=%s', s.mode, s.custom, tostring(s.skating)) end)()"
        $lizards = "(function() local n = 0 for _, c in ipairs(FindAllOf('Character') or {}) do if c:IsValid() and c:GetClass():GetFName():ToString():find('ScarletLizard') and not c:IsDead() then n = n + 1 end end return 'lizards=' .. n end)()"
        $board = "(function() for _, v in ipairs(FindAllOf('BP_SkateboardTriggerVolume_C') or {}) do if v:IsValid() and not v:GetFName():ToString():find('^Default__') then pawn:K2_SetActorLocation(v:K2_GetActorLocation(), false, {}, true) v:ForceEnterTrigger(pawn) return 'on' end end return 'no volume' end)()"
        function Sync-ByKey([int] $presses = 1) {
            $n = (Read-Events 'import-done').Count
            for ($i = 0; $i -lt $presses; $i++) { $null = Invoke-In $a "key $key" 20 }
            Wait-Import $n
            Start-Sleep -Seconds 2
        }
        Say "board: $(Eval-In $a $board)"
        Start-Sleep -Seconds 3
        $lizardsBefore = Eval-In $b $lizards
        Say "skate: source $(Eval-In $a $skate) $(Eval-In $a $lizards) | target $(Eval-In $b $skate) $lizardsBefore"
        Check 'sourceSkates' ((Eval-In $a $skate) -match 'mode=6/4 skating=1') 'the source is on the board'
        $challenge = "$lizardsBefore" -match 'lizards=[1-9]' # only once Hunter's challenge has been started by hand
        Sync-ByKey
        $on = Eval-In $b $skate
        Check 'skateOn' ("$on" -match 'mode=6/4 skating=1') "the target skates, by the game's own ability: $on"
        Check 'skateNoReload' ((Read-Events 'import-start')[-1] -match 'reload=false') ((Read-Events 'import-start')[-1] -replace '^.*\t', '')
        $lizardsAfter, $lizardsSource = (Eval-In $b $lizards), (Eval-In $a $lizards)
        if (-not $challenge) { Say 'no challenge running: its lizards are not checked' }
        else { Check 'lizardsStay' ("$lizardsAfter" -match 'lizards=[1-9]' -and "$lizardsAfter" -eq "$lizardsSource") "target $lizardsAfter, source $lizardsSource" }
        $n = (Read-Events 'export').Count
        Sync-ByKey 4
        $file = { param($line) ($line -split "`t")[5] }
        Check 'newestPress' ((Read-Events 'export').Count -eq $n + 4 -and (& $file (Read-Events 'import-done')[-1]) -eq (& $file (Read-Events 'export')[-1])) 'after four presses the last import is of the last one'
        $null = Eval-In $a "(function() pawn:OnSetSkateboardState(FName('None')) return 1 end)()"
        Start-Sleep -Seconds 2
        Sync-ByKey
        $s, $t = (Eval-In $a $skate), (Eval-In $b $skate)
        Check 'skateOff' ("$s" -match 'skating=0' -and "$t" -eq "$s") "the target is off the board: $t against $s"
    }
    foreach ($d in $a, $b) { $null = Invoke-In $d 'mirror off' 10 }
    Get-Content $events | ForEach-Object { Say "  event: $($_.Substring(0, [Math]::Min(400, $_.Length)))" }
    foreach ($d in $a, $b) {
        $logPath = Join-Path $d 'Falcon\Binaries\Win64\ue4ss\UE4SS.log'
        if (Test-Path $logPath) {
            $name = Split-Path $d -Leaf
            Copy-Item $logPath (Join-Path $outDir "UE4SS_$name.log")
            Select-String -Path $logPath -Pattern 'sync:|error:' | Select-Object -Last 40 | ForEach-Object { Say "  [$name] $($_.Line)" }
        }
    }
    Say "output in $outDir"
} finally {
    $env:SPYRO_GAME_DIR = $saved
    if (-not $KeepOpen) {
        Stop-Copies $started
    }
}
if ($bad) { exit 1 }
exit 0
