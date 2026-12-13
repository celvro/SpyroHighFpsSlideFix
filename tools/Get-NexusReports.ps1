<#
.SYNOPSIS
    Finds new comments and bug reports on the mod's Nexus page and queues them in docs/reports/.

.DESCRIPTION
    Nexus has no notification for a mod's Posts or Bugs tab, and neither of its APIs serves them (v1 has
    no comment endpoint; v2 GraphQL's comment threads are the new comment system and its bug reports
    are collection bug reports only). The mod page's own widgets do, but Cloudflare answers plain HTTP
    from PowerShell with 403. So reading happens in a browser and this script does the rest:

      1. In the built-in browser, on any www.nexusmods.com page, run tools/nexus/Read-NexusPage.js
         (paste the whole file as javascript_tool code). It returns one JSON string.
      2. Save that string to a file and run:  tools/Get-NexusReports.ps1 -Snapshot <file>

    Every comment, bug report and bug reply gets a key (comment:<id>, bug:<id>, bugreply:<id>). Keys
    already in docs/reports/inbox.json are skipped; new ones are added there and get an entry in
    docs/reports/inbox.md. Bug reports are queued as 'to-triage'; comments and bug replies as 'to-read'
    (the daily task promotes a comment to 'to-triage' when it describes a bug). The owner's own posts
    are recorded as seen without an entry.

    The state is kept in docs/ (tracked), not build/, so worktrees, merges and fresh clones all see the
    same seen-list and nothing is reported twice. -StateDir overrides it.

    Output: one line per new item, then 'NEW comments=<n> bugs=<n> replies=<n>'. The same summary,
    with the new items, is written to build/reports/last-run.json.

.PARAMETER Snapshot
    The JSON returned by Read-NexusPage.js.

.PARAMETER Baseline
    First run: record every comment and every closed bug report as seen without an inbox entry, and
    queue only the bug reports still open (New issue, Being looked at, Need more info, Known issue).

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
foreach ($d in $StateDir, $buildDir) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null } }

$statePath = Join-Path $StateDir 'inbox.json'
$mdPath = Join-Path $StateDir 'inbox.md'

function Read-Json([string] $path) {
    $raw = [IO.File]::ReadAllText((Resolve-Path $path), [Text.Encoding]::UTF8).Trim()
    # javascript_tool hands back the string JSON-quoted; accept either form.
    if ($raw.StartsWith('"')) { $raw = $raw | ConvertFrom-Json }
    return $raw | ConvertFrom-Json
}

$snap = Read-Json $Snapshot
if ($snap.errors -and @($snap.errors).Count) {
    Write-Warning ("Read-NexusPage.js reported: " + (@($snap.errors) -join '; '))
}
if (-not $snap.comments -and -not $snap.bugs) { throw "Snapshot $Snapshot has no comments and no bugs: the page read failed." }

$state = if (Test-Path $statePath) { Read-Json $statePath } else { [pscustomobject]@{ items = @() } }
$items = [Collections.Generic.List[object]]::new()
foreach ($i in @($state.items)) { if ($i) { $items.Add($i) } }
$known = @{}
foreach ($i in $items) { $known[$i.key] = $true }

$openStatuses = 'New issue', 'Being looked at', 'Need more info', 'Known issue'
$now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
$new = [Collections.Generic.List[object]]::new()

function Add-Item([hashtable] $h) {
    if ($known[$h.key]) { return }
    $h.firstSeen = $now
    $o = [pscustomobject]$h
    $items.Add($o)
    $known[$h.key] = $true
    if ($h.queue -ne 'seen') { $new.Add($o) }
}

$commentsById = @{}
foreach ($c in @($snap.comments)) { if ($c) { $commentsById[$c.id] = $c } }

foreach ($c in @($snap.comments)) {
    if (-not $c) { continue }
    $queue = if ($Baseline -or $c.author -eq $Owner) { 'seen' } else { 'to-read' }
    $parent = if ($c.parentId) { $commentsById[$c.parentId] } else { $null }
    Add-Item @{
        key = "comment:$($c.id)"; kind = 'comment'; id = $c.id; parentId = $c.parentId
        parentAuthor = if ($parent) { $parent.author } else { $null }
        author = $c.author; date = $c.date; url = $c.url; text = $c.text; queue = $queue
    }
}

foreach ($b in @($snap.bugs)) {
    if (-not $b) { continue }
    $open = $openStatuses -contains $b.status
    $queue = if ($b.author -eq $Owner -or ($Baseline -and -not $open)) { 'seen' } else { 'to-triage' }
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
    if ($i.queue -eq 'to-triage') {
        $lines.Add('Triage (fill in; "?" = ask the reporter):')
        $lines.Add('- Game / level: ')
        $lines.Add('- FPS cap (and actual FPS): ')
        $lines.Add('- Vsync / external limiter (RTSS, driver): ')
        $lines.Add('- Input device: ')
        $lines.Add('- Mod version: ')
        $lines.Add('- Repro steps: ')
        $lines.Add('- Likely related (findings doc / fix): ')
        $lines.Add('- Suggested test: ')
        $lines.Add('')
    }
    return $lines -join "`n"
}

if (-not (Test-Path $mdPath)) {
    $header = @(
        '# Nexus inbox',
        '',
        'New posts and bug reports from the mod''s Nexus page (Posts and Bugs tabs), appended by',
        '`tools/Get-NexusReports.ps1` (once a day by the "Nexus reports" scheduled task). Newest run last.',
        'Queue states: `to-triage` (a bug to reproduce: fill in the triage fields), `to-read`,',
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

$counts = @{
    comments = @($new | Where-Object kind -eq 'comment').Count
    bugs     = @($new | Where-Object kind -eq 'bug').Count
    replies  = @($new | Where-Object kind -eq 'bugreply').Count
}
$summary = [pscustomobject]@{ ranAt = $now; snapshot = (Resolve-Path $Snapshot).Path; new = $new; counts = $counts }
[IO.File]::WriteAllText((Join-Path $buildDir 'last-run.json'), ($summary | ConvertTo-Json -Depth 6), $utf8)

foreach ($i in $new) {
    $label = switch ($i.kind) { 'bug' { "BUG $($i.id) [$($i.queue)] $($i.title)" } 'bugreply' { "REPLY on bug $($i.bugId)" } default { "COMMENT $($i.id)" } }
    "$label  by $($i.author)  $($i.date)"
}
"NEW comments=$($counts.comments) bugs=$($counts.bugs) replies=$($counts.replies)"
