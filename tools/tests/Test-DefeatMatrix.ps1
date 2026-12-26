<#
.SYNOPSIS
    Self-test for tools\Get-DefeatMatrix.ps1 on a small made-up fixture. Exits 1 on any failure.
.EXAMPLE
    powershell -NoProfile -File tools\tests\Test-DefeatMatrix.ps1
#>
$ErrorActionPreference = 'Stop'
$script = Join-Path (Split-Path -Parent $PSScriptRoot) 'Get-DefeatMatrix.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ("defeat_test_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$utf8 = New-Object Text.UTF8Encoding($false)
function Put([string] $rel, [string] $text = '') {
    $p = Join-Path $root $rel
    $d = Split-Path -Parent $p
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
    [IO.File]::WriteAllText($p, $text, $utf8)
}

foreach ($l in 'LS102_StoneHill', 'LS124_MetalHead', 'LS206_SunnyBeach', 'LS306_SheilasAlp', 'LS313_SpookySwamp', 'LS317_SpikesArena') { Put "content\chunk1\Plugins\Levels\$l\Content\Maps\x.umap" }
Put 'content\chunk1\Plugins\Characters\Enemy\CES1015_Ram\Blueprints\BP_CES1015_Ram.uasset'
Put 'content\chunk1\Plugins\Characters\Enemy\CES1016_Shepherd\Blueprints\BP_CES1016_Shepherd.uasset'
Put 'content\chunk1\Plugins\Characters\Enemy\CES1017_Bomber\Blueprints\BP_CES1017_Bomber.uasset'
Put 'content\chunk1\Plugins\Characters\Enemy\CES3010_Hopper\Blueprints\BP_CES3010_Hopper.uasset'
Put 'content\chunk1\Plugins\Characters\Enemy\CES1018_Knight\Blueprints\BP_CES1018_Knight.uasset'
Put 'content\chunk1\Plugins\Characters\Fodder\CFS1166_Sheep\BP_CFS1166_Sheep.uasset'
Put 'content\chunk1\Plugins\Characters\Boss\CBS1003_Metalhead\BP_CBS1003_Metalhead.uasset'
Put 'content\chunk1\Plugins\Characters\Boss\CBS1003_Metalhead\BP_CBS1003_TeslaCoil.uasset'
Put 'content\chunk1\Plugins\Characters\Boss\CBS3004_SleepyHead\BP_CBS3004_SleepyHead.uasset'
Put 'content\chunk1\Plugins\Characters\Boss\CBS3005_Spike\BP_CBS3005_Spike.uasset'

$lv = Join-Path $root 'content\chunk1\Plugins\Levels'
Put 'placements.tsv' (@(
    "$lv\LS102_StoneHill\Content\Maps\LS102_Enemy.umap`tplaced`tBP_CES1015_Ram_C`tBP_CES1015_Ram1"
    "$lv\LS102_StoneHill\Content\Maps\LS102_Enemy.umap`tplaced`tBP_CES1015_Ram_C`tBP_CES1015_Ram2"
    "$lv\LS102_StoneHill\Content\Maps\LS102_Enemy.umap`tplaced`tBP_CES1016_Shepherd_C`tShep"
    "$lv\LS102_StoneHill\Content\Maps\LS102_Enemy.umap`tplaced`tBP_CES1017_Bomber_C`tBomb"
    "$lv\LS102_StoneHill\Content\Maps\LS102_Enemy.umap`tplaced`tBP_CES1018_Knight_C`tKnight"
    "$lv\LS102_StoneHill\Content\Maps\LS102_Enemy.umap`timported`tBP_CFS1166_Sheep_C`t/CFS1166_Sheep/BP_CFS1166_Sheep"
    "$lv\LS124_MetalHead\Content\Maps\LS124_Enemy.umap`tplaced`tBP_CBS1003_Metalhead_C`tMH"
    "$lv\LS124_MetalHead\Content\Maps\LS124_Enemy.umap`tplaced`tBP_CBS1003_TeslaCoil_C`tCoil"
    "$lv\LS206_SunnyBeach\Content\Maps\LS206_Design.umap`tplaced`tBP_Orb_Turtle_Controller_C`tTurtles"
    "$lv\LS306_SheilasAlp\Content\Maps\LS306_Enemy.umap`tplaced`tBP_CES3010_Hopper_C`tHop"
    "$lv\LS313_SpookySwamp\Content\Maps\LS313_Enemy.umap`tplaced`tBP_CBS3004_SleepyHead_C`tSleepy"
    "$lv\LS317_SpikesArena\Content\Maps\LS317_Enemy.umap`tplaced`tBP_CBS3005_Spike_C`tSpike"
) -join "`r`n")

Put 'routes.txt' ([string][char]0xFEFF + @"
# level|x|y|z|yaw|ctrlPitch|ctrlYaw|originX|originY|script|note
LS102|0|0|0|0|0|0|0|0|flame|BP_CES1015_Ram_C
LS102|0|0|0|0|0|0|0|0|charge|BP_CES1016_Shepherd_C
LS102|0|0|0|0|0|0|0|0|flame|BP_CES1017_Bomber_C
LS102|0|0|0|0|0|0|0|0|walk|BP_CFS1166_Sheep_C
LS124|0|0|0|0|0|0|0|0|charge|BP_CBS1003_TeslaCoil_C
"@)

# The shepherd is a corpse from the start at 30 (no defeat) and dies at 160; the bomber explodes (not a defeat); the tesla
# coil is a boss helper, not the boss.
$hdr = "cap,pass,level,stop,script,note,t,who,class,montage,montagePos,section,rate,rootMotion,state,stateTime,x,y,z,yaw,speed,mode`n"
function A($cap, $pass, $level, $stop, $script, $who, $class, $state) { "$cap,$pass,$level,$stop,$script,$class,0.0,$who,$class,,0,,0,false,$state,0,0,0,0,0,0,1`n" }
Put 'build\tour\20260101_000000\autotest_anims.csv' ($hdr +
    (A 30 1 LS102 1 flame player BP_CPS1999_Playable_C '') +
    (A 30 1 LS102 1 flame target BP_CES1015_Ram_C Idle) + (A 30 1 LS102 1 flame target BP_CES1015_Ram_C Death) +
    (A 320 2 LS102 1 flame target BP_CES1015_Ram_C Attack) + (A 320 2 LS102 1 flame target BP_CES1015_Ram_C LaunchToDeath) +
    (A 30 1 LS102 2 charge target BP_CES1016_Shepherd_C Death) + (A 30 1 LS102 2 charge target BP_CES1016_Shepherd_C Death) +
    (A 160 3 LS102 2 charge target BP_CES1016_Shepherd_C Idle) + (A 160 3 LS102 2 charge target BP_CES1016_Shepherd_C Death_GemDrop) +
    (A 30 1 LS102 3 charge target BP_CES1017_Bomber_C Idle) + (A 30 1 LS102 3 charge target BP_CES1017_Bomber_C Explode) +
    (A 30 1 LS124 4 charge target BP_CBS1003_TeslaCoil_C Idle) + (A 30 1 LS124 4 charge target BP_CBS1003_TeslaCoil_C Death))

$probe = Join-Path $root 'probe'
$actorsHead = "# actor,Hop,BP_CES3010_Hopper_C,alive`n# deaths,on`nt,name,x,y,z,vx,vy,vz,mode,yaw`n"
Put 'probe\replay_LS306_20260101_000000_ref_actors.csv' ($actorsHead + "0.0,Hop,0,0,0,0,0,0,1,0`n" +
    "# death,1.00000,Hop,BP_CES3010_Hopper_C,0,0,0,150.0,BP_CPS3339_Sheila_C,false,,Death,0.03333`n")
Put 'probe\replay_LS306_20260101_000000_run320_20260101_010000_actors.csv' ($actorsHead +
    "# death,1.00000,Hop,BP_CES3010_Hopper_C,0,0,0,5000.0,BP_CPS3339_Sheila_C,false,,Death,0.00313`n")
Put 'probe\replay_LS102_20260101_000000_ref_actors.csv' ("# actor,Shep,BP_CES1016_Shepherd_C,alive`n# deaths,on`nt,name,x,y,z,vx,vy,vz,mode,yaw`n" +
    "# death,1.00000,Shep,BP_CES1016_Shepherd_C,0,0,0,10.0,BP_CPS1999_Playable_C,true,,Death,0.03333`n")

# A trace from before the death log (no "# deaths,on") is read as nothing, whatever follows its header.
Put 'probe\replay_LS102_20260101_000000_run30_20260101_020000_actors.csv' ("# actor,Bomb,BP_CES1017_Bomber_C,alive`nt,name,x,y,z,vx,vy,vz,mode,yaw`n" +
    "# death,1.00000,Bomb,BP_CES1017_Bomber_C,0,0,0,10.0,BP_CPS1999_Playable_C,true,,Death,0.03333`n")

Put 'defeats-manual.json' '{ "entries": [ { "level": "LS206", "minigame": "Turtle soup I", "cap": 30, "take": "LS206_x" },
                                           { "level": "LS206", "minigame": "Turtle soup I", "cap": 0, "take": "LS206_x run0" } ] }'

# Mirror play: at 30 Spike and a flight level are won and an egg no row names; the copy at 320 has only what both started with.
function Egg([string] $name, [int] $got) { "EInventoryType::EIT_S3Egg`0" + "1234collected`0" + "1234BoolProperty`0" + "12345678$([char]$got)`0" + "paramName`0" + "1234StrProperty`0" + "1234567890123$name`0" }
function Reward([int] $got) { "EInventoryType::EIT_S2FlightReward`0" + "1234collected`0" + "1234BoolProperty`0" + "12345678$([char]$got)`0" }
$started = '/LS313_SpookySwamp/Maps/' + (Egg 'Herbi' 1)
Put 'build\mirror\20260102_000000\session.json' '{ "capA": 30, "capB": 320 }'
Put 'build\mirror\20260102_000000\start.sav' $started
Put 'build\mirror\20260102_000000\A_end.sav' ($started + '/LS317_SpikesArena/Maps/' + (Egg 'Monique' 1) + (Egg 'Nobody' 1) + (Egg 'Loser' 0) +
    '/LS325_HoneySpeedway/Maps/' + ((Reward 1) * 5) + '/LS334_HarborSpeedway/Maps/' + ((Reward 1) * 4) + (Reward 0))
Put 'build\mirror\20260102_000000\B_end.sav' $started

# Random AI: the ram wanders, the shepherd has idle variants and a route draw (the stronger wins).
Put 'weakness.lua' "return {`n    [`"BP_CES1015_Ram_C`"] = `"flame`",`n    [`"BP_CES1017_Bomber_C`"] = `"charge`",`n    [`"BP_CES1018_Knight_C`"] = `"powerup`",`n    [`"BP_CFS1166_Sheep_C`"] = `"flame`",`n}`n"
Put 'random-ai.txt' "# class|kind`nBP_CES1015_Ram_C|wander`nBP_CES1016_Shepherd_C|idle`nBP_CES1016_Shepherd_C|moves`nBP_Base_Fodder_C|wander`n"

$out = Join-Path $root 'out\defeats.md'
$m = & $script -BuildDir (Join-Path $root 'build') -ProbeDir $probe -ContentDir (Join-Path $root 'content') `
    -Placements (Join-Path $root 'placements.tsv') -RoutesFile (Join-Path $root 'routes.txt') `
    -ManualFile (Join-Path $root 'defeats-manual.json') -RandomAiFile (Join-Path $root 'random-ai.txt') -WeaknessFile (Join-Path $root 'weakness.lua') -Out $out -PassThru -Quiet

$fail = 0
function Check([bool] $ok, [string] $what) { if ($ok) { Write-Host "ok   $what" } else { Write-Host "FAIL $what"; $script:fail++ } }
function Row([string] $k) { return $m.Rows[$k] }

$ram = Row 'LS102|enemy|CES1015'
Check ($ram -and $ram.Placed -eq 2) 'placed actors are counted per class'
Check ($ram.Status -eq 'both') 'alive -> Death at 30 and alive -> LaunchToDeath at 320: defeated at both caps'
$shep = Row 'LS102|enemy|CES1016'
Check ($shep.AtHigh.Count -eq 1 -and $shep.AtHigh[0] -like '*stop 2*') 'Death_* after a living state at 160 counts as high'
Check ($shep.At30.Count -eq 1 -and $shep.At30[0] -like 'take LS102_*recording') 'a corpse from the stop start is not a defeat; the recording death at dt 1/30 is'
Check ((Row 'LS102|enemy|CES1017').Status -eq 'none') 'Explode is not a defeat, nor a death line in a trace without the death log'
Check ((Row 'LS102|fodder|CFS1166').Spawned -and (Row 'LS102|fodder|CFS1166').How -eq 'kill run (hunt)') 'an imported class is a spawned row; fodder without an attack stop is for the kill run''s hunt'
Check ((Row "LS102|enemy|CES1017").How -eq "kill run" -and $shep.How -eq "") "a gap with an attack stop on the route is for a kill run; no gap, no method"
Check ((Row 'LS102|enemy|CES1018').How -eq 'hand take (powerup)' -and (Row 'LS102|enemy|CES1018').Weakness -eq 'powerup') 'an enemy only a power-up kills is a hand take'
Check ((Row 'LS102|enemy|CES1017').Weakness -eq 'charge') 'the weakness column comes from weakness.lua'
$mh = Row 'LS124|boss|CBS1003'
Check ($mh.Status -eq 'none' -and $mh.How -eq 'hand take (boss)') "a boss helper's death is not the boss's"
$handMd = Get-Content (Join-Path (Split-Path $out) 'hand-takes.md') -Raw
Check ($handMd -match '\| LS102 \| Stone Hill \| enemy \| CES1018_Knight \| powerup \| powerup \| 30 and high \|' -and $handMd -match 'CBS1003_Metalhead \|  \| boss' -and $handMd -notmatch 'CES1017') 'hand-takes.md lists the bosses and power-up enemies, not the kill runs'
$hop = Row 'LS306|enemy|CES3010'
Check ($hop.Who -eq 'Sheila') "a sub-character level's enemies are fought by its character"
Check ($hop.Status -eq '30 only') 'a replay death beyond DefeatRadius does not count'
$soup = Row 'LS206|minigame|Turtle soup I'
Check ($soup.Status -eq 'both' -and $soup.Evidence -eq 'BP_Orb_Turtle_Controller_C') 'manual entries finish a minigame; its game class is the evidence'
Check ((Row 'LS206|minigame|Turtle boxes').Evidence -eq 'list (class not found)') 'a minigame whose class is missing stays, marked'
Check ((Row 'LS206|minigame|Turtle soup II').How -eq 'minigame take') 'an unfinished minigame needs a minigame take'
Check ((Row 'LS317|boss|CBS3005').Status -eq '30 only') 'an egg won between the two saves of a mirror game defeats its boss, at that game''s cap'
Check ((Row 'LS313|boss|CBS3004').Status -eq 'none') 'an egg the session started with proves nothing'
Check ((Row 'LS325|minigame|Time attack').Status -eq '30 only' -and (Row 'LS334|minigame|Time attack').Status -eq 'none') 'a flight level counts with all five rewards, not four'
Check ((Get-Content $out -Raw) -match 'no row names .*: LS317 Nobody\r?\n') 'an egg without a row is listed, one not collected is not'
Check ($m.Summary -match '^enemies defeated at both caps: 2/5; bosses defeated at both caps: 0/3;') "summary line ($($m.Summary))"
Check ($ram.RandomAi -eq 'wander' -and $shep.RandomAi -eq 'moves' -and (Row 'LS102|enemy|CES1017').RandomAi -eq '') 'random AI per class, the strongest kind wins'
Check ((Row 'LS102|fodder|CFS1166').RandomAi -eq 'wander') 'every fodder class wanders'
$json = Get-Content ([IO.Path]::ChangeExtension($out, '.json')) -Raw | ConvertFrom-Json
Check ($json.counts.enemy.both -eq 2 -and $json.summary -eq $m.Summary) 'the json has the counts and the summary'
Check ((Get-Content $out -Raw) -match '\| LS102 \| Stone Hill \| CES1015_Ram \| Spyro \| placed 2, route \| wander \| flame \|') 'the report has the matrix row'

Remove-Item -Recurse -Force $root
if ($fail) { Write-Host "$fail failure(s)"; exit 1 }
Write-Host 'all passed'
