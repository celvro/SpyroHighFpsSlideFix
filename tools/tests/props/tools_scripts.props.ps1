# Whole scripts run on made-up files: each case runs a copy of tools\ in a temp repo, with a break patched in.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Harness.ps1"

$root = Join-Path ([IO.Path]::GetTempPath()) "toolsscripts_$PID"
$probeDir = Join-Path $root 'game\Falcon\Binaries\Win64\ue4ss\Mods\SpyroFpsProbe'
$null = New-Item -ItemType Directory -Force (Join-Path $root 'tools'), $probeDir, (Join-Path $root 'data')
Copy-Item (Join-Path $Repo 'tools\*.ps1') (Join-Path $root 'tools')
$env:SPYRO_GAME_DIR = Join-Path $root 'game'; $env:SPYRO_INSTALL_DIR = $env:SPYRO_GAME_DIR
$env:SPYRO_MAIN_REPO = $root; $env:SPYRO_GAMETEST_DIR = Join-Path $root 'gametest'
$data = Join-Path $root 'data'

# Stands in for the harness's function extraction: writes the patched script and hands the check its path in $tool.
function Get-FunctionSource([string] $Script, [string[]] $Functions, $Patch) {
    $text = [IO.File]::ReadAllText((Join-Path $Repo $Script)).Replace("`r`n", "`n")
    if ($Patch) {
        $at = $text.IndexOf($Patch.Old, [StringComparison]::Ordinal)
        if ($at -lt 0 -or $text.IndexOf($Patch.Old, $at + 1, [StringComparison]::Ordinal) -ge 0) { throw "PATCH: not there once in ${Script}: $($Patch.Old)" }
        $text = $text.Remove($at, $Patch.Old.Length).Insert($at, $Patch.New)
    }
    $to = Join-Path $root $Script
    [IO.File]::WriteAllText($to, $text, [Text.UTF8Encoding]::new($true))
    "`$tool = '$to'"
}
function Test-Categories($csv, $want, [string] $key = 'Stop') {
    $got = @{}; foreach ($r in Import-Csv $csv) { $got[$r.$key] = $r.Category }
    foreach ($k in $want.Keys) { if ($got["$k"] -ne $want[$k]) { throw "stop $k is '$($got["$k"])', want '$($want[$k])'" } }
}
$passes = [ordered]@{ 1 = 30; 2 = 30; 3 = 60; 4 = 160 }

# Stops by number; each gives how far every pass (30, 30 again, 60, 160) ends from the first one.
Property 'a stop is a finding only when every fast pass agrees, past the stop''s own noise' -Script 'tools\Compare-Autotest.ps1' -Cases 3 `
    -Gen { param($r) @{ d = $r.Next(150, 900); walk = $r.Next(150, 300) } } -Check {
        param($c)
        $d = $c.d
        $stops = [ordered]@{
            1 = @{ to = 0, 0, $d, ($d + 9); want = 'crossed' }
            2 = @{ to = 0, 0, $d, (-$d); want = 'wandered' }
            3 = @{ to = 0, ($d / 2), $d, $d; want = 'quiet' }
            4 = @{ to = 0, 0, $d, $d; base = 0; want = 'still' }
            5 = @{ to = 0, 0, 35, 36; base = 40; want = 'crossed' }
            6 = @{ to = 0, 0, 16, 16; want = 'granular' }
            7 = @{ to = 0, 0, $d, $d; hits = 1, 1, 2, 2; want = 'fought' }
            8 = @{ to = 0, 0, 3000, $d; lost = 3; want = 'single' }
            9 = @{ to = 0, $null, $d, $d; want = 'unmeasured' }
            10 = @{ to = 0, 0, $d, $null; want = 'single' }
        }
        $rows = @('cap,pass,level,stop,script,note,t,x,y,z,speed,camDist,camYaw,camPitch'); $anims = @('cap,pass,stop,script,who,montage,montagePos')
        foreach ($p in $passes.Keys) { foreach ($n in $stops.Keys) {
            $s = $stops[[object] $n]; $off = $s.to[$p - 1]
            if ($null -eq $off) { continue }
            $base = if ($null -ne $s.base) { $s.base } else { $c.walk }
            foreach ($i in 0..4) {
                $cam = if ($s.lost -eq $p -and $i -eq 0) { 200000 } else { 150 }
                $rows += "$($passes[[object] $p]),$p,LS101,$n,walk,Ram,$($i / 10),$($i / 4 * ($base + $off)),0,0,268,$cam,0,0"
                $hits = if ($s.hits) { $s.hits[$p - 1] } else { 0 }
                $pos = if ($hits -eq 2 -and $i -ge 3) { $i - 3 } else { $i }
                $anims += "$($passes[[object] $p]),$p,$n,walk,player,$(if ($hits) { 'Damage_Flatten' } else { 'Run' }),$pos"
            }
        } }
        [IO.File]::WriteAllLines("$data\autotest.csv", [string[]]$rows); [IO.File]::WriteAllLines("$data\autotest_anims.csv", [string[]]$anims)
        & $tool -Path "$data\autotest.csv" -OutCsv "$data\out.csv" *> $null
        $want = @{}; foreach ($n in $stops.Keys) { $want["$n"] = $stops[[object] $n].want }
        Test-Categories "$data\out.csv" $want
    } -Breaks @(
        @{ Old = '$passes = @($rows | Group-Object pass |'; New = '$passes = @($rows | Group-Object cap |' }
        @{ Old = '[double] $r.camDist -gt $PLACED_CAM'; New = '$false' }
        @{ Old = 'if ($isBaseCap.ContainsKey($r.pass) -or'; New = 'if ($r.pass -eq $basePass -or' }
        @{ Old = 'if ($row.Spread -gt ($AGREE * $row.Least)) { ''wandered'' }'; New = 'if ($false) { }' }
        @{ Old = '$MIN_BASE_MOVE = 10'; New = '$MIN_BASE_MOVE = 50' }
        @{ Old = '[math]::Max($Tolerance, 2 * $frameUnits)'; New = '$Tolerance' }
        @{ Old = 'elseif ($row.Fought) { ''fought'' }'; New = '' }
        @{ Old = ' -or [double] $a.montagePos -lt $lastPos[$id]'; New = '' })

Property 'a character is an animation finding only past what the same framerate does to itself' -Script 'tools\Compare-Anims.ps1' -Cases 3 `
    -Gen { param($r) @{ counter = $r.Next(10, 90); n = $r.Next(8, 20) } } -Check {
        param($c)
        $stops = [ordered]@{
            1 = @{ plays = { param($p, $i) if ($p -gt 2) { 'Roar' } else { 'Idle' } }; want = 'finding' }
            2 = @{ plays = { param($p, $i) if ($p -gt 1) { 'Roar' } else { 'Idle' } }; want = 'quiet' }
            3 = @{ plays = { param($p, $i) "AnimMontage_$(if ($p -gt 2) { $c.counter } else { 3 })" }; want = 'quiet' }
            4 = @{ plays = { param($p, $i) 'Idle' }; abandoned = 'Roar'; want = 'quiet' }
            5 = @{ plays = { param($p, $i) if ([Math]::Floor(($i + [int]($p -gt 2)) / 3) % 2) { 'Roar' } else { 'Idle' } }; want = 'quiet' }
            6 = @{ plays = { param($p, $i) if ($p -gt 2) { 'Roar' } else { 'Idle' } }; skip = 2; want = 'unmeasured' }
        }
        $rows = @('cap,pass,level,stop,script,t,who,class,montage,montagePos,state,x,y,z')
        foreach ($p in $passes.Keys) { foreach ($n in $stops.Keys) {
            $s = $stops[[object] $n]
            if ($s.skip -eq $p) { continue }
            foreach ($try in @(if ($s.abandoned -and $p -gt 2) { 'abandoned' }) + 'last') { foreach ($i in 0..$c.n) {
                $m = if ($try -eq 'last') { & $s.plays $p $i } else { $s.abandoned }
                $rows += "$($passes[[object] $p]),$p,LS101,$n,walk,$('{0:0.000}' -f ($i / 10)),target,Ram,$m,$($i / 10),Idle,0,0,0"
            } }
        } }
        [IO.File]::WriteAllLines("$data\anims.csv", [string[]]$rows)
        & $tool -Path "$data\anims.csv" -OutCsv "$data\out.csv" *> $null
        $want = @{}; foreach ($n in $stops.Keys) { $want["$n"] = $stops[[object] $n].want }
        Test-Categories "$data\out.csv" $want
    } -Breaks @(
        @{ Old = '$least -le $floor + 10'; New = '$least -le 10' }
        @{ Old = 'if ($name -match ''^AnimMontage_\d+$'') { return ''(dynamic)'' }'; New = '' }
        @{ Old = '$rows = @($byKey.Values)'; New = '' }
        @{ Old = '($before -and $before.montage -eq $r.montage) -or ($after -and $after.montage -eq $r.montage)'; New = '$false' }
        @{ Old = 'if (-not $measured) { ''unmeasured'' } elseif'; New = 'if' })

Property 'between two tours only a stop judged quiet counts as fixed or regressed' -Script 'tools\Compare-Tours.ps1' -Cases 4 `
    -Gen { param($r) @{ least = $r.Next(100, 900) } } -Check {
        param($c)
        $want = @{}; $stop = 0; $files = @{ old = @('Level,Stop,Script,Note,Category,Caps,Floor,Least,Worst'); new = @('Level,Stop,Script,Note,Category,Caps,Floor,Least,Worst') }
        foreach ($now in 'quiet', 'granular', 'fought', 'wandered', 'unmeasured') { foreach ($order in @('old', 'new'), @('new', 'old')) {
            $stop++
            $files[$order[0]] += "LS101,$stop,walk,Ram,crossed,60/160,0,$($c.least),$($c.least)"; $files[$order[1]] += "LS101,$stop,walk,Ram,$now,60/160,0,5,5"
            $judged = $now -in 'quiet', 'granular'
            $want["$stop"] = if ($order[0] -eq 'old') { if ($judged) { 'fixed?' } else { "not judged: now $now" } } elseif ($judged) { 'regression?' } else { "newly measured (was $now)" }
        } }
        $files.old += 'LS102,90,walk,Ram,crossed,60/160,0,500,500'
        foreach ($k in 'old', 'new') {
            $null = New-Item -ItemType Directory -Force "$data\$k"
            [IO.File]::WriteAllLines("$data\$k\findings-autotest.csv", [string[]]$files[$k]); [IO.File]::WriteAllText("$data\$k\findings-anims.csv", '')
        }
        & $tool -Old "$data\old" -New "$data\new" *> $null
        $got = @{}; foreach ($r in Import-Csv "$data\new\compare-tours.csv") { $got[$r.Stop] = $r.Verdict }
        foreach ($k in $want.Keys) { if ($got[$k] -ne $want[$k]) { throw "stop ${k}: '$($got[$k])', want '$($want[$k])'" } }
        if ($got.ContainsKey('90')) { throw 'a level only one tour covered is reported as a change' }
    } -Breaks @(
        @{ Old = '$posQuiet = ''quiet'', ''granular'''; New = '$posQuiet = ''quiet'', ''granular'', ''fought''' }
        @{ Old = '-not $other.Levels.ContainsKey($r.Level) -or -not $other.Scripts.ContainsKey($r.Script)'; New = '$false' })

Property 'merged tour pieces never share a pass number between framerates' -Script 'tools\Merge-TourParts.ps1' -Cases 2 `
    -Gen { param($r) @{ high = $r.Next(120, 330) } } -Check {
        param($c)
        $parts = "$data\parts"; $out = "$data\merged"
        Remove-Item $parts, $out -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($piece in @(@{ Name = 'LS301_30'; Passes = @(1, 2); Cap = 30 }, @{ Name = 'LS301_hi'; Passes = @(1); Cap = $c.high })) {
            $null = New-Item -ItemType Directory -Force "$parts\$($piece.Name)"
            [IO.File]::WriteAllLines("$parts\$($piece.Name)\autotest.csv", [string[]](@('cap,pass,level,stop,script,note,t,x,y,z,speed,camDist,camYaw,camPitch') + @($piece.Passes | ForEach-Object { "$($piece.Cap),$_,LS301,1,walk,Ram,0,0,0,0,0,0,0,0" })))
            [IO.File]::WriteAllLines("$parts\$($piece.Name)\autotest_anims.csv", [string[]](@('cap,pass,level,stop,script,t,who,class,montage,montagePos,state,x,y,z') + @($piece.Passes | ForEach-Object { "$($piece.Cap),$_,LS301,1,walk,0.000,target,Ram,Idle,0,Idle,0,0,0" })))
        }
        & $tool -Parts $parts -TourRoot $out *> $null
        $got = @(Import-Csv (Get-ChildItem $out -Recurse -Filter autotest.csv).FullName | ForEach-Object { "$($_.cap)=$($_.pass)" } | Sort-Object) -join ' '
        $want = @("30=1", "30=2", "$($c.high)=3" | Sort-Object) -join ' '
        if ($got -ne $want) { throw "$got, want $want" }
    } -Breaks @{ Old = '$f[$passAt] = [string] $map["$([int]$f[$capAt])|$([int]$f[$passAt])"]'; New = '' }

Property 'a route is never replaced by one with fewer stops, whatever its comments' -Script 'tools\Sync-Routes.ps1' -Cases 12 `
    -Gen { param($r) @{ from = $r.Next(1, 8); to = $r.Next(0, 8); comments = $r.Next(0, 12) } } -Check {
        param($c)
        $seed = Join-Path $root 'ue4ss\DevMods\SpyroFpsProbe\routes.txt'
        $null = New-Item -ItemType Directory -Force (Split-Path $seed)
        $stops = { param($n) @(1..9 | Select-Object -First $n | ForEach-Object { "LS101|$_" }) }
        [IO.File]::WriteAllLines("$probeDir\routes.txt", [string[]]@(& $stops $c.from))
        [IO.File]::WriteAllLines($seed, [string[]](@('# seed') * $c.comments + @(& $stops $c.to)))
        $refused = $false
        try { & $tool *> $null } catch { $refused = $true }
        if ($refused -ne ($c.to -gt $c.from)) { throw "refused: $refused" }
    } -Breaks @{ Old = '$_ -match ''\S'' -and $_ -notmatch ''^\s*#'' }).Count'; New = '$true }).Count' }

Property 'the probe''s answer is seen, one line or several, and the command has no BOM' -Script 'tools\Invoke-Probe.ps1' -Cases 4 `
    -Gen { param($r) @{ first = [bool]$r.Next(0, 2); end = 'done', 'error' | Select-Object -Index $r.Next(0, 2) } } -Check {
        param($c)
        Remove-Item "$probeDir\cmd*" -ErrorAction SilentlyContinue
        $ps = [PowerShell]::Create().AddScript({
            param($dir, $answers)
            for ($i = 0; $i -lt 100 -and -not (Test-Path "$dir\cmd.txt"); $i++) { Start-Sleep -Milliseconds 20 }
            $b = [IO.File]::ReadAllBytes("$dir\cmd.txt"); Remove-Item "$dir\cmd.txt"
            if ($b[0] -ne [byte][char]'@') { return }
            $id = [Text.Encoding]::ASCII.GetString($b).Split(' ')[0].TrimStart('@')
            foreach ($a in $answers) { [IO.File]::AppendAllText("$dir\cmd_result.txt", "$id`t$a`tpong`n"); Start-Sleep -Milliseconds 150 }
        }).AddArgument($probeDir).AddArgument(@(if ($c.first) { 'started' }) + $c.end)
        $wait = $ps.BeginInvoke()
        $said = @(& $tool ping -Timeout 1.5 2>$null); $code = $LASTEXITCODE
        $null = $ps.EndInvoke($wait); $ps.Dispose()
        if ($code -ne [int]($c.end -eq 'error') -or $said[-1] -ne "$($c.end): pong") { throw "exit $code, '$said'" }
    } -Breaks @(
        @{ Old = '$results = @(Read-Results)'; New = '$results = Read-Results' }
        @{ Old = '[Text.UTF8Encoding]::new($false)'; New = '[Text.UTF8Encoding]::new($true)' })

Property 'a crash offset gets the symbol at or before it' -Script 'tools\Resolve-Ue4ssStack.ps1' -Cases 10 `
    -Gen { param($r) @{ a = $r.Next(16, 4096); b = $r.Next(5000, 9000); at = $r.Next(16, 12000) } } -Check {
        param($c)
        $entry = { param($name, $addr) ' 0001:00000000       {0}       {1:x16} f   x.obj' -f $name, $addr }
        [IO.File]::WriteAllLines("$data\x.map", [string[]]((& $entry 'absolute' 5), (& $entry 'second' (0x180000000 + $c.b)), (& $entry 'first' (0x180000000 + $c.a))))
        $said = "UE4SS.dll+0x$('{0:X}' -f $c.at)" | & $tool -Map "$data\x.map" 6>$null
        $want = if ($c.at -lt $c.a) { 'below the first symbol' } elseif ($c.at -lt $c.b) { 'first+0x{0:X}]' -f ($c.at - $c.a) } else { 'second+0x{0:X}]' -f ($c.at - $c.b) }
        if (-not $said.Contains($want)) { throw "$said, want $want" }
    } -Breaks @(
        @{ Old = '$i = (-$i) - 2'; New = '$i = (-$i) - 1' }
        @{ Old = 'if ($addr -ge $base)'; New = 'if ($true)' })

Property 'a jump''s apex counts from the last grounded frame' -Script 'tools\Compare-Segments.ps1' -Cases 4 `
    -Gen { param($r) @{ first = $r.Next(1, 30); apex = $r.Next(40, 90) } } -Check {
        param($c)
        [IO.File]::WriteAllLines("$data\trace.csv", [string[]]('time,dt,air,x,y,z,vx,vy,vz,move_mode', '0,0.03,0,0,0,100,0,0,0,1',
            "0.03,0.03,7,0,0,$(100 + $c.first),0,0,9,3", "0.06,0.03,7,0,0,$(100 + $c.apex),0,0,0,3", '0.09,0.03,0,0,0,100,0,0,0,1'))
        $said = & $tool -Trace "$data\trace.csv" -Segments 7
        if ($said -notmatch "apex=\+$($c.apex) ") { throw $said }
    } -Breaks @{ Old = 'if ($first -gt 0) { $rows[$first - 1] } else { $s[0] }'; New = '$s[0]' }

Property 'a release zip has forward slashes, BOM-free text and files next to literal text' -Script 'tools\Zip.ps1' -Cases 3 `
    -Gen { param($r) @{ lines = $r.Next(1, 4) } } -Check {
        param($c)
        . $tool
        [IO.File]::WriteAllText("$data\a.bin", 'from disk')
        $text = @(1..$c.lines | ForEach-Object { "-- line [$_]: <*?>" }) -join "`n"
        New-ZipFromEntries -Path "$data\z.zip" -Entries ([ordered]@{ 'd/a.bin' = "$data\a.bin"; 'd/text.lua' = $text; 'd/enabled.txt' = $null }) 6>$null
        $zip = [IO.Compression.ZipFile]::OpenRead("$data\z.zip")
        try {
            $got = @($zip.Entries | ForEach-Object { $m = [IO.MemoryStream]::new(); $s = $_.Open(); $s.CopyTo($m); $s.Dispose(); "$($_.FullName)=$([Text.Encoding]::UTF8.GetString($m.ToArray()))" })
        } finally { $zip.Dispose() }
        if (-not [string]::Equals(($got -join '|'), "d/a.bin=from disk|d/text.lua=$text|d/enabled.txt=", 'Ordinal')) { throw ($got -join '|') }
    } -Breaks @(
        @{ Old = 'System.Text.UTF8Encoding($false)'; New = 'System.Text.UTF8Encoding($true)' }
        @{ Old = 'if ($isFile) {'; New = 'if ($source) {' })

Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
Complete-Properties
