# The board's extension (tools\mod-bench) with a stand-in for Claude: a task gets the mode, model, effort and agent asked for, only nexus
# may change a page, and a queueing script starts while the game is open and leaves its coordinator alone when stopped.
$ErrorActionPreference = 'Stop'
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Write-Host 'skipped: no node'; exit 0 }
$repo = Split-Path (Split-Path (Split-Path $PSScriptRoot))
$dir = Join-Path ([IO.Path]::GetTempPath()) ('modbench_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $dir | Out-Null
New-Item -ItemType Directory "$dir\.claude\agents" | Out-Null
'nexus', 'screenshots' | ForEach-Object { [IO.File]::WriteAllText("$dir\.claude\agents\$_.md", 'x') }
$source = [IO.File]::ReadAllText("$repo\tools\mod-bench\server\index.js")
[IO.File]::WriteAllText("$dir\claude.js", 'require("fs").writeFileSync(__dirname + "/args.json", JSON.stringify(process.argv.slice(2)))')
[IO.File]::WriteAllText("$dir\ask.js", @'
const p = require("child_process").spawn(process.execPath, [__dirname + "/server.js"], { stdio: ["pipe", "pipe", "inherit"],
  env: { ...process.env, CLAUDE_PATH: __dirname + "/claude.js", SPYRO_DIR: __dirname } });
p.stdout.once("data", () => p.kill());
p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "start_task",
  arguments: { repo: "spyro", name: "t", prompt: "hello", ...JSON.parse(process.argv[2].replace(/'/g, '"')) } } }) + "\n");
'@)
function Get-Arguments([string] $js, [string] $extra, [int] $last = 8) {
    [IO.File]::WriteAllText("$dir\server.js", $js)
    Remove-Item "$dir\args.json" -ErrorAction SilentlyContinue
    & node "$dir\ask.js" $extra
    if (Test-Path "$dir\args.json") { @([IO.File]::ReadAllText("$dir\args.json") | ConvertFrom-Json | ForEach-Object { $_ })[0..$last] -join ' ' }
}
New-Item -ItemType Directory "$dir\tools" | Out-Null
[IO.File]::WriteAllText("$dir\keep.js", 'require("fs").writeFileSync(__dirname + "/keep.pid", String(process.pid)); setTimeout(() => {}, 30000)')
[IO.File]::WriteAllText("$dir\tools\Queue-KillRuns.ps1", 'param($Levels) Start-Process node -WindowStyle Hidden -ArgumentList "`"$PSScriptRoot\..\keep.js`""; Start-Sleep 30')
[IO.File]::WriteAllText("$dir\queue.js", @'
const fs = require("fs"), p = require("child_process").spawn(process.execPath, [__dirname + "/server.js"], { stdio: ["pipe", "pipe", "inherit"],
  env: { ...process.env, CLAUDE_PATH: __dirname + "/claude.js", SPYRO_DIR: __dirname } });
const wait = ms => new Promise(r => setTimeout(r, ms)), pid = __dirname + "/keep.pid";
let n = 0; const ask = (name, args) => new Promise(r => { p.stdout.once("data", d => r(JSON.parse(d).result));
  p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: ++n, method: "tools/call", params: { name, arguments: args } }) + "\n"); });
(async () => {
  const s = await ask("run_script", { action: "spyro-killrun", argument: "LS102" });
  if (s.isError) { console.log(s.content[0].text); return p.kill(); }
  for (let i = 0; i < 100 && !(fs.existsSync(pid) && fs.readFileSync(pid, "utf8")); i++) await wait(100);
  await ask("stop_run", { id: s.structuredContent.id }); await wait(300);
  const k = Number(fs.readFileSync(pid, "utf8")); try { process.kill(k, 0); process.kill(k); } catch { console.log("stopping the script ended what it started"); }
  p.kill();
})();
'@)
# The game counts as open.
function Test-Queueing([string] $js) {
    Remove-Item "$dir\keep.pid" -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText("$dir\server.js", $js.Replace('if (!WIN) return [];', 'return ["Spyro.exe"];'))
    (& node "$dir\queue.js") -join ' '
}
function Test-Server([string] $js) {
    $a = Get-Arguments $js "{'model':'sonnet','effort':'low'}"
    if ($a -notlike '--bg --name t --permission-mode auto --model sonnet --effort low*') { return "asked for sonnet, low: $a" }
    $a = Get-Arguments $js '{}'
    if ($a -notlike '--bg --name t --permission-mode auto Started*') { return "asked for nothing: $a" }
    if (Get-Arguments $js "{'model':'--add-dir'}") { return 'a model off the list was passed on' }
    $a = Get-Arguments $js "{'agent':'screenshots'}" 99
    if ($a -notlike '--bg --name t --permission-mode auto --agent screenshots Started*upload or post anything*') { return "asked for screenshots: $a" }
    $a = Get-Arguments $js "{'agent':'nexus','model':'opus'}" 99
    if ($a -notlike '*--agent nexus --chrome --model opus Started*only after I approve that exact change*' -or $a -like '*upload or post anything*') { return "asked for nexus: $a" }
    if (Get-Arguments $js "{'agent':'nosuch'}") { return 'an agent the repo does not have was passed on' }
}
# With the game open, two recordings queue side by side, the same one twice does not, and the value reaches the script.
[IO.File]::WriteAllText("$dir\tools\Start-HandSession.ps1", 'param($Level, $Take) Write-Host "take=$Take level=$Level"; Start-Sleep 20')
[IO.File]::WriteAllText("$dir\hand.js", @'
const p = require("child_process").spawn(process.execPath, [__dirname + "/server.js"], { stdio: ["pipe", "pipe", "inherit"], env: { ...process.env, SPYRO_DIR: __dirname } });
let n = 0; const ask = (name, args) => new Promise(r => { p.stdout.once("data", d => r(JSON.parse(d).result));
  p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: ++n, method: "tools/call", params: { name, arguments: args } }) + "\n"); });
(async () => {
  const go = (action, argument) => ask("run_script", { action, argument }), text = r => r.content[0].text;
  const a = await go("spyro-record", "wall-slide"), b = await go("spyro-record", "LS320"), again = await go("spyro-record", "LS320"), c = await go("spyro-play", "LS204");
  for (const r of [a, b, c]) if (r.isError) console.log(text(r));
  if (!again.isError) console.log("the same recording was queued twice");
  if (!(await go("spyro-play", "wall-slide")).isError) console.log("a take was accepted as a level");
  const ids = [a, b, c].map(r => (r.structuredContent || {}).id).filter(Boolean), logs = [];
  for (let i = 0; i < 100; i++) { logs.length = 0; for (const id of ids) logs.push((await ask("run_log", { id })).structuredContent.log); if (logs.every(l => /level=/.test(l))) break; await new Promise(r => setTimeout(r, 100)); }
  if (!logs.join("").includes("take=wall-slide level=") || !logs.join("").includes("take= level=LS204")) console.log("the script got: " + logs.join(" "));
  for (const id of ids) await ask("stop_run", { id });
  p.kill();
})();
'@)
function Test-ByHand([string] $js) {
    [IO.File]::WriteAllText("$dir\server.js", $js.Replace('if (!WIN) return [];', 'return ["Spyro.exe"];'))
    (& node "$dir\hand.js") -join ' '
}
# The task list comes from the repo's own script; an option in place of an id or a status never reaches it.
[IO.File]::WriteAllText("$dir\tools\tasks.js", 'const a = process.argv.slice(2); console.log(a[0] === "list" ? JSON.stringify([{ id: "T-1" }]) : a.join(" "))')
[IO.File]::WriteAllText("$dir\tasklist.js", @'
const p = require("child_process").spawn(process.execPath, [__dirname + "/server.js"], { stdio: ["pipe", "pipe", "inherit"], env: { ...process.env, SPYRO_DIR: __dirname } });
let n = 0; const ask = (name, args) => new Promise(r => { p.stdout.once("data", d => r(JSON.parse(d).result));
  p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: ++n, method: "tools/call", params: { name, arguments: args } }) + "\n"); });
(async () => {
  const l = await ask("list_tasks", {}); if (l.structuredContent?.tasks?.[0]?.id !== "T-1") console.log("list_tasks gave " + l.content[0].text);
  const s = await ask("set_task", { id: "T-1", status: "done" }); if (s.structuredContent?.task !== "set T-1 --status done") console.log("set_task ran " + s.content[0].text);
  if (!(await ask("set_task", { id: "--title", status: "done" })).isError) console.log("an option was taken as an id");
  if (!(await ask("set_task", { id: "T-1", status: "--title" })).isError) console.log("an option was taken as a status");
  p.kill();
})();
'@)
function Test-TaskList([string] $js) {
    [IO.File]::WriteAllText("$dir\server.js", $js)
    (& node "$dir\tasklist.js") -join ' '
}
$failed = 0
try {
    $why = Test-Server $source
    if ($why) { $failed++; Write-Host "FAIL mod-bench: $why" }
    foreach ($b in @('"--permission-mode", "auto", ', ''), @('...pick, ', ''), @('!MODELS.includes(model)', 'false'),
        @('...role, ', ''), @('!agents(cwd).includes(agent)', 'false'), @('rules(agent) + prompt', 'rules() + prompt'), @('["--chrome"]', '[]')) {
        if (-not $source.Contains($b[0])) { $failed++; Write-Host "FAIL mod-bench: PATCH text not found: $($b[0])"; continue }
        if (-not (Test-Server $source.Replace($b[0], $b[1]))) { $failed++; Write-Host "FAIL mod-bench: passes without $($b[0])" }
    }
    $why = Test-Queueing $source
    if ($why) { $failed++; Write-Host "FAIL mod-bench: $why" }
    foreach ($b in @(' && !ACTIONS[s.action].queues', ''), @('hint: "a level such as LS311" }, queues: true', 'hint: "a level such as LS311" }, game: true')) {
        if (-not $source.Contains($b[0])) { $failed++; Write-Host "FAIL mod-bench: PATCH text not found: $($b[0])"; continue }
        if (-not (Test-Queueing $source.Replace($b[0], $b[1]))) { $failed++; Write-Host "FAIL mod-bench: passes without $($b[0])" }
    }
    $why = Test-ByHand $source
    if ($why) { $failed++; Write-Host "FAIL mod-bench: $why" }
    foreach ($b in @('(!a.queues || s.name === name)', 'true'), @('s.action === action && (!a.queues || s.name === name)', 'false'), @('flag: "-Take"', 'flag: "-Level"')) {
        if (-not $source.Contains($b[0])) { $failed++; Write-Host "FAIL mod-bench: PATCH text not found: $($b[0])"; continue }
        if (-not (Test-ByHand $source.Replace($b[0], $b[1]))) { $failed++; Write-Host "FAIL mod-bench: passes with $($b[1])" }
    }
    $why = Test-TaskList $source
    if ($why) { $failed++; Write-Host "FAIL mod-bench: $why" }
    foreach ($b in @('typeof id !== "string" || !/^T-\d+$/.test(id)', 'false'), @('typeof status !== "string" || !/^[a-z]+$/.test(status)', 'false')) {
        if (-not $source.Contains($b[0])) { $failed++; Write-Host "FAIL mod-bench: PATCH text not found: $($b[0])"; continue }
        if (-not (Test-TaskList $source.Replace($b[0], $b[1]))) { $failed++; Write-Host "FAIL mod-bench: passes without $($b[0])" }
    }
} finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "mod-bench: $failed failed"
exit [Math]::Min($failed, 1)
