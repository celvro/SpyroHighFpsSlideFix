# The board's extension (tools\mod-bench) with a stand-in for Claude that writes down its arguments: a task starts in
# Auto mode on the model and effort asked for, and a value off the list never reaches the command line.
$ErrorActionPreference = 'Stop'
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Write-Host 'skipped: no node'; exit 0 }
$repo = Split-Path (Split-Path (Split-Path $PSScriptRoot))
$dir = Join-Path ([IO.Path]::GetTempPath()) ('modbench_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $dir | Out-Null
$source = [IO.File]::ReadAllText("$repo\tools\mod-bench\server\index.js")
[IO.File]::WriteAllText("$dir\claude.js", 'require("fs").writeFileSync(__dirname + "/args.json", JSON.stringify(process.argv.slice(2)))')
[IO.File]::WriteAllText("$dir\ask.js", @'
const p = require("child_process").spawn(process.execPath, [__dirname + "/server.js"], { stdio: ["pipe", "pipe", "inherit"],
  env: { ...process.env, CLAUDE_PATH: __dirname + "/claude.js", SPYRO_DIR: __dirname } });
p.stdout.once("data", () => p.kill());
p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "start_task",
  arguments: { repo: "spyro", name: "t", prompt: "hello", ...JSON.parse(process.argv[2].replace(/'/g, '"')) } } }) + "\n");
'@)
function Get-Arguments([string] $js, [string] $extra) {
    [IO.File]::WriteAllText("$dir\server.js", $js)
    Remove-Item "$dir\args.json" -ErrorAction SilentlyContinue
    & node "$dir\ask.js" $extra
    if (Test-Path "$dir\args.json") { @([IO.File]::ReadAllText("$dir\args.json") | ConvertFrom-Json | ForEach-Object { $_ })[0..8] -join ' ' }
}
function Test-Server([string] $js) {
    $a = Get-Arguments $js "{'model':'sonnet','effort':'low'}"
    if ($a -notlike '--bg --name t --permission-mode auto --model sonnet --effort low*') { return "asked for sonnet, low: $a" }
    $a = Get-Arguments $js '{}'
    if ($a -notlike '--bg --name t --permission-mode auto Started*') { return "asked for nothing: $a" }
    if (Get-Arguments $js "{'model':'--add-dir'}") { return 'a model off the list was passed on' }
}
$failed = 0
try {
    $why = Test-Server $source
    if ($why) { $failed++; Write-Host "FAIL mod-bench: $why" }
    foreach ($b in @('"--permission-mode", "auto", ', ''), @('...pick, ', ''), @('!MODELS.includes(model)', 'false')) {
        if (-not $source.Contains($b[0])) { $failed++; Write-Host "FAIL mod-bench: PATCH text not found: $($b[0])"; continue }
        if (-not (Test-Server $source.Replace($b[0], $b[1]))) { $failed++; Write-Host "FAIL mod-bench: passes without $($b[0])" }
    }
} finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "mod-bench: $failed failed"
exit [Math]::Min($failed, 1)
