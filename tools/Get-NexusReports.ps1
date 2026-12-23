<#
.SYNOPSIS
    Finds new comments and bug reports on the mods' Nexus pages and queues them in docs/reports/.

.DESCRIPTION
    Nexus has no API for a mod's Posts and Bugs tabs and answers plain HTTP with 403, so the reading
    happens in a browser and this script does the rest:
      1. In the built-in browser, on any www.nexusmods.com page, run tools/nexus/Read-NexusPage.js
         (paste the whole file as javascript_tool code). It returns one JSON string for every mod in its list.
      2. Save that string to a file and run:  tools/Get-NexusReports.ps1 -Snapshot <file>

    Every comment, bug report and bug reply gets a key (comment:<id>, bug:<id>, bugreply:<id>). Keys
    already in the mod's inbox.json are skipped; new ones are added there and get an entry in its
    inbox.md. Bug reports are queued as 'to-check'; comments and bug replies as 'to-read'
    (the daily task promotes a comment to 'to-check' when it describes a bug, and fills in the Check line). The owner's own posts
    are recorded as seen without an entry.

    Spyro's inbox is docs/reports/inbox.md, every other mod's docs/reports/<key>/inbox.md. They are
    gitignored, so only the main checkout has them. -StateDir overrides docs/reports.
    A summary of the run, with the new items, is written to build/reports/last-run.json.
    A page that could not be read in full gets a last line 'NOT READ ...'; the script fails only if every page has one.

.PARAMETER Snapshot
    The JSON returned by Read-NexusPage.js.

.PARAMETER Baseline
    First run: record every comment and bug reply in the snapshot as seen without an inbox entry, and
    queue only its bug reports still open (New issue, Being looked at, Needs more info, Known issue). The
    snapshot only reaches back the DAYS set in Read-NexusPage.js. A closed bug report is never queued.

.PARAMETER Owner
    The mod author's Nexus name; their posts are never queued.

.EXAMPLE
    tools/Get-NexusReports.ps1 -Snapshot build/reports/snapshot.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Snapshot,
    [string] $StateDir,
    [switch] $Baseline,
    [string] $Owner = 'celvro'
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $StateDir) { $StateDir = Join-Path $repoRoot 'docs\reports' }
$buildDir = Join-Path $repoRoot 'build\reports'
$utf8 = [Text.UTF8Encoding]::new($false)
if (-not (Test-Path $buildDir)) { New-Item -ItemType Directory -Path $buildDir | Out-Null }

function Read-Json([string] $path) {
    $raw = [IO.File]::ReadAllText((Resolve-Path $path), [Text.Encoding]::UTF8).Trim()
    # javascript_tool hands back the string JSON-quoted; accept either form.
    if ($raw.StartsWith('"')) { $raw = $raw | ConvertFrom-Json }
    return $raw | ConvertFrom-Json
}

$snap = Read-Json $Snapshot
if (-not $snap.mods) { throw "Snapshot $Snapshot has no mods: the page read failed." }
$openStatuses = 'New issue', 'Being looked at', 'Needs more info', 'Known issue'
$now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
$allNew = [Collections.Generic.List[object]]::new()
$failures = [Collections.Generic.List[string]]::new()

function Add-Item([hashtable] $h) {
    if ($known[$h.key]) { return }
    $h.firstSeen = $now; $h.mod = $mod.name
    $o = [pscustomobject]$h
    $items.Add($o)
    $known[$h.key] = $true
    if ($h.queue -ne 'seen') { $new.Add($o) }
}

function Format-Quote([string] $t) {
    if (-not $t) { return '> (no text)' }
    return (($t -split "`n") | ForEach-Object { "> $_".TrimEnd() }) -join "`n"
}

function Format-Entry($i) {
    $date = if ($i.date) { ($i.date -replace 'T', ' ' -replace '(:\d\d)(\.\d+)?Z$', '$1') + ' UTC' } else { '?' }
    $lines = [Collections.Generic.List[string]]::new()
    switch ($i.kind) {
        'bug' {
            $lines.Add("### Bug $($i.id): $($i.title)  ``$($i.queue)``")
            $lines.Add("- $($i.author), $date. Nexus status: $($i.status). Version: $($i.version)")
        }
        'bugreply' {
            $lines.Add("### Reply on bug $($i.bugId) ($($i.title))  ``$($i.queue)``")
            $lines.Add("- $($i.author), $date. Bug status: $($i.status)")
        }
        default {
            $head = if ($i.parentId) { "Reply to $($i.parentAuthor) (comment $($i.parentId))" } else { 'Comment' }
            $lines.Add("### $head, comment $($i.id)  ``$($i.queue)``")
            $lines.Add("- $($i.author), $date")
        }
    }
    $lines.Add("- Link: $($i.url)")
    $lines.Add('')
    $lines.Add((Format-Quote $i.text))
    $lines.Add('')
    if ($i.queue -eq 'to-check') {
        $lines.Add('- Check: ')
        $lines.Add('')
    }
    return $lines -join "`n"
}

foreach ($mod in $snap.mods) {
    if (@($mod.errors).Count) { $failures.Add("$($mod.name): $(@($mod.errors) -join '; ')") }
    elseif (-not $mod.read.comments) { $failures.Add("$($mod.name): no comments on the page") }

    $modDir = if ($mod.key -eq 'spyro') { $StateDir } else { Join-Path $StateDir $mod.key }
    if (-not (Test-Path $modDir)) { New-Item -ItemType Directory -Path $modDir | Out-Null }
    $statePath = Join-Path $modDir 'inbox.json'
    $mdPath = Join-Path $modDir 'inbox.md'

    $state = if (Test-Path $statePath) { Read-Json $statePath } else { [pscustomobject]@{ items = @() } }
    $items = [Collections.Generic.List[object]]::new()
    foreach ($i in @($state.items)) { if ($i) { $items.Add($i) } }
    $known = @{}
    foreach ($i in $items) { $known[$i.key] = $true }
    $new = [Collections.Generic.List[object]]::new()

    foreach ($c in @($mod.comments)) {
        if (-not $c) { continue }
        $queue = if ($Baseline -or $c.author -eq $Owner) { 'seen' } else { 'to-read' }
        Add-Item @{
            key = "comment:$($c.id)"; kind = 'comment'; id = $c.id; parentId = $c.parentId
            parentAuthor = $c.parentAuthor
            author = $c.author; date = $c.date; url = $c.url; text = $c.text; queue = $queue
        }
    }

    foreach ($b in @($mod.bugs)) {
        if (-not $b) { continue }
        $open = $openStatuses -contains $b.status
        $queue = if ($b.author -eq $Owner -or -not $open) { 'seen' } else { 'to-check' }
        Add-Item @{
            key = "bug:$($b.id)"; kind = 'bug'; id = $b.id; title = $b.title; status = $b.status
            version = $b.version; author = $b.author; date = $b.date; url = $b.url; text = $b.text; queue = $queue
        }
        foreach ($r in @($b.replies)) {
            if (-not $r) { continue }
            $rq = if ($Baseline -or $r.author -eq $Owner) { 'seen' } else { 'to-read' }
            Add-Item @{
                key = "bugreply:$($r.id)"; kind = 'bugreply'; id = $r.id; bugId = $b.id; title = $b.title
                status = $b.status; author = $r.author; date = $r.date; url = $b.url; text = $r.text; queue = $rq
            }
        }
    }

    if (-not (Test-Path $mdPath)) {
        $header = @(
            "# Nexus inbox: $($mod.name)",
            '',
            'New posts and bug reports from the mod''s Nexus page (Posts and Bugs tabs), appended by',
            '`tools/Get-NexusReports.ps1` (once a day by the "Nexus reports" scheduled task). Newest run last.',
            'Queue states: `to-check` (a bug; its Check line names the known issue or the session checking it), `to-read`,',
            'then edit to `testing`, `fixed`, `answered` or `no-action` as it is handled. The seen-list is',
            '`inbox.json` next to this file; never edit keys there by hand.',
            ''
        ) -join "`n"
        [IO.File]::WriteAllText($mdPath, (($header + "`n") -replace "`r?`n", "`r`n"), $utf8)
    }

    if ($new.Count) {
        $order = @{ bug = 0; bugreply = 1; comment = 2 }
        $sorted = $new | Sort-Object @{ e = { $order[$_.kind] } }, @{ e = { $_.date } }
        $block = "## Run $now`n`n" + (($sorted | ForEach-Object { Format-Entry $_ }) -join "`n") + "`n"
        [IO.File]::AppendAllText($mdPath, ($block -replace "`r?`n", "`r`n"), $utf8)
    }

    $out = [pscustomobject]@{ fetchedAt = $snap.fetchedAt; items = $items }
    [IO.File]::WriteAllText($statePath, ($out | ConvertTo-Json -Depth 6), $utf8)
    $allNew.AddRange($new)
}

$counts = @{
    comments = @($allNew | Where-Object kind -eq 'comment').Count
    bugs     = @($allNew | Where-Object kind -eq 'bug').Count
    replies  = @($allNew | Where-Object kind -eq 'bugreply').Count
}
$summary = [pscustomobject]@{ ranAt = $now; snapshot = (Resolve-Path $Snapshot).Path; new = $allNew; counts = $counts }
[IO.File]::WriteAllText((Join-Path $buildDir 'last-run.json'), ($summary | ConvertTo-Json -Depth 6), $utf8)

foreach ($i in $allNew) {
    $label = switch ($i.kind) { 'bug' { "BUG $($i.id) [$($i.queue)] $($i.title)" } 'bugreply' { "REPLY on bug $($i.bugId)" } default { "COMMENT $($i.id)" } }
    "$($i.mod): $label  by $($i.author)  $($i.date)"
}
"NEW comments=$($counts.comments) bugs=$($counts.bugs) replies=$($counts.replies)"
if ($failures.Count) { "NOT READ $($failures -join ' | ')" }
if ($failures.Count -ge @($snap.mods).Count) { throw 'No page could be read in full.' }
