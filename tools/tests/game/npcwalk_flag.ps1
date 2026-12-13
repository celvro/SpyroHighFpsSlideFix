# Game-test script (npcwalk, exclusive): what a wandering character's CMC shows at the mod's end-of-frame loop
# while it stands and while it walks: bHasRequestedVelocity (a one-bit field, which this UE4SS build can read as
# its whole byte), RequestedVelocity and Velocity. Decides whether the flag can tell a live request from a
# left-over one, for wanderers whose request holds one value through a straight walk.
#
# Arguments, one string is fine: <LS###>,<class text>,<seconds per cap>,<cap>[,<cap>...]
#   Request-GameTest.ps1 -Script tools\tests\game\npcwalk_flag.ps1 -Exclusive -Arguments 'LS305,DivingDuck_C,10,30,320'
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$parts = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$level, $target, $seconds = $parts[0], $parts[1], [double]$parts[2]
$caps = @($parts[3..($parts.Count - 1)] | ForEach-Object { [int]$_ })
. "$PSScriptRoot\npcwalk_go.ps1"
Go-Level $level

# Spyro 300 units from the nearest one (far actors tick every 0.1 s only).
$near = "local best, bd; local p = pawn:K2_GetActorLocation(); for _, a in ipairs(FindAllOf('$target') or {}) do if a:IsValid() then " +
    "local l = a:K2_GetActorLocation(); local d = math.sqrt((l.X-p.X)^2+(l.Y-p.Y)^2); if not bd or d < bd then best, bd = l, d end end end; " +
    "if not best then return 'none' end; local k = math.min(300, bd) / math.max(bd, 1); " +
    "pawn:K2_SetActorLocation({X=best.X+(p.X-best.X)*k, Y=best.Y+(p.Y-best.Y)*k, Z=best.Z+60}, false, {}, true); return string.format('near one at %.0f', bd)"
Write-Host (Invoke-P "eval $near")
Start-Sleep -Seconds 2

# One sample of every matching character: name flag |request| speed (rounded), on one line.
$sample = "local out = {}; for _, a in ipairs(FindAllOf('$target') or {}) do if a:IsValid() then local m = a.CharacterMovement; " +
    "local q, v = m.RequestedVelocity, m.Velocity; out[#out+1] = string.format('%s:%s/%.0f/%.1f', a:GetFName():ToString():match('(%d+)$') or '?', " +
    "tostring(m.bHasRequestedVelocity), math.sqrt(q.X*q.X+q.Y*q.Y), math.sqrt(v.X*v.X+v.Y*v.Y)) end end; return table.concat(out, ' ')"
foreach ($cap in $caps) {
    Invoke-P "cap $cap" | Out-Null
    Start-Sleep -Seconds 1
    Write-Host "== cap $cap (name:flag/|request|/speed)"
    $end = (Get-Date).AddSeconds($seconds)
    $seen = @{}
    while ((Get-Date) -lt $end) {
        $line = Invoke-P "eval $sample"
        Write-Host ("  {0:HH:mm:ss.f} {1}" -f (Get-Date), $line)
        foreach ($m in [regex]::Matches($line, '(\w+):(true|false)/(\d+)/([\d.]+)')) {
            $key = '{0} speed>{1}' -f $m.Groups[2].Value, $(if ([double]$m.Groups[4].Value -gt 1) { 1 } else { 0 })
            $seen[$key] = $seen[$key] + 1
        }
        Start-Sleep -Milliseconds 150
    }
    Write-Host ("  counts: " + (($seen.Keys | Sort-Object | ForEach-Object { "$_ x$($seen[$_])" }) -join ', '))
}
Invoke-P 'cap 30' | Out-Null
exit 0
