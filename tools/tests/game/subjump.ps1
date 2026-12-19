<#
.SYNOPSIS
    Game-test script: a Spyro 3 sub-character's tapped and held jump at each cap by real keys, on the probe's sky test
    room (fixes/subjump.lua, docs/findings/char-bentley.md "Held jump").
.DESCRIPTION
    -Character Bentley (queue -Level LS324), Agent9 (LS333) or Sheila (LS306).
    -Regression writes "REGRESSION <cap> <check> <value> <limit> PASS|FAIL|ERROR <note>" lines: apexes against 30 FPS.
    -Expect on (the fix deployed) passes within 2%; off passes a held jump that is more than 2% higher.
    -Video records each cap's jumps with OBS; queue it -Exclusive -Main.
.EXAMPLE
    .\tools\Request-GameTest.ps1 -Script tools\tests\game\subjump.ps1 -Level LS324 -Exclusive -Arguments @('-Character','Bentley','-Caps','30,60,144,320')
#>
param(
    [ValidateSet('Bentley', 'Agent9', 'Sheila')] [string] $Character = 'Bentley',
    [string] $Caps = '30,60,144,320',
    [string] $Only = '',
    [int] $Repeat = 1,
    [switch] $Regression,
    [ValidateSet('on', 'off')] [string] $Expect = 'on',
    [switch] $Video,
    [string] $VideoLabel = ''
)
. (Join-Path $PSScriptRoot 'Sp3Char.ps1')
$level = @{ Bentley = 'LS324'; Agent9 = 'LS333'; Sheila = 'LS306' }[$Character]
Initialize-Sp3Char -Family $Character -Level $level -Regression:$Regression
$repo = $script:Sp3Repo
$inv = $script:Sp3Inv
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path $repo "build\subjump\${stamp}_$Character"
New-Item -ItemType Directory -Force $outDir | Out-Null

$err = Enter-Sp3Character
if ($err) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $err; exit 1 }
Write-Host (Invoke-Eval "require('tools.charbentley'); return 'charseq loaded'")
$params = Invoke-Eval "local j = pawn.SP3_Character.m_jump; return string.format('heightMin %.2f holdForce %.2f holdRange %.3f-%.3f gravityZ %.1f', j.m_heightMin, j.m_holdForce, j.m_holdRange.X, j.m_holdRange.Y, pawn.CharacterMovement:GetGravityZ())"
Write-Host "jump: $params"
$err = Enter-Sp3Room
if ($err) { Write-Sp3Regression '-' 'setup' '-' '-' 'ERROR' $err; exit 1 }

# Seconds Space is held. rel15 lets go between the 30 FPS kicks.
$Moves = [ordered]@{
    'tap'   = '0:dSPACE,0.06:uSPACE,1.8:end'
    'hold'  = '0:dSPACE,1:uSPACE,2:end'
    'rel15' = '0:dSPACE,0.15:uSPACE,2:end'
}
$rows = [System.Collections.Generic.List[object]]::new()
Invoke-Sp3Caps $Caps {
    param($cap)
    if ($Video) { & (Join-Path $repo 'tools\Record-Clip.ps1') -Start -Out "subjump_${Character}_cap$cap.mp4" -Label "$Character held jump, cap $cap $VideoLabel" | Out-Host }
    try {
        foreach ($name in $Moves.Keys) {
            if ($Only -and ($Only -split ',') -notcontains $name) { continue }
            for ($i = 1; $i -le $Repeat; $i++) {
                if (-not (Reset-Sp3Home)) { return 'stop' }
                Start-Sleep -Milliseconds 300
                $tag = if ($Repeat -gt 1) { "${Character}_${name}$i" } else { "${Character}_$name" }
                $text = Invoke-P "charseq name=$tag keys=$($Moves[$name]) wait=0.8 sample=input" 90
                Write-Host "  $text"
                if ($text -notmatch '-> (.+\.csv)') { continue }
                $src = $Matches[1].Trim()
                if (-not (Test-Path $src)) { continue }
                Copy-Item $src $outDir -Force
                $data = @(Import-Csv $src)
                $pre = @($data | Where-Object { [double]::Parse($_.t, $inv) -lt 0 })
                $run = @($data | Where-Object { [double]::Parse($_.t, $inv) -ge 0 })
                $z0 = [double]::Parse($pre[-1].z, $inv)
                $apex = ($run | ForEach-Object { [double]::Parse($_.z, $inv) } | Measure-Object -Maximum).Maximum - $z0
                $dtSum = ($run | ForEach-Object { [double]::Parse($_.dt, $inv) } | Measure-Object -Sum).Sum
                $rows.Add([pscustomobject]@{ move = $name; cap = [int]$cap; apex = $apex; fps = $run.Count / $dtSum })
            }
        }
    } finally {
        if ($Video) { & (Join-Path $repo 'tools\Record-Clip.ps1') -Stop | Out-Host }
    }
}
Exit-Sp3Room
$logLua = "local dir = require('lib.paths').modDir; local f = io.open(dir .. '\\..\\..\\UE4SS.log', 'r'); if not f then return 'no UE4SS.log' end; local out = {}; for l in f:lines() do if l:find('held jump', 1, true) then out[#out + 1] = l end end; f:close(); return table.concat(out, ' || ')"
Write-Host "fix log: $(Invoke-Eval $logLua)"

$rows | Export-Csv -NoTypeInformation (Join-Path $outDir 'apex.csv')
Write-Host "== $Character jump apex (units above the floor) and framerate reached; $params"
foreach ($g in ($rows | Group-Object move)) {
    $line = '{0,-6}' -f $g.Name
    foreach ($r in ($g.Group | Sort-Object cap)) { $line += ' | {0}: {1:F2} ({2:F0} FPS)' -f $r.cap, $r.apex, $r.fps }
    Write-Host $line
}
# The tap must match 30 FPS either way; the held jump with the fix off must not (Expect off).
Compare-Sp3To30 @($rows | Where-Object move -eq 'tap') apex tapApex 2 "$Character tap jump apex"
Compare-Sp3To30 @($rows | Where-Object move -eq 'hold') apex heldApex 2 "$Character held jump apex (fix expected $Expect)" -ExpectDiffer:($Expect -eq 'off')
Write-Host "csv: $outDir"
exit 0
