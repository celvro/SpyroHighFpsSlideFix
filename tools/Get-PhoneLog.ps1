<#
Adds the Mod bug board's finished cards to the log table in docs/phone-workflow.md, and brings the rows it wrote earlier up to date.

Usage:  tools\Get-PhoneLog.ps1 [-CardsDir <dir>] [-Doc <file>] [-WhatIf]

The cards come from the board itself (tools\board\store.js), or from <dir>\cards\<id>.json with -CardsDir.

Per card: date = local day of `sent` (else `last`), task = `act`, wait = `sent` (the press) to `first` (when it first went to "working"),
result = `state`, or "done". A card without `first` gives `sent` to its newest `upd`, which is the whole job, and its row says so.
Only cards in "review" or marked done get a row, one per date and task: a job sent again that day takes over its row.
A row someone wrote or checked by hand stays as it is.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$CardsDir,
    [string]$Doc = (Join-Path $PSScriptRoot '..\docs\phone-workflow.md')
)
$ErrorActionPreference = 'Stop'

function Get-Stamp($s) {
    if (-not $s) { return $null }
    [datetime]::Parse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal)
}
function Format-Span([timespan]$t) {
    if ($t.TotalSeconds -lt 120) { return '{0:N0} s' -f $t.TotalSeconds }
    if ($t.TotalMinutes -lt 120) { return '{0:N0} min' -f $t.TotalMinutes }
    '{0:N1} h' -f $t.TotalHours
}

# One card's row for the log, or nothing when it has none yet.
function Get-CardRow($c, [string]$id) {
    $sent = Get-Stamp $(if ($c.sent) { $c.sent } else { $c.last })
    if (-not $sent -or -not $c.act -or -not ($c.done -or $c.state -eq 'review')) { return }
    $to = 'first working'
    $end = Get-Stamp $c.first
    if (-not $end) { $to = 'latest upd'; $end = Get-Stamp $c.upd }
    $span = if ($c.sent -and $end -and $end -ge $sent) { $end - $sent }
    $wait = if ($null -ne $span) { "$(Format-Span $span), press to $to" } else { 'not recorded' }
    $date = $sent.ToLocalTime().ToString('yyyy-MM-dd')
    $task = (([string]$c.act) -replace '\|', '/') + " ($id)"
    $key = "| $date | $task |"
    $state = if ($c.done) { 'done' } else { 'review' }
    [pscustomobject]@{
        At = $sent; Wait = $(if ($c.first) { $span }); WaitText = $wait; Task = $task; Key = $key; State = $state
        Line = "$key board | - | - | $wait | $state; from the card timestamps, not checked |"
    }
}

# The line for a card that is in the log already. The page drops `upd` when a card is marked done, so a wait logged before that stays.
function Update-LogLine([string]$old, $row) {
    if (-not $old.EndsWith('; from the card timestamps, not checked |')) { return $old }
    if ($row.WaitText -ne 'not recorded') { return $row.Line }
    $old -replace '\| [^|;]*; from the card timestamps', "| $($row.State); from the card timestamps"
}

$Doc = (Resolve-Path -LiteralPath $Doc).ProviderPath
$text = Get-Content -LiteralPath $Doc -Raw -Encoding UTF8
$nl = if ($text -match "`r`n") { "`r`n" } else { "`n" }
$lines = [Collections.Generic.List[string]]($text -split "\r?\n")

# The log table: the header row starting "| Date | Task |".
$head = $lines.FindIndex([Predicate[string]] { param($l) $l -like '| Date | Task |*' })
if ($head -lt 0) { throw "No log table ('| Date | Task |') in $Doc" }
$last = $head + 1
while ($last + 1 -lt $lines.Count -and $lines[$last + 1] -like '|*') { $last++ }

$rows = @()
$updated = 0
$cards = if ($CardsDir) {
    Get-ChildItem -LiteralPath (Join-Path $CardsDir 'cards') -Filter *.json |
        ForEach-Object { [pscustomobject]@{ id = $_.BaseName; data = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } }
} else {
    [Console]::OutputEncoding = [Text.Encoding]::UTF8
    & node (Join-Path $PSScriptRoot 'board\store.js') list cards | ForEach-Object { ConvertFrom-Json $_ }
    if ($LASTEXITCODE) { throw 'Could not read the board.' }
}
foreach ($c in $cards) {
    $row = Get-CardRow $c.data $c.id
    if (-not $row) { continue }
    $at = $lines.FindIndex([Predicate[string]] { param($l) $l.StartsWith($row.Key) })
    if ($at -lt 0) { $rows += $row; continue }
    $line = Update-LogLine $lines[$at] $row
    if ($line -cne $lines[$at]) { $lines[$at] = $line; $updated++ }
}
if (-not $rows -and -not $updated) { 'Nothing to change.'; return }

$rows = @($rows | Sort-Object At)
if ($rows) { $lines.InsertRange($last + 1, [string[]]$rows.Line) }
if ($PSCmdlet.ShouldProcess($Doc, "add $($rows.Count) rows, update $updated")) {
    [IO.File]::WriteAllText($Doc, ($lines -join $nl), [Text.UTF8Encoding]::new($false))
}
"New rows: $($rows.Count), updated: $updated"
$waits = @($rows | Where-Object { $null -ne $_.Wait } | Sort-Object Wait -Descending | Select-Object -First 5)
if ($waits) { 'Longest waits:'; $waits | ForEach-Object { '  {0}  {1}' -f $_.WaitText, $_.Task } }
