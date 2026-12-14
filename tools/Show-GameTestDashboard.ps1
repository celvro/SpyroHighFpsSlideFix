<#
.SYNOPSIS
    A live web page of the game test coordinator: slots, the queue in serving order, recent results.

.DESCRIPTION
    Serves http://localhost:<Port>/ (the page) and /api (the same data as JSON), read fresh from the main
    checkout's build\gametest\ on every request, so it needs nothing from the coordinator and can run
    whether or not the coordinator does. Read-only: it never touches the queue, pause or stop files.
    Open it in a browser, or in the Claude app's browser pane (.claude\launch.json "gametest-dashboard").
    Ctrl-C stops it.

.PARAMETER Port
    Default 8765. Listens on localhost only.

.PARAMETER Recent
    How many finished tests to list (newest first). Default 30.

.PARAMETER CoverageMaxAge
    Minutes before the coverage report is regenerated in the background (tools\Get-Coverage.ps1, ~15 s).
    Default 30.

    The page's top section is progress towards the goal in docs\roadmap.md (every framerate plays like 30
    FPS): coverage at 30 and a high cap, fixes with a regression take, the roadmap's open items (next steps
    per area), the coverage report's "record next" levels, and the defeat matrix (enemies, bosses and
    minigames defeated or finished at both caps, tools\Get-DefeatMatrix.ps1) with its own "record next".
#>
param([int] $Port = 8765, [int] $Recent = 30, [int] $CoverageMaxAge = 30)

. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

function Get-ScriptName($r) {
    if (-not $r.script) { return '' }
    $leaf = Split-Path -Leaf $r.script
    if ($r.arguments) { $leaf += ' ' + (@($r.arguments) -join ' ') }
    return $leaf
}

# Progress towards the roadmap's goal (docs/roadmap.md "Done" criteria), from files in the main checkout:
#   coverage    build\coverage\coverage.md (tools\Get-Coverage.ps1; regenerated in the background when older
#               than $CoverageMaxAge minutes)
#   regressions tools\regressions.json: fixes with a replay take vs still needing one
#   fixes       FIX_* switches in the fix mod's config.lua
#   open items  docs\roadmap.md, the "Still open" table (the next steps per area)
#   record next the coverage report's "Record next" table (levels with the most gaps)
#   defeats     build\coverage\defeats.json (tools\Get-DefeatMatrix.ps1, ~10 s; regenerated in the background
#               like coverage): enemies, bosses and minigames defeated or finished at both caps, and its
#               "record next" list (docs\defeat-matrix.md)
$script:goalCache = $null; $script:goalAt = [datetime]::MinValue; $script:coverageJob = $null; $script:defeatJob = $null
function Get-GoalData {
    if ($script:goalCache -and ((Get-Date) - $script:goalAt).TotalSeconds -lt 60) { return $script:goalCache }
    $root = $MainRepoRoot
    $covFile = Join-Path $root 'build\coverage\coverage.md'
    $cov = [ordered]@{ generated = $null; entities = $null; levels = $null; groups = @(); next = @(); refreshing = $false }
    $stale = -not (Test-Path $covFile) -or ((Get-Date) - (Get-Item $covFile).LastWriteTime).TotalMinutes -gt $CoverageMaxAge
    if ($stale -and -not ($script:coverageJob -and -not $script:coverageJob.HasExited)) {
        $script:coverageJob = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList @(
            '-NoProfile', '-File', (Join-Path $root 'tools\Get-Coverage.ps1'))
    }
    $cov.refreshing = [bool] ($script:coverageJob -and -not $script:coverageJob.HasExited)
    if (Test-Path $covFile) {
        $section = ''
        foreach ($line in Get-Content $covFile) {
            if ($line -match '^Generated (\S+ \S+)') { $cov.generated = $Matches[1] }
            elseif ($line -match '^## (.+)') { $section = $Matches[1] }
            elseif ($line -match '\*\*Entities\*\*.*?(\d+) of (\d+) covered \((\d+)%\); never (\d+), partial (\d+), measured (\d+), open (\d+), fixed (\d+), explained (\d+)') {
                $cov.entities = [ordered]@{ covered = [int] $Matches[1]; total = [int] $Matches[2]; never = [int] $Matches[4]
                    partial = [int] $Matches[5]; open = [int] $Matches[7]; fixed = [int] $Matches[8]; explained = [int] $Matches[9] }
            }
            elseif ($line -match '\*\*Levels\*\*.*?(\d+) of (\d+)') { $cov.levels = [ordered]@{ done = [int] $Matches[1]; total = [int] $Matches[2] } }
            elseif ($section -eq 'Summary' -and $line -match '^- (\w[\w ]*): (\d+)/(\d+) covered, (\d+) open') {
                $cov.groups += [ordered]@{ name = $Matches[1]; covered = [int] $Matches[2]; total = [int] $Matches[3]; open = [int] $Matches[4] }
            }
            elseif ($section -eq 'Record next' -and $line -match '^\| (LS\d+) \|' -and $cov.next.Count -lt 6) {
                $c = $line.Trim('|').Split('|') | ForEach-Object { $_.Trim() }
                $cov.next += [ordered]@{ level = $c[0]; name = $c[1]; never = $c[2]; partial = $c[3]; open = $c[4]; how = $c[7] }
            }
        }
    }
    $reg = [ordered]@{ withTake = 0; total = 0 }
    try {
        $m = Get-Content (Join-Path $root 'tools\regressions.json') -Raw | ConvertFrom-Json
        $reg.total = @($m.entries).Count; $reg.withTake = @($m.entries | Where-Object { $_.take -and -not $_.needsTake }).Count
    } catch { }
    $fixes = @(Select-String -Path (Join-Path $root 'ue4ss\Mods\HighFpsSlidingAndJumpFix\Scripts\config.lua') -Pattern '^\s*FIX_\w+\s*=').Count
    $open = @(); $inOpen = $false
    foreach ($line in Get-Content (Join-Path $root 'docs\roadmap.md')) {
        if ($line -match '^## Where things stand') { $inOpen = $true; continue }
        if ($inOpen -and $line -match '^## ') { break }
        if ($inOpen -and $line -match '^\| (?!Area|---)') {
            $c = $line.Trim('|').Split('|') | ForEach-Object { $_.Trim() }
            if ($c.Count -ge 3) { $open += [ordered]@{ area = $c[0]; doc = $c[1] -replace '`', ''; left = $c[2] -replace '`', '' } }
        }
    }
    $def = $null
    $defFile = Join-Path $root 'build\coverage\defeats.json'
    $defScript = Join-Path $root 'tools\Get-DefeatMatrix.ps1'
    $defStale = -not (Test-Path $defFile) -or ((Get-Date) - (Get-Item $defFile).LastWriteTime).TotalMinutes -gt $CoverageMaxAge
    if ($defStale -and (Test-Path $defScript) -and -not ($script:defeatJob -and -not $script:defeatJob.HasExited)) {
        $script:defeatJob = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-File', $defScript, '-Quiet')
    }
    if (Test-Path $defFile) {
        try {
            $j = Get-Content $defFile -Raw | ConvertFrom-Json
            $def = [ordered]@{ generated = $j.generated; summary = $j.summary
                refreshing = [bool] ($script:defeatJob -and -not $script:defeatJob.HasExited)
                groups = @(foreach ($k in 'enemy', 'boss', 'minigame', 'fodder') { $c = $j.counts.$k
                    if ($c) { [ordered]@{ kind = $k; both = $c.both; total = $c.total; only30 = $c.only30; onlyHigh = $c.onlyHigh } } })
                next = @($j.next | Select-Object -First 8 | ForEach-Object { [ordered]@{ how = $_.how; level = $_.level; name = $_.name; gaps = $_.gaps; bosses = $_.bosses } }) }
        } catch { }
    }
    $script:goalCache = [ordered]@{ coverage = $cov; regressions = $reg; fixes = $fixes; open = $open; defeats = $def }
    $script:goalAt = Get-Date
    return $script:goalCache
}

function Get-DashboardData {
    $now = Get-Date
    $hb = Get-GameTestCoordinator
    $raw = Read-JsonObject (Get-GameTestPath 'coordinator.json')
    $pauseFile = Get-GameTestPath 'pause'
    $pauseText = if (Test-Path -LiteralPath $pauseFile) { (Get-Content -LiteralPath $pauseFile -Raw) } else { $null }

    $running = @{}
    foreach ($f in Get-ChildItem (Get-GameTestPath 'running') -Filter *.json -ErrorAction SilentlyContinue) {
        try { $running[$f.BaseName] = @{ r = (Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json); since = $f.LastWriteTime } } catch { }
    }
    $slots = foreach ($s in @($raw.slots)) {
        if (-not $s) { continue }
        $cur = if ($s.current -and $running.ContainsKey($s.current)) { $running[$s.current] }
        [ordered]@{
            name = $s.name; current = $s.current; exclusive = [bool] $s.exclusive; highCap = [bool] $s.highCap; frozen = [bool] $s.frozen; phase = $s.phase; placement = $s.placement
            worker = $(if ($cur) { $cur.r.worker }); script = $(if ($cur) { Get-ScriptName $cur.r })
            level = $(if ($cur) { $cur.r.level }); timeout = $(if ($cur) { $cur.r.timeout })
            seconds = $(if ($cur) { [int] ($now - $cur.since).TotalSeconds })
        }
    }

    $queue = @(Get-GameTestQueue) | ForEach-Object {
        $r = $_.Request
        [ordered]@{
            id = $_.Id; priority = $_.Priority; worker = $r.worker; script = Get-ScriptName $r; level = $r.level
            exclusive = [bool] $r.exclusive; highCap = [bool] ($r.PSObject.Properties['highCap'] -and $r.highCap)
            waiting = [int] ($now - $_.File.LastWriteTime).TotalSeconds
        }
    }

    $done = Get-ChildItem (Get-GameTestPath 'done') -Directory -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First $Recent | ForEach-Object {
            $res = Read-JsonObject (Join-Path $_.FullName 'result.json')
            if (-not $res.PSObject.Properties['status']) { return }
            [ordered]@{
                id = $_.Name; worker = $res.worker; script = Get-ScriptName $res; status = $res.status
                exitCode = $res.exitCode; note = $res.note; slot = $res.slot; seconds = $res.seconds
                finished = $_.LastWriteTime.ToString('HH:mm:ss')
            }
        }

    [ordered]@{
        now = $now.ToString('HH:mm:ss')
        coordinator = [ordered]@{
            running = [bool] $hb; pid = $raw.pid; state = $raw.state
            updated = $(if ($raw.updated) { ([datetime] $raw.updated).ToString('HH:mm:ss') })
            paused = [bool] ($pauseText -ne $null); pauseText = $pauseText
            stopping = Test-Path -LiteralPath (Get-GameTestPath 'stop')
        }
        slots = @($slots); queue = @($queue); done = @($done); goal = Get-GoalData
    }
}

$page = @'
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Game test coordinator</title>
<style>
body { font: 13px/1.4 Segoe UI, system-ui, sans-serif; margin: 16px 20px; color: #1d1d1f; background: #fafafa; }
h1 { font-size: 18px; margin: 0 0 4px; } h2 { font-size: 14px; margin: 20px 0 6px; }
.bar { display: flex; gap: 10px; align-items: center; flex-wrap: wrap; }
.pill { padding: 2px 8px; border-radius: 10px; font-size: 12px; background: #e8e8ed; }
.ok { background: #d8f3dc; } .warn { background: #fff3bf; } .bad { background: #ffd6d6; } .info { background: #dbe9ff; }
table { border-collapse: collapse; width: 100%; background: #fff; }
th, td { text-align: left; padding: 4px 8px; border-bottom: 1px solid #eee; vertical-align: top; }
th { font-weight: 600; color: #555; font-size: 12px; } td.num { text-align: right; font-variant-numeric: tabular-nums; }
.muted { color: #888; } code { font-size: 12px; }
.slots { display: grid; grid-template-columns: repeat(auto-fill, minmax(220px, 1fr)); gap: 8px; }
.slot { background: #fff; border: 1px solid #e3e3e8; border-radius: 6px; padding: 8px; }
.slot b { font-size: 14px; } .slot.idle { opacity: .6; }
.cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(190px, 1fr)); gap: 8px; }
.card { background: #fff; border: 1px solid #e3e3e8; border-radius: 6px; padding: 8px 10px; }
.card .big { font-size: 22px; font-weight: 600; } .card .sub { color: #666; font-size: 12px; }
.two { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; } @media (max-width: 900px) { .two { grid-template-columns: 1fr; } }
.prog { height: 4px; background: #eee; border-radius: 2px; margin-top: 6px; } .prog div { height: 4px; background: #4c8bf5; border-radius: 2px; }
</style></head><body>
<h1>Game test coordinator</h1>
<div class="bar" id="status"></div>
<h2>Goal: every framerate plays like 30 FPS</h2>
<div class="cards" id="goal"></div>
<div class="two">
<div><h2>Next steps (roadmap open items)</h2>
<table><thead><tr><th>Area</th><th>What is left</th></tr></thead><tbody id="open"></tbody></table></div>
<div><h2>Record next (most coverage gaps)</h2>
<table><thead><tr><th>Level</th><th>Never</th><th>Partial</th><th>Open</th><th>How</th></tr></thead><tbody id="next"></tbody></table>
<h2>Record next (defeats: bosses first, then most gaps)</h2>
<table><thead><tr><th>Level</th><th>Gaps</th><th>Bosses</th><th>How</th></tr></thead><tbody id="dnext"></tbody></table></div>
</div>
<h2>Slots</h2><div class="slots" id="slots"></div>
<h2 id="qh">Queue</h2>
<table><thead><tr><th>#</th><th>Prio</th><th>Session</th><th>Test</th><th>Level</th><th>Kind</th><th>Waiting</th></tr></thead><tbody id="queue"></tbody></table>
<h2>Recent results</h2>
<table><thead><tr><th>Finished</th><th>Status</th><th>Session</th><th>Test</th><th>Slot</th><th>Time</th><th>Note</th></tr></thead><tbody id="done"></tbody></table>
<script>
const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const dur = s => s == null ? '' : s < 60 ? s + ' s' : s < 3600 ? Math.floor(s/60) + ' min' : (s/3600).toFixed(1) + ' h';
const kind = x => [x.exclusive ? 'exclusive' : '', x.highCap ? 'high cap' : '', x.phase === 'preparing' ? 'loading ahead' : '', x.phase === 'ready' ? 'loaded, waiting' : ''].filter(Boolean).join(', ');
const frz = s => (s.frozen ? ' <span class="pill warn">frozen</span>' : '') + (s.placement === 'copy' ? ' <span class="pill" title="on the copy cores and priority while a high-cap test runs (-CopyAffinity)">pinned aside</span>' : s.placement === 'highcap' ? ' <span class="pill" title="high-cap placement (-HighCapAffinity)">pinned</span>' : '');
const cls = { passed: 'ok', failed: 'bad', crashed: 'bad', hung: 'bad', error: 'bad', timeout: 'warn' };
async function tick() {
  let d;
  try { d = await (await fetch('/api', { cache: 'no-store' })).json(); }
  catch (e) { document.getElementById('status').innerHTML = '<span class="pill bad">dashboard server not answering</span>'; return; }
  const c = d.coordinator;
  document.getElementById('status').innerHTML =
    (c.running ? `<span class="pill ok">coordinator up, pid ${esc(c.pid)}</span>` : '<span class="pill bad">coordinator not running</span>') +
    (c.paused ? `<span class="pill warn" title="${esc(c.pauseText)}">paused${c.pauseText ? ': ' + esc(c.pauseText) : ' (pause file)'}</span>` : '') +
    (c.stopping ? '<span class="pill warn">stopping after current tests</span>' : '') +
    `<span class="pill">${d.queue.length} queued</span><span class="pill">${d.slots.filter(s => s.current).length}/${d.slots.length} slots busy</span>` +
    `<span class="muted">state ${esc(c.state)}, written ${esc(c.updated)}; page ${esc(d.now)}</span>`;
  const g = d.goal, cv = g.coverage, e = cv.entities || {}, pct = (a, b) => b ? Math.round(100 * a / b) : 0;
  const card = (title, big, frac, sub) => `<div class="card"><div class="sub">${title}</div><div class="big">${big}</div>` +
    (frac != null ? `<div class="prog"><div style="width:${frac}%"></div></div>` : '') + `<div class="sub">${sub}</div></div>`;
  document.getElementById('goal').innerHTML =
    card('1. Coverage (30 and high cap)', cv.entities ? `${pct(e.covered, e.total)}%` : '?', cv.entities ? pct(e.covered, e.total) : null,
      cv.entities ? `${e.covered}/${e.total} level entries; ${e.never} never, ${e.partial} partial` : 'no coverage report yet') +
    card('Levels complete', cv.levels ? `${cv.levels.done}/${cv.levels.total}` : '?', cv.levels ? pct(cv.levels.done, cv.levels.total) : null, 'every expected entry measured') +
    card('2. Open divergences', cv.entities ? e.open : '?', null, cv.entities ? `${e.fixed} fixed, ${e.explained} explained` : '') +
    card('3. Fixes with a regression take', `${g.regressions.withTake}/${g.regressions.total}`, pct(g.regressions.withTake, g.regressions.total), `${g.fixes} FIX_* switches in the mod`) +
    `<div class="card"><div class="sub">Coverage by group</div>${(cv.groups || []).map(x =>
      `<div class="sub">${esc(x.name)}: ${x.covered}/${x.total}${x.open ? `, <b>${x.open} open</b>` : ''}</div>`).join('')}
      <div class="sub muted">report ${esc(cv.generated || 'missing')}${cv.refreshing ? ', refreshing' : ''}</div></div>` +
    (g.defeats ? `<div class="card"><div class="sub">1b. Defeated / finished at 30 and high cap</div>` +
      g.defeats.groups.filter(x => x.kind !== 'fodder').map(x => `<div class="sub">${esc(x.kind === 'enemy' ? 'enemies' : x.kind === 'boss' ? 'bosses' : 'minigames')}: <b>${x.both}/${x.total}</b>` +
        (x.only30 || x.onlyHigh ? ` <span class="muted">(${x.only30} at 30 only, ${x.onlyHigh} high only)</span>` : '') + `</div>`).join('') +
      `<div class="prog"><div style="width:${pct(g.defeats.groups[0].both, g.defeats.groups[0].total)}%"></div></div>` +
      `<div class="sub muted">defeats ${esc(g.defeats.generated || '')}${g.defeats.refreshing ? ', refreshing' : ''}</div></div>`
      : `<div class="card"><div class="sub">1b. Defeated / finished</div><div class="sub muted">no defeat matrix yet (tools\\Get-DefeatMatrix.ps1)</div></div>`);
  document.getElementById('dnext').innerHTML = ((g.defeats && g.defeats.next) || []).map(n =>
    `<tr><td><b>${esc(n.level)}</b> ${esc(n.name)}</td><td class="num">${esc(n.gaps)}</td><td class="num">${esc(n.bosses)}</td><td class="muted">${esc(n.how)}</td></tr>`).join('');
  document.getElementById('open').innerHTML = g.open.map(o =>
    `<tr><td><b>${esc(o.area)}</b><br><span class="muted">${esc(o.doc)}</span></td><td>${esc(o.left)}</td></tr>`).join('');
  document.getElementById('next').innerHTML = (cv.next || []).map(n =>
    `<tr><td><b>${esc(n.level)}</b> ${esc(n.name)}</td><td class="num">${esc(n.never)}</td><td class="num">${esc(n.partial)}</td><td class="num">${esc(n.open)}</td><td class="muted">${esc(n.how)}</td></tr>`).join('');
  document.getElementById('slots').innerHTML = d.slots.map(s => s.current
    ? `<div class="slot"><b>${esc(s.name)}</b> <span class="pill info">${esc(kind(s) || 'test')}</span>${frz(s)}<br>${esc(s.worker)}<br><code>${esc(s.script)}</code><br><span class="muted">${esc(s.level)} · ${dur(s.seconds)} of ${dur(s.timeout)}</span>
       <div class="prog"><div style="width:${Math.min(100, 100 * s.seconds / (s.timeout || 600))}%"></div></div></div>`
    : `<div class="slot idle"><b>${esc(s.name)}</b>${frz(s)}<br><span class="muted">idle</span></div>`).join('');
  document.getElementById('qh').textContent = `Queue (${d.queue.length}, serving order)`;
  document.getElementById('queue').innerHTML = d.queue.map((q, i) =>
    `<tr><td class="num">${i + 1}</td><td class="num">${esc(q.priority)}</td><td>${esc(q.worker)}</td><td><code>${esc(q.script)}</code></td><td>${esc(q.level)}</td><td>${esc(kind(q))}</td><td class="num">${dur(q.waiting)}</td></tr>`).join('')
    || '<tr><td colspan="7" class="muted">empty</td></tr>';
  document.getElementById('done').innerHTML = d.done.map(r =>
    `<tr><td>${esc(r.finished)}</td><td><span class="pill ${cls[r.status] || ''}">${esc(r.status)}</span></td><td>${esc(r.worker)}</td><td><code>${esc(r.script)}</code></td><td>${esc(r.slot)}</td><td class="num">${dur(r.seconds)}</td><td class="muted">${esc(r.note)}</td></tr>`).join('');
}
tick(); setInterval(tick, 3000);
</script></body></html>
'@

$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
Write-Output "dashboard on http://localhost:$Port/ (Ctrl-C stops it), reading $GameTestDir"
try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext()
        $res = $ctx.Response
        try {
            if ($ctx.Request.Url.AbsolutePath -eq '/api') {
                $body = Get-DashboardData | ConvertTo-Json -Depth 6 -Compress
                $res.ContentType = 'application/json; charset=utf-8'
            } else {
                $body = $page
                $res.ContentType = 'text/html; charset=utf-8'
            }
            $res.Headers['Cache-Control'] = 'no-store'
        } catch {
            $res.StatusCode = 500; $body = "error: $_"; $res.ContentType = 'text/plain; charset=utf-8'
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes($body)
        $res.ContentLength64 = $bytes.Length
        try { $res.OutputStream.Write($bytes, 0, $bytes.Length) } catch { }
        $res.Close()
    }
} finally { $listener.Stop() }
