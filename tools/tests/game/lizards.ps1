# Usage: how fast the lizards of Sunny Villa's skateboard minigame start, run and get stuck, per cap (docs/findings/skateboard-lizards.md)
#   Request-GameTest.ps1 -Script tools\tests\game\lizards.ps1 -Exclusive -Main -Arguments 'spawn,30,320,30,320'
#     a Free lizard spawned at its place in the skate park and sent fleeing 12 times per cap; add -FixOff FIX_NPC_WALK for the A/B
#   Request-GameTest.ps1 -Script tools\tests\game\lizards.ps1 -ByHand -Level LS302 -Arguments 'watch,30,120'
#     every lizard while you skate the minigame yourself, at that cap for that many seconds from the first lizard on
param([Parameter(ValueFromRemainingArguments)] [string[]] $Rest)
$ErrorActionPreference = 'Stop'
$parts = @($Rest | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $parts) { $parts = 'spawn', '30', '320', '30', '320' }
$mode = $parts[0]
if ($mode -notin 'spawn', 'watch') { throw "first argument: spawn or watch, not '$mode'" }
. "$PSScriptRoot\npcwalk_go.ps1"

$lua = @'
local UEHelpers = require("UEHelpers")
local controller = require("lib.controller")
local levels = require("lib.levels")
local testroom = require("tools.testroom")
local gameplay = UEHelpers.GetGameplayStatics()
local PATH = "/CES3355_ScarletLizard/Blueprints/BP_CES3355_ScarletLizard_Free.BP_CES3355_ScarletLizard_Free_C"
local CLASSES = { "BP_CES3355_ScarletLizard_Free_C", "BP_CES3355_ScarletLizard_PatrolPath_C", "BP_CES3355_ScarletLizard_Hanging_C" }
local HOME = { X = 403, Y = -60913, Z = 94 } -- the ground under Free_C_0, from the level's origin
local ABOVE = 400                            -- Spyro hangs here: too high to make it hide, too near to calm it down
local TOP, BOUTS, RUN, PAUSE, SEARCH, STUCK = 350, 12, 2, 0.5, 10, 20

if LIZARDS and LIZARDS.stop then LIZARDS.stop("replaced") end
local run = { t = 0, frames = 0, bouts = {}, done = false, others = {} }
LIZARDS = run
local tracked, room, held, origin = {}, nil, nil, nil

local function valid(o) return o and o:IsValid() end
local function stateOf(e)
    local cur = e.fe.CurrentState
    return valid(cur) and cur:GetStateName():ToString() or "?"
end
local function add(actor)
    tracked[#tracked + 1] = { actor = actor, fe = actor.FalconEnemy, name = actor:GetFName():ToString() }
end

function run.stop(why)
    if run.done then return end
    run.done, run.why = true, why
    local pawn = controller.get().Pawn
    if room and valid(pawn) then
        testroom.leave(pawn, room)
        pcall(function() pawn.CharacterMovement:SetMovementMode(3, 0) end)
    end
end

-- A bout runs from the first frame the AI asks a fleeing lizard to move until it stops asking.
local function follow(e, dt)
    local loc, cmc = e.actor:K2_GetActorLocation(), e.actor.CharacterMovement
    if not valid(cmc) then return end
    local v = cmc.Velocity
    local speed, asked = math.sqrt(v.X * v.X + v.Y * v.Y), cmc.bHasRequestedVelocity == true or cmc.MovementMode == 6
    local state = stateOf(e)
    if state ~= e.state then
        local key = tostring(e.state) .. ">" .. state
        run.others[key] = (run.others[key] or 0) + 1
        e.state = state
    end
    local fleeing = state:find("^Flee") ~= nil
    local b = e.bout
    if b and not (fleeing and asked) then
        if b.t > 0.3 then run.bouts[#run.bouts + 1] = b end
        e.bout, b = nil, nil
    end
    if fleeing and asked then
        if not b then
            b = { t = 0, d = 0, stuck = 0, rest = speed < STUCK, mode = cmc.MovementMode, state = state }
            e.bout = b
        else
            b.t = b.t + dt
            b.d = b.d + math.sqrt((loc.X - e.x) ^ 2 + (loc.Y - e.y) ^ 2)
            if not b.t90 and speed >= 0.9 * TOP then b.t90 = b.t end
            if not b.d05 and b.t >= 0.5 then b.d05 = b.d end
            if b.t > 0.2 and speed < STUCK then b.stuck = b.stuck + dt end
        end
    end
    e.x, e.y = loc.X, loc.Y
end

local function drive(e, pawn, dt)
    local at = pawn:K2_GetActorLocation()
    if (at.X - held.X) ^ 2 + (at.Y - held.Y) ^ 2 + (at.Z - held.Z) ^ 2 > 25 then
        pawn:K2_TeleportTo(held, { Pitch = 0, Yaw = 0, Roll = 0 })
        pawn.CharacterMovement:SetMovementMode(0, 0)
    end
    run.phase = (run.phase or -2) + dt -- two seconds to come out of its first states
    if run.phase >= 0 and run.sent ~= "FleeFromTarget" then
        run.sent, run.count = "FleeFromTarget", (run.count or 0) + 1
        e.fe:BP_ChangeState(FName("FleeFromTarget"))
    elseif run.phase >= RUN then
        if run.count >= BOUTS then return run.stop("ok") end
        run.sent, run.phase = "Idle", -PAUSE
        e.fe:BP_ChangeState(FName("Idle"))
    end
end

local function tick()
    local pawn = controller.get().Pawn
    if not valid(pawn) then return end
    local dt = gameplay:GetWorldDeltaSeconds(pawn)
    if dt <= 0 then return end
    if LIZARDS_MODE == "watch" and run.t >= (run.searchAt or 0) then
        run.searchAt, tracked = run.t + SEARCH, {}
        for _, class in ipairs(CLASSES) do
            for _, a in ipairs(FindAllOf(class) or {}) do
                if a:IsValid() and not a:GetFName():ToString():match("^Default__") then add(a) end
            end
        end
    end
    run.t, run.frames = run.t + dt, run.frames + 1
    for i = #tracked, 1, -1 do
        local e = tracked[i]
        if e.actor:IsValid() and e.fe:IsValid() then follow(e, dt) else table.remove(tracked, i) end
    end
    if LIZARDS_MODE == "spawn" then
        if not tracked[1] then return run.stop("the lizard is gone") end
        drive(tracked[1], pawn, dt)
    end
end

function run.report()
    local function median(list) table.sort(list) return list[(#list + 1) // 2] or -1 end
    local lines = {}
    for _, want in ipairs { "FleeFromTarget", "FleeOnPath" } do
        local t90, d05, t, d, stuck, starts, modes = {}, {}, 0, 0, 0, 0, {}
        for _, b in ipairs(run.bouts) do
            if b.state == want then
                t, d, stuck, modes[b.mode] = t + b.t, d + b.d, stuck + b.stuck, true
                if b.rest then
                    starts = starts + 1
                    t90[#t90 + 1], d05[#d05 + 1] = b.t90 or 9, b.d05
                end
            end
        end
        local list = {}
        for m in pairs(modes) do list[#list + 1] = m end
        lines[#lines + 1] = string.format("%s starts=%d t90=%.3f d0.5=%.1f mean=%.1f stuck=%.2f time=%.1f modes=%s", want, starts,
            median(t90), median(d05), t > 0 and d / t or -1, stuck, t, table.concat(list, "/"))
    end
    local changes = {}
    for k, n in pairs(run.others) do changes[#changes + 1] = k .. ":" .. n end
    table.sort(changes)
    return string.format("%s fps=%.0f | %s | lizards=%d | states %s", run.why or "running", run.frames / math.max(run.t, 0.001),
        table.concat(lines, " | "), #tracked, table.concat(changes, " "))
end

if LIZARDS_MODE == "spawn" then
    local pawn = controller.get().Pawn
    local _, at = levels.current(pawn)
    origin = at
    local x, y, z = HOME.X + origin.X, HOME.Y + origin.Y, HOME.Z + origin.Z
    local loc, rot = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation()
    room = { centre = { X = x, Y = y }, top = z, yaw = 0, arena = "level",
        home = { X = loc.X, Y = loc.Y, Z = loc.Z }, homeRotation = { Pitch = 0, Yaw = rot.Yaw, Roll = 0 } }
    held = { X = x, Y = y, Z = z + ABOVE }
    pawn:K2_TeleportTo(held, { Pitch = 0, Yaw = 0, Roll = 0 })
    pawn.CharacterMovement:SetMovementMode(0, 0)
    add((testroom.spawn(pawn, room, PATH)))
end

LoopInGameThreadAfterFrames(1, function()
    if not run.done then
        local ok, err = pcall(tick)
        if not ok then run.stop("error: " .. tostring(err)) end
    end
    return run.done
end)
return LIZARDS_MODE .. " started"
'@
$file = Join-Path ([IO.Path]::GetTempPath()) "spyro_lizards_$PID.lua"
[IO.File]::WriteAllText($file, $lua, [Text.UTF8Encoding]::new($false))

function Start-Lizards { Invoke-P "eval _G.LIZARDS_MODE = '$mode'; return dofile([[$file]])" | Write-Host }
function Get-Report { (Invoke-P 'eval return LIZARDS.report()') -replace '^ok: ', '' }
function Read-Run([string] $report, [string] $state) {
    if ($report -notmatch "$state starts=(\d+) t90=(-?[\d.]+) d0\.5=(-?[\d.]+) mean=(-?[\d.]+) stuck=([\d.]+)") { throw "no $state in: $report" }
    [pscustomobject]@{ starts = [int]$Matches[1]; t90 = [double]$Matches[2]; mean = [double]$Matches[4]; stuck = [double]$Matches[5] }
}

try {
    Invoke-P 'mode replay actors=off' | Out-Null
    if ($mode -eq 'watch') {
        $cap = [int]$parts[1]; $seconds = [int]$parts[2]
        . "$PSScriptRoot\..\..\Config.ps1"
        . "$PSScriptRoot\..\..\PadFilter.ps1"
        Start-PadFilter -RawUntilRecording
        Invoke-P "cap $cap" | Out-Null
        Invoke-P "wait $($seconds + 600) you are playing" | Out-Null
        Start-Lizards
        Write-Host "Start the lizard minigame; it is watched for $seconds s from the first lizard on."
        while ((Get-Report) -match 'lizards=0 ') { Start-Sleep -Seconds 3 }
        Start-Sleep -Seconds $seconds
        Write-Host "RESULT cap=$cap $(Get-Report)"
        Invoke-P "eval LIZARDS.stop('ok'); return 'stopped'" | Out-Null
        exit 0
    }

    Go-Level 'LS302'
    $runs = @()
    foreach ($cap in $parts[1..($parts.Count - 1)]) {
        Invoke-P "cap $cap" | Out-Null
        Invoke-P 'wait 60 a lizard runs while Spyro hangs still' | Out-Null
        Start-Lizards
        for ($i = 0; $i -lt 50; $i++) {
            Start-Sleep -Seconds 1
            $report = Get-Report
            if ($report -notmatch '^running') { break }
        }
        Write-Host "RESULT cap=$cap $report"
        if ($report -notmatch '^ok ') { throw "cap ${cap}: $report" }
        $r = Read-Run $report 'FleeFromTarget'
        if ($r.starts -lt 6) { throw "cap ${cap}: only $($r.starts) starts from rest" }
        $runs += $r | Add-Member -NotePropertyName cap -NotePropertyValue ([int]$cap) -PassThru
    }
    $slow = @($runs | Where-Object cap -eq 30)
    $fast = @($runs | Where-Object cap -ne 30)
    if (-not $slow -or -not $fast) { Write-Host 'no verdict without a 30 FPS run and a faster one'; exit 0 }
    $t90 = ($slow.t90 | Measure-Object -Average).Average
    $mean = ($slow.mean | Measure-Object -Average).Average
    $stuck = ($slow.stuck | Measure-Object -Maximum).Maximum
    $bad = @($fast | Where-Object { [math]::Abs($_.t90 - $t90) -gt 0.034 -or [math]::Abs($_.mean / $mean - 1) -gt 0.05 -or $_.stuck -gt $stuck + 0.3 })
    Write-Host ("VERDICT {0}: 30 FPS t90 {1:0.000} s, mean {2:0} units/s, stuck {3:0.00} s" -f $(if ($bad) { 'DIFFERENT' } else { 'same' }), $t90, $mean, $stuck)
    exit $(if ($bad) { 1 } else { 0 })
} finally {
    if ($mode -eq 'watch') { try { Stop-PadFilter } catch { Write-Host "pad filter: $_" } }
    try {
        Invoke-P "eval if LIZARDS then LIZARDS.stop('the script ended') end return 'ok'" | Out-Null
        Invoke-P 'cap 30' | Out-Null
        Invoke-P 'mode full' | Out-Null
    } catch { Write-Host "cleanup: $_" }
    Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue
}
