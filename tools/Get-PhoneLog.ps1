<#
Appends the Mod bug board's cards that are missing from the log table in docs/phone-workflow.md.

Usage:  tools\Get-PhoneLog.ps1 [-CardsDir <dir>] [-Doc <file>] [-WhatIf]

The board's database can only be read through the claude-artifacts tools, so a session first saves the collection:
  ArtifactData list, url <board>, collection cards, out_dir <dir>   (writes <dir>\cards\<id>.json)
and passes <dir> (default build\phonelog) here.

Per card: date = day of `sent` (else `last`), task = `act`, wait = `sent` to the card's `upd` (the board keeps only the
newest `upd`, so this is the whole job, not the wait for the first "working"), result = `state`.
A card is skipped when it was never sent/pressed, is still working or needs the player, or when the table already has a row with its date and task.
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

$text = Get-Content -LiteralPath $Doc -Raw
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
    $c = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json
    $sent = Get-Stamp $(if ($c.sent) { $c.sent } else { $c.last })
    if (-not $sent -or -not $c.act -or $c.state -in 'working', 'needs') { continue }
    $date = $sent.ToString('yyyy-MM-dd')
    $task = (([string]$c.act) -replace '\|', '/') + " ($($f.BaseName))"
    if ($existing | Where-Object { $_ -like "| $date | $task |*" }) { continue }
    $upd = Get-Stamp $c.upd
    $wait = if ($c.sent -and $upd -and $upd -ge $sent) { Format-Span ($upd - $sent) } else { 'not recorded' }
    $state = if ($c.state -and $c.done) { "$($c.state), done" } elseif ($c.state) { $c.state } elseif ($c.done) { 'done' } else { 'no state' }
    $rows += [pscustomobject]@{
        At   = $sent
        Wait = if ($upd -and $c.sent) { ($upd - $sent) } else { $null }
        Task = $task; Id = $f.BaseName
        Line = "| $date | $task | board | - | - | $wait, press to latest upd | $state; from the card timestamps, not checked |"
    }
}
$rows = $rows | Sort-Object At
if (-not $rows) { 'Nothing to add.'; return }

$new = @($lines[0..$last]) + @($rows.Line) + @($lines[($last + 1)..($lines.Count - 1)])
if ($PSCmdlet.ShouldProcess($Doc, "append $($rows.Count) rows")) {
    [IO.File]::WriteAllText($Doc, ($new -join $nl), [Text.UTF8Encoding]::new($false))
}
"Added $($rows.Count) rows. Longest waits:"
$rows | Where-Object Wait | Sort-Object Wait -Descending | Select-Object -First 5 |
    ForEach-Object { '  {0}  {1}' -f (Format-Span $_.Wait), $_.Task }
