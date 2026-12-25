<#
.SYNOPSIS
    What a Claude Code session has cost so far, from its own log: model, effort, steps and tokens.

.DESCRIPTION
    Prints one JSON line. cost is in millions of input-token equivalents, weighted as docs\process-review.md does (cache
    write 1.25, cache read 0.1, output 5), helpers included. price follows the API prices of each
    model, in millions of Opus input tokens, so jobs on different models compare. Board jobs save it to joblog\<session> (docs\phone-workflow.md).
    Offline, seconds. A job about a bug passes -Found: how the bug was first noticed (docs\process-review.md, "Found by"),
    or how it was looked for when there was none.

.EXAMPLE
    tools\Get-JobCost.ps1
    The session this runs in; -Session <id> for another one.
.EXAMPLE
    tools\Get-JobCost.ps1 -Found 'test room'
    A wrong word lists the ones it takes.
#>
param([string] $Session = $env:CLAUDE_CODE_SESSION_ID, [string] $Projects = (Join-Path $env:USERPROFILE '.claude\projects'), [string] $Found)
$ErrorActionPreference = 'Stop'

# Log lines to one total. A reply is logged once per part, each with the usage so far: its last line counts.
function Measure-JobCost($lines) {
    # Input price against Opus, and the share of it a cache read costs.
    $weight = @{ fable = 2.0; opus = 1.0; sonnet = 0.5; haiku = 0.025 }
    $read = @{ fable = 0.025; opus = 0.05; sonnet = 0.05; haiku = 0.1 }
    $replies = @{}
    $effort = ''
    foreach ($line in $lines) {
        if (-not $line.Contains('"assistant"') -or -not $line.Contains('"usage"')) { continue }
        try { $j = $line | ConvertFrom-Json } catch { continue }
        if ($j.type -ne 'assistant' -or -not $j.message.usage -or $j.message.model -notmatch 'fable|opus|sonnet|haiku') { continue }
        $replies[$j.message.id] = [pscustomobject]@{ family = $Matches[0]; use = $j.message.usage }
        if ($j.effort -and -not $j.isSidechain) { $effort = $j.effort }
    }
    $cost = 0.0; $price = 0.0; $by = @{}
    foreach ($r in $replies.Values) {
        $u = $r.use
        $c = ($u.input_tokens + 1.25 * $u.cache_creation_input_tokens + 0.1 * $u.cache_read_input_tokens + 5 * $u.output_tokens) / 1e6
        # A one-hour cache write costs 2, a five-minute one 1.25.
        $p = $u.input_tokens + 1.25 * $u.cache_creation_input_tokens + 0.75 * $u.cache_creation.ephemeral_1h_input_tokens +
            $read[$r.family] * $u.cache_read_input_tokens + 5 * $u.output_tokens
        $cost += $c; $price += $p * $weight[$r.family] / 1e6; $by[$r.family] += $c
    }
    $main = $by.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1
    [pscustomobject]@{ model = [string]$main.Key; effort = $effort; steps = $replies.Count; cost = [math]::Round($cost, 2); price = [math]::Round($price, 2) }
}

# One spelling per method, so the job log can be grouped by it.
function Get-FoundBy([string] $found) {
    $methods = 'user', 'report', 'probe', 'replay', 'test room', 'scanner', 'predictor', 'tour'
    if (-not $found) {
        Write-Warning "If this job was about a bug, also if it found none, run this again with -Found <$($methods -join '|')>."
        return
    }
    if ($methods -notcontains $found) { throw "-Found is one of: $($methods -join ', '). Not: $found" }
    $found.ToLowerInvariant()
}

if (-not $Session) { throw 'No session id: pass -Session <id>.' }
if ($Session -notmatch '^[\w-]+$') { throw "Not a session id: $Session" }
$logs = @(Get-ChildItem "$Projects\*\$Session.jsonl") + @(Get-ChildItem "$Projects\*\$Session\subagents\*.jsonl" -Recurse -ErrorAction SilentlyContinue)
if (-not $logs) { throw "No log for session $Session in $Projects" }
$total = Measure-JobCost ($logs | ForEach-Object { [IO.File]::ReadAllLines($_.FullName) })
$total | Add-Member session $Session
$by = Get-FoundBy $Found
if ($by) { $total | Add-Member found $by }
$total | ConvertTo-Json -Compress
