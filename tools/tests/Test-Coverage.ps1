<#
.SYNOPSIS
    Self-test for tools\Get-Coverage.ps1 on a small made-up fixture: content tree, route seed, two tours,
    a replay take, an animtest, findings docs, a fix module. Exits 1 on any failure.

.EXAMPLE
    powershell -NoProfile -File tools\tests\Test-Coverage.ps1
#>
$ErrorActionPreference = 'Stop'
$script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Get-Coverage.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ("coverage_test_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$utf8 = New-Object Text.UTF8Encoding($false)
function Put([string] $rel, [string] $text = '') {
    $p = Join-Path $root $rel
    $d = Split-Path -Parent $p
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
    [IO.File]::WriteAllText($p, $text, $utf8)
}

# ---- content: three levels, a handful of classes (asset names that do and do not carry the id)
foreach ($l in 'LS101_ArtisansHome', 'LS105_Sunnyflight', 'LS306_SheilasAlp') { Put "content\chunk1\Plugins\Levels\$l\x.umap" }
Put 'content\chunk1\Plugins\Characters\Enemy\CES1009_Goon\Blueprints\BP_CES1009_Goon.uasset'
Put 'content\chunk1\Plugins\Characters\Enemy\CES1015_Ram\Blueprints\BP_CES1015_Ram.uasset'
Put 'content\chunk1\Plugins\Characters\Enemy\CES1060_Cupid\Blueprints\BP_CES1060_Cupid.uasset'
Put 'content\chunk1\Plugins\Characters\Npc\CNS1154_SaveFairy\Content\Blueprints\SaveFairy.uasset'
Put 'content\chunk1\Plugins\Characters\Fodder\CFS1166_Sheep\BP_CFS1166_Sheep.uasset'
Put 'content\chunk1\Plugins\Characters\Boss\CBS1000_NameHere\x.uasset'
Put 'content\chunk1\Plugins\Characters\Boss\CBS1000_Toasty\BP_CBS1000_Toasty.uasset'
Put 'content\chunk1\Plugins\Characters\Player\CPS3339_Sheila\Content\Blueprints\BP_Sheila_SP3NPC_LS306.uasset'

# ---- route seed (with a BOM, as the real one has)
Put 'routes.txt' ([string][char]0xFEFF + @"
# level|x|y|z|yaw|ctrlPitch|ctrlYaw|originX|originY|script|note
LS101|0|0|0|0|0|0|0|0|walk|BP_CES1009_Goon_C
LS101|0|0|0|0|0|0|0|0|charge|SaveFairy_C
LS101|0|0|0|0|0|0|0|0|walk|BP_CFS1166_Sheep_C
LS306|0|0|0|0|0|0|0|0|enterPlay|BP_Sheila_SP3NPC_LS306_C
"@)

# ---- tours. The first flags the Goon and the fairy; the second re-measures the Goon without flagging it.
$hdr = "cap,pass,level,stop,script,note,t,tActual,x,y,z,yaw,speed,mode,camYaw,camPitch,camDist,camHeight`n"
function Row($cap, $script, $note) { "$cap,1,LS101,1,$script,$note,0,0,0,0,0,0,0,1,0,0,0,0`n" }
Put 'build\tour\20260101_000000\autotest.csv' ($hdr +
    (Row 30 walk BP_CES1009_Goon_C) + (Row 160 walk BP_CES1009_Goon_C) +
    (Row 30 charge SaveFairy_C) + (Row 160 charge SaveFairy_C) +
    (Row 30 glide 'Spyro glide') + (Row 160 glide 'Spyro glide') +
    (Row 30 hop 'Spyro hop') + (Row 60 hop 'Spyro hop') + $hdr)
Put 'build\tour\20260101_000000\compare-autotest.txt' @"
Cross-checked -- two or more framerates above the baseline agree:

Level Stop Script    Note                Caps   BaseMove Floor  Least  Worst Spread
----- ---- ------    ----                ----   -------- -----  -----  ----- ------
LS101    1 walk      BP_CES1009_Goon_C   60/160    232.6  33.3 1087.5 1220.2  489.7
LS101    2 charge    SaveFairy_C         60/160    493     0    858  898.4     91


Floor only -- one framerate above the baseline:
LS101    9 walk      BP_CFS1166_Sheep_C  60      5038.6     0 879.4 879.4      0
"@
Put 'build\tour\20260102_000000\autotest.csv' ($hdr + (Row 30 walk BP_CES1009_Goon_C) + (Row 320 walk BP_CES1009_Goon_C))
Put 'build\tour\20260102_000000\compare-autotest.txt' "FINDINGS: 0`n"

# ---- a replay take: recorded at 30 (with a charge), replayed uncapped; the ram is traced in both
$traceHdr = "t,dt,x,y,z,yaw,vx,vy,vz,speed,mode,custom_mode,charging,pressed_jump,montage`n"
$trace = $traceHdr
for ($i = 0; $i -lt 10; $i++) { $c = if ($i -eq 5) { 'true' } else { 'false' }; $trace += "$($i/30),0.03333,0,0,0,0,0,0,0,50.0,1,0,$c,false,`n" }
Put 'probe\replay_takes.txt' "LS101 LS101_20260103_120000`n"
Put 'probe\replay_LS101_20260103_120000_inputs.csv' "t`n"
Put 'probe\replay_LS101_20260103_120000_ref.csv' $trace
Put 'probe\replay_LS101_20260103_120000_run0_20260103_121000.csv' $trace
$actors = "# actor,BP_CES1015_Ram2,BP_CES1015_Ram_C`nt,name,x,y,z,vx,vy,vz,mode`n0,BP_CES1015_Ram2,0,0,0,0,0,0,1`n"
Put 'probe\replay_LS101_20260103_120000_ref_actors.csv' $actors
Put 'probe\replay_LS101_20260103_120000_run0_20260103_121000_actors.csv' $actors

# ---- animtest: Toasty at 30 and 320 in a test room (class-wide only)
Put 'probe\animtest_20260104_000000.csv' ("cap,level,class,actor,montage`n" +
    "30,LS213,BP_CBS1000_Toasty_C,a,m`n320,LS213,BP_CBS1000_Toasty_C,a,m`n")

# ---- findings docs, their status table, a fix module
Put 'docs\findings\thief.md' "# Goon`nLS101: ``BP_CES1009_Goon_C`` runs off at 160; measured, not worth fixing.`n"
Put 'docs\findings\jump-glide.md' "# Jumps`nMeasured in Artisans Home.`n"
Put 'docs\findings\cupid.md' "# Cupid`nCES1060 in LS126.`n"
Put 'CLAUDE.md' @"
| Doc | Topic | Status |
|---|---|---|
| ``docs/findings/thief.md`` | thief | measured, not worth fixing |
| ``docs/findings/jump-glide.md`` | jumps | fixed, verified |
| ``docs/findings/cupid.md`` | cupid | open |
"@
Put 'fixes\npcwalk.lua' "local CLASSES = { '/Game/BP_CES1015_Ram_C' }`n"

# ---- run
$failures = 0
function Check([string] $what, $actual, $expected) {
    if ("$actual" -ne "$expected") { Write-Host "FAIL $what`: got '$actual', expected '$expected'" -ForegroundColor Red; $script:failures++ }
    else { Write-Host "ok   $what = $expected" }
}
try {
    $common = @{ BuildDir = (Join-Path $root 'build'); ProbeDir = (Join-Path $root 'probe'); ContentDir = (Join-Path $root 'content')
                 RoutesFile = (Join-Path $root 'routes.txt'); DocsDir = (Join-Path $root 'docs\findings')
                 StatusTable = (Join-Path $root 'CLAUDE.md'); FixesDir = (Join-Path $root 'fixes') }
    $m = & $script @common -Out (Join-Path $root 'out\coverage.md') -PassThru -Quiet
    $E = $m.Entities
    function St([string] $k) { if ($E.ContainsKey($k)) { return $E[$k].Status } else { return '(missing)' } }

    Check 'levels read' $m.Inputs['levels'] 3
    Check 'Goon: newest tour unflagged, doc says not worth fixing' (St 'LS101|enemy|CES1009') 'explained'
    Check 'SaveFairy (asset name without id): flagged by the only tour' (St 'LS101|npc|CNS1154') 'open'
    Check 'Sheep: route stop, never measured' (St 'LS101|fodder|CFS1166') 'never'
    Check 'Sheep has a route stop' $E['LS101|fodder|CFS1166'].HasRoute 'True'
    Check 'Ram: traced at 30 and uncapped, named by a fix module' (St 'LS101|enemy|CES1015') 'fixed'
    Check 'Spyro glide: 30+160, jump-glide doc names the level by name' (St 'LS101|spyro|glide') 'fixed'
    Check 'Spyro flame: never' (St 'LS101|spyro|flame') 'never'
    Check 'Spyro charge: take recorded at 30, run uncapped' (St 'LS101|spyro|charge') 'measured'
    Check 'Spyro walk: take recorded at 30, run uncapped; walked at the Goon' (St 'LS101|spyro|walk') 'measured'
    Check 'Spyro hop: 30 and 60 only, but jump-glide doc' (St 'LS101|spyro|hop') 'fixed'
    Check 'flight level expects fly only' (@($E.Values | Where-Object { $_.Level -eq 'LS105' } | ForEach-Object { $_.Key }) -join ',') 'fly'
    Check 'flight level never' (St 'LS105|spyro|fly') 'never'
    Check 'play-as level: no Spyro abilities' @($E.Values | Where-Object { $_.Level -eq 'LS306' -and $_.Kind -eq 'spyro' }).Count 0
    Check 'play-as level: one Sheila (route note + table)' @($E.Values | Where-Object { $_.Level -eq 'LS306' -and $_.Kind -eq 'playable' }).Count 1
    Check 'no Spyro "enterPlay" ability' @($E.Values | Where-Object { $_.Kind -eq 'spyro' -and $_.Key -eq 'enterPlay' }).Count 0
    $toasty = $m.Classes | Where-Object { $_.Id -eq 'CBS1000' }
    Check 'Toasty: animtest makes the class measured' $toasty.Status 'measured'
    Check 'Toasty: name from the real folder, not the template' $toasty.Name 'Toasty'
    Check 'Toasty: not in the level matrix' @($E.Values | Where-Object { $_.Key -eq 'CBS1000' }).Count 0
    $cupid = $m.Classes | Where-Object { $_.Id -eq 'CES1060' }
    Check 'Cupid: only a doc mention, so class-wide measured' $cupid.Status 'measured'
    Check 'Cupid: never seen in a level' $cupid.Levels.Count 0
    Check 'take caps' $m.Takes[0].Caps '30,uncapped'
    $report = [IO.File]::ReadAllText((Join-Path $root 'out\coverage.md'))
    Check 'report has the matrix row' ($report -match '\| LS101 \| Artisans Home \|') 'True'
    Check 'report suggests the tour for LS101' ($report -match 'Tour-Unattended\.ps1 -Caps 30,30,320 -Levels [^\r\n]*LS101') 'True'

    # Everything missing: no throw, everything never.
    $empty = Join-Path $root 'nothing'
    $m2 = & $script -BuildDir $empty -ProbeDir $empty -ContentDir $empty -RoutesFile (Join-Path $empty 'r.txt') -DocsDir $empty `
        -StatusTable (Join-Path $empty 'c.md') -FixesDir $empty -Out (Join-Path $root 'out\empty.md') -PassThru -Quiet
    Check 'no inputs: fixed level list' $m2.Inputs['levels'] 101
    Check 'no inputs: nothing covered' (@($m2.Entities.Values | Where-Object { $_.Status -ne 'never' }).Count) 0
} finally {
    Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
}
if ($failures) { Write-Host "$failures failure(s)" -ForegroundColor Red; exit 1 }
Write-Host 'all passed'
exit 0
