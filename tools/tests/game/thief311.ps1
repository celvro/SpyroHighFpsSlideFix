# Usage: Icy Peak (LS311) red egg thief, Nexus bug 1195499 (docs/reports/inbox.md): put Spyro against the thief on his
#   pedestal at each cap, -Runs times, and report where he ends up: "landed" near the quest's egg point or "fell" off.
#   Queue it: tools\Request-GameTest.ps1 -Script tools\tests\game\thief311.ps1 -Level LS311
param([string] $Caps = '30,320', [int] $Runs = 3, [int] $Settle = 6)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\npcwalk_go.ps1"
$lua = (Resolve-Path "$PSScriptRoot\thief311.lua").Path -replace '\\', '/'
$inv = [Globalization.CultureInfo]::InvariantCulture
# How far from the quest's egg point (EggThiefRedSpawnTargetPoint) a landing still counts as on the platform.
$near = 600.0

$null = Invoke-P 'console r.VSync 0'
$null = Invoke-P "eval if THIEF311 then THIEF311.stopped = true end THIEF311 = nil return dofile('$lua')"
$rows = @()
foreach ($cap in ($Caps -split ',' | ForEach-Object { [int] $_ })) {
    for ($run = 1; $run -le $Runs; $run++) {
        # A level load brings the thief back to his pedestal.
        Go-Level 'LS310'
        Go-Level 'LS311'
        $null = Invoke-P "cap $cap"
        Start-Sleep -Seconds 2
        $null = Invoke-P "eval THIEF311.thief = nil THIEF311.lastState = nil return 'ok'"
        Start-Sleep -Seconds 1
        $start = Invoke-P "eval local T = THIEF311 if not (T.thief and T.thief:IsValid()) then return 'no thief' end T.events = {} T.t = 0 T.frames = 0 T.minZ = math.huge local l = T.thief:K2_GetActorLocation() local h = {} require('lib.controller').get().Pawn:K2_SetActorLocation({ X = l.X + 40, Y = l.Y, Z = l.Z + 20 }, false, h, true) local e = StaticFindObject('/LS311_IcyPeak/Maps/LS311_design.LS311_design:PersistentLevel.EggThiefRedSpawnTargetPoint'):K2_GetActorLocation() return string.format('egg %.0f %.0f', e.X, e.Y)"
        if ($start -match 'no thief') { Write-Host "cap $cap run $run`: no thief in LS311"; $rows += [pscustomobject]@{ Cap = $cap; Run = $run; Result = 'no thief' }; continue }
        $eggX, $eggY = if ($start -match 'egg (-?\d+) (-?\d+)') { [double]$Matches[1], [double]$Matches[2] } else { throw "no egg point: $start" }
        Start-Sleep -Seconds $Settle
        $read = Invoke-P 'eval return THIEF311.read()'
        $fps = if ((Invoke-P 'state') -match 'fps=([\d.]+)') { $Matches[1] } else { '?' }
        Write-Host "--- cap $cap run $run ($fps FPS)`n$read"
        $minZ = if ($read -match 'minZ=(-?[\d.]+)') { [double]::Parse($Matches[1], $inv) } else { [double]::NaN }
        $death = [regex]::Match($read, 'Death\s+at (-?\d+),(-?\d+),(-?\d+)')
        $result = 'unknown'
        if ($death.Success) {
            $dx = [double]$death.Groups[1].Value - $eggX; $dy = [double]$death.Groups[2].Value - $eggY
            $dist = [Math]::Sqrt($dx * $dx + $dy * $dy)
            $result = if ($minZ -lt 0) { 'fell' } elseif ($dist -le $near) { 'landed' } else { "landed $([int]$dist) from egg point" }
        }
        elseif ($minZ -lt 0) { $result = 'fell' }
        $rows += [pscustomobject]@{ Cap = $cap; Run = $run; Fps = $fps; MinZ = $minZ; Result = $result }
    }
}
$null = Invoke-P 'cap 30'
$null = Invoke-P 'eval THIEF311.stopped = true return 1'
$rows | Format-Table -AutoSize | Out-String | Write-Host
foreach ($cap in ($rows.Cap | Sort-Object -Unique)) {
    $mine = @($rows | Where-Object Cap -eq $cap)
    Write-Output ("RESULT cap {0}: {1} of {2} fell" -f $cap, @($mine | Where-Object Result -eq 'fell').Count, $mine.Count)
}
exit 0
