<#
Appends the Mod bug board's cards that are missing from the log table in docs/phone-workflow.md.

Usage:  tools\Get-PhoneLog.ps1 [-CardsDir <dir>] [-Doc <file>] [-WhatIf]

The board's database can only be read through the claude-artifacts tools, so a session first saves the collection:
  ArtifactData list, url <board>, collection cards, out_dir <dir>   (writes <dir>\cards\<id>.json)
and passes <dir> (default build\phonelog) here.

Per card: date = day of `sent` (else `last`), task = `act`, wait = `sent` (the press) to `first` (when it first went to "working"),
result = `state`, or "done". A card without `first` gives `sent` to its newest `upd`, which is the whole job, and its row says so.
Only cards in "review" or marked done get a row, and only when the table has none with their date and task.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$CardsDir = (Join-Path $PSScriptRoot '..\build\phonelog'),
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
    $date = $sent.ToString('yyyy-MM-dd')
    $task = (([string]$c.act) -replace '\|', '/') + " ($id)"
    $key = "| $date | $task |"
    $state = if ($c.done) { 'done' } else { 'review' }
    [pscustomobject]@{
        At = $sent; Wait = $span; WaitText = $wait; Task = $task; Key = $key
        Line = "$key board | - | - | $wait | $state; from the card timestamps, not checked |"
    }
}

$Doc = (Resolve-Path -LiteralPath $Doc).ProviderPath
$text = Get-Content -LiteralPath $Doc -Raw -Encoding UTF8
$nl = if ($text -match "`r`n") { "`r`n" } else { "`n" }
$lines = $text -split "\r?\n"

# The log table: the header row starting "| Date | Task |".
$head = [array]::FindIndex($lines, [Predicate[string]] { param($l) $l -like '| Date | Task |*' })
if ($head -lt 0) { throw "No log table ('| Date | Task |') in $Doc" }
$last = $head + 1
while ($last + 1 -lt $lines.Count -and $lines[$last + 1] -like '|*') { $last++ }
$existing = $lines[($head + 2)..$last]

$rows = @()
foreach ($f in Get-ChildItem -LiteralPath (Join-Path $CardsDir 'cards') -Filter *.json) {
    $row = Get-CardRow (Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json) $f.BaseName
    if ($row -and -not ($existing | Where-Object { $_.StartsWith($row.Key) })) { $rows += $row }
}
$rows = @($rows | Sort-Object At)
if (-not $rows) { 'Nothing to add.'; return }

$new = [Collections.Generic.List[string]]$lines
$new.InsertRange($last + 1, [string[]]$rows.Line)
if ($PSCmdlet.ShouldProcess($Doc, "append $($rows.Count) rows")) {
    [IO.File]::WriteAllText($Doc, ($new -join $nl), [Text.UTF8Encoding]::new($false))
}
"$($rows.Count) missing rows. Longest waits:"
$rows | Where-Object { $null -ne $_.Wait } | Sort-Object Wait -Descending | Select-Object -First 5 |
    ForEach-Object { '  {0}  {1}' -f $_.WaitText, $_.Task }
