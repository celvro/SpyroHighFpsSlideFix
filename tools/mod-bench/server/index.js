#!/usr/bin/env node
// mod-bench: a local MCP server (stdio, no dependencies) for the Mod bug board.
// It starts Claude Code background tasks in two repos and runs a fixed list of their scripts.
"use strict";
const { spawn } = require("node:child_process");
const fs = require("node:fs"), os = require("node:os"), path = require("node:path");
const VERSION = "1.4.0", WIN = process.platform === "win32";
const env = k => { const v = (process.env[k] || "").trim(); return v.startsWith("${") ? "" : v; };
const REPOS = {
  spyro: env("SPYRO_DIR") || path.join(os.homedir(), "code", "SpyroFpsFixes"),
  quickslots: env("QUICKSLOTS_DIR") || path.join(os.homedir(), "code", "QuickSlotsPlus"),
};
const GAMES = { spyro: ["Spyro-Win64-Shipping.exe"], quickslots: ["Subnautica.exe", "SubnauticaZero.exe"] };
// The nexus agent may change a page, but only after a yes to that exact change; every other task publishes nothing.
const rules = agent => "Started from the Mod bug board. Rules for this task: follow the repo's CLAUDE.md. " + (agent === "nexus"
  ? "Don't push, open a pull request or publish a release. Change a Nexus page or post there only after I approve that exact change in this session. "
  : "Don't push, open a pull request, publish, upload or post anything. ") + "Don't close, restart or take over a game without asking me first. If you need a decision, stop and ask.\n\n";
// What a caller may pick for a task; left out, the user's own default applies.
const MODELS = ["haiku", "sonnet", "opus", "fable"], EFFORTS = ["low", "medium", "high"];
const LEVEL = /^LS[123]\d\d$/, NAME = /^[A-Za-z0-9-]{1,60}$/;

// The only scripts that can run. arg: the one value a caller may add, checked against its pattern. game: refused while the
// game is open. queues: only adds to the game test queue, whose coordinator owns the game and may be started by the script.
const ACTIONS = {
  "spyro-rules": { repo: "spyro", title: "Check Spyro rules and offline tests", file: "tools/Test-Rules.ps1", args: [] },
  "spyro-coverage": { repo: "spyro", title: "Refresh the coverage report", file: "tools/Get-Coverage.ps1", args: [] },
  "spyro-defeats": { repo: "spyro", title: "Refresh the defeat matrix", file: "tools/Get-DefeatMatrix.ps1", args: [] },
  "spyro-queue": { repo: "spyro", title: "Show the game test queue", file: "tools/Request-GameTest.ps1", args: ["-Status"] },
  "spyro-triage": { repo: "spyro", title: "Triage a level offline", file: "tools/Triage-Offline.ps1", args: [], arg: { flag: "-Level", re: LEVEL, hint: "a level such as LS311" } },
  "spyro-timers": { repo: "spyro", title: "Scan for native frame-counted timers", file: "tools/Scan-NativeTimers.ps1", args: [] },
  "spyro-regression": { repo: "spyro", title: "Queue one regression check", file: "tools/Queue-Regressions.ps1", args: [], arg: { flag: "-Only", re: NAME, hint: "an entry name such as rams" }, queues: true },
  "spyro-killrun": { repo: "spyro", title: "Queue a 30 FPS kill run", file: "tools/Queue-KillRuns.ps1", args: [], arg: { flag: "-Levels", re: LEVEL, hint: "a level such as LS311" }, queues: true },
  "spyro-play": { repo: "spyro", title: "Start the game in a level", file: "tools/Start-HandSession.ps1", args: [], arg: { flag: "-Level", re: LEVEL, hint: "a level such as LS204" }, queues: true },
  "spyro-record": { repo: "spyro", title: "Record a take", file: "tools/Start-HandSession.ps1", args: [], arg: { flag: "-Take", re: NAME, hint: "a take such as wall-slide, or a level such as LS320" }, queues: true },
  "qsp-status": { repo: "quickslots", title: "Is Subnautica running?", file: "tools/Game.ps1", args: ["Status"] },
  "qsp-checks": { repo: "quickslots", title: "Run the QuickSlots+ release checks", file: "tools/Test-Release.ps1", args: [] },
  "qsp-deps": { repo: "quickslots", title: "Check for a newer Nautilus", file: "tools/Update-Deps.ps1", args: [] },
  "qsp-selftest": { repo: "quickslots", title: "Run one in-game self-test", file: "tools/Run-SelfTest.ps1", args: [], arg: { flag: "-Only", re: NAME, hint: "a test name such as WheelVehicles" }, game: true },
};

// The roles a repo defines, one file each.
const agents = cwd => { try { return fs.readdirSync(path.join(cwd, ".claude", "agents")).filter(f => f.endsWith(".md")).map(f => f.slice(0, -3)); } catch { return []; } };
const clean = s => s.replace(/\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07]*(\x07|\x1b\\)/g, "").replace(/\r(?!\n)/g, "\n");
const fail = m => { const e = new Error(m); e.expected = true; throw e; };
const own = (o, k) => (Object.prototype.hasOwnProperty.call(o, k) ? o[k] : undefined);

function run(cmd, args, opts = {}) {
  return new Promise((res, rej) => {
    let out = "", err = "", done = false;
    const p = spawn(cmd, args, { cwd: opts.cwd, windowsHide: true, shell: false, stdio: ["ignore", "pipe", "pipe"] });
    const end = (f, v) => { if (!done) { done = true; clearTimeout(t); f(v); } };
    const t = setTimeout(() => { p.kill(); end(rej, new Error("Timed out waiting for " + path.basename(cmd))); }, opts.timeout || 60000);
    p.stdout.on("data", d => { out += d; }); p.stderr.on("data", d => { err += d; });
    p.on("error", e => end(rej, e));
    p.on("exit", code => setTimeout(() => end(res, { code, out: clean(out), err: clean(err) }), 150));
  });
}

// Claude Code is started without a shell, so nothing in a prompt can run as a command.
function findClaude() {
  const set = env("CLAUDE_PATH");
  const list = set ? [set] : [];
  if (!set) {
    const names = WIN ? ["claude.exe"] : ["claude"];
    list.push(...names.map(n => path.join(os.homedir(), ".local", "bin", n)));
    for (const d of (process.env.PATH || process.env.Path || "").split(path.delimiter)) if (d) list.push(...names.map(n => path.join(d, n)));
    const npm = path.join(process.env.APPDATA || "", "npm", "node_modules", "@anthropic-ai", "claude-code");
    if (WIN) list.push(path.join(npm, "bin", "claude.exe"), path.join(npm, "cli.js"));
  }
  const f = list.find(x => { try { return fs.statSync(x).isFile(); } catch { return false; } });
  if (!f) fail("Claude Code wasn't found. Set the path to claude.exe in this extension's settings.");
  if (/\.(cmd|bat|ps1)$/i.test(f)) fail("Set the path to claude.exe, not a .cmd or .ps1 file.");
  return /\.js$/i.test(f) ? { cmd: "node", pre: [f] } : { cmd: f, pre: [] };
}
const claude = (args, opts) => { const c = findClaude(); return run(c.cmd, [...c.pre, ...args], opts); };
const repoDir = r => { const d = own(REPOS, r); if (!d) fail("Unknown repo. Use spyro or quickslots."); if (!fs.existsSync(d)) fail("Folder not found: " + d + ". Set it in this extension's settings."); return d; };

const scripts = new Map(); let seq = 0;
const inside = cwd => { const n = s => path.resolve(s).toLowerCase(); return Object.values(REPOS).some(d => n(cwd || "/") === n(d) || n(cwd || "/").startsWith(n(d) + path.sep)); };

async function sessions() {
  const r = await claude(["agents", "--json", "--all"], { timeout: 45000 });
  if (r.code) fail("Claude Code couldn't list its tasks: " + (r.err || r.out).trim().slice(0, 400));
  let a; try { a = JSON.parse(r.out.slice(r.out.indexOf("["))); } catch { fail("Claude Code's task list couldn't be read. It may need an update."); }
  return a.filter(s => s.kind === "background" && s.id && inside(s.cwd)).map(s => ({
    id: String(s.id), kind: "task", name: s.name || "", state: s.state || "working", waitingFor: s.waitingFor || "", startedAt: s.startedAt || 0 }));
}
const scriptRow = s => ({ id: s.id, kind: "script", name: s.name, state: s.state, waitingFor: "", startedAt: s.startedAt, tail: s.out.slice(-1500) });

async function openGames(repo) {
  if (!WIN) return [];
  const r = await run("tasklist", ["/FO", "CSV", "/NH"], { timeout: 15000 });
  return GAMES[repo].filter(g => r.out.toLowerCase().includes('"' + g.toLowerCase() + '"'));
}

// The session task list (tools/tasks.js in the Spyro repo). The script does the work, so a change to the list needs no new extension.
const TASK_STATUS = ["todo", "working", "waiting", "review", "done", "dropped"];
async function tasks(...args) {
  const file = path.join(repoDir("spyro"), "tools", "tasks.js");
  if (!fs.existsSync(file)) fail("Script not found: " + file);
  const r = await run("node", [file, ...args], { cwd: REPOS.spyro, timeout: 30000 });
  if (r.code) fail(r.err.trim().slice(0, 300) || "The task list didn't answer.");
  return r.out.trim();
}

const TOOLS = {
  list_tasks: {
    description: "Lists the sessions' task list: id, title, status, next action, model, effort, merged, expected end, PC only.", ro: true, props: {},
    async run() { return { tasks: JSON.parse(await tasks("list", "--json")) }; } },
  set_task: {
    description: "Sets the status of one task in the sessions' task list.", props: { id: { type: "string" }, status: { type: "string", enum: TASK_STATUS } }, req: ["id", "status"],
    async run({ id, status }) {
      if (typeof id !== "string" || !/^T-\d+$/.test(id)) fail("The id looks like T-12.");
      if (!TASK_STATUS.includes(status)) fail("Unknown status. Use " + TASK_STATUS.join(", ") + ".");
      return { task: await tasks("set", id, "--status", status) };
    } },
  list_actions: {
    description: "Lists the scripts run_script can run, which ones use the game, the agents start_task can start, and the folders in use.", ro: true, props: {},
    async run() { return { version: VERSION, models: MODELS, efforts: EFFORTS, agents: Object.fromEntries(Object.entries(REPOS).map(([r, d]) => [r, agents(d)])), repos: REPOS, actions: Object.entries(ACTIONS).map(([id, a]) => ({ id, title: a.title, repo: a.repo, usesGame: !!(a.game || a.queues), argument: a.arg ? a.arg.hint : "" })) }; } },
  start_task: {
    description: "Starts a Claude Code background task on this computer, in the Spyro or QuickSlots+ repo, in Auto permission mode, on the given model and effort, as the given agent (a role from the repo's .claude/agents). It keeps running after this call. Follow it with list_runs.",
    props: { repo: { type: "string", enum: Object.keys(REPOS) }, name: { type: "string", description: "Short label, shown in the task list" }, prompt: { type: "string" },
      model: { type: "string", enum: MODELS }, effort: { type: "string", enum: EFFORTS }, agent: { type: "string", description: "One of list_actions' agents for that repo" } }, req: ["repo", "name", "prompt"],
    async run({ repo, name, prompt, model, effort, agent }) {
      const cwd = repoDir(repo);
      if (typeof prompt !== "string" || !prompt.trim() || prompt.length > 12000) fail("The prompt must be 1 to 12,000 characters.");
      if (model !== undefined && !MODELS.includes(model)) fail("Unknown model. Use " + MODELS.join(", ") + ".");
      if (effort !== undefined && !EFFORTS.includes(effort)) fail("Unknown effort. Use " + EFFORTS.join(", ") + ".");
      if (agent !== undefined && !agents(cwd).includes(agent)) fail("That repo has no agent with this name. It has: " + (agents(cwd).join(", ") || "none") + ".");
      // Nexus refuses every browser but the player's own Chrome.
      const role = [...(agent ? ["--agent", agent] : []), ...(agent === "nexus" ? ["--chrome"] : [])];
      const pick = [...(model ? ["--model", model] : []), ...(effort ? ["--effort", effort] : [])];
      const label = String(name || "").replace(/[^\w .,:'()+\[\]-]/g, "").replace(/^[-\s]+/, "").slice(0, 90) || "Board task";
      const r = await claude(["--bg", "--name", label, "--permission-mode", "auto", ...role, ...pick, rules(agent) + prompt], { cwd, timeout: 90000 });
      const text = (r.out + "\n" + r.err).trim();
      if (r.code) fail(/not trusted/i.test(text) ? "Claude Code doesn't trust this folder yet. Run claude once in " + cwd + " and accept, then try again." : "Claude Code didn't start: " + text.slice(0, 500));
      return { started: true, name: label, message: text.slice(0, 600) };
    } },
  run_script: {
    description: "Runs one approved repo script by id (see list_actions). Returns at once; follow it with list_runs and run_log. Scripts that use the game refuse while the game is open, unless force is true. Ask the user before setting force.",
    props: { action: { type: "string", enum: Object.keys(ACTIONS) }, argument: { type: "string" }, force: { type: "boolean" } }, req: ["action"],
    async run({ action, argument, force }) {
      const a = own(ACTIONS, action); if (!a) fail("That script isn't on the approved list.");
      const cwd = repoDir(a.repo), file = path.join(cwd, ...a.file.split("/"));
      if (!fs.existsSync(file)) fail("Script not found: " + file);
      const args = [...a.args];
      if (a.arg) { if (typeof argument !== "string" || !a.arg.re.test(argument)) fail("This script needs " + a.arg.hint + "."); args.push(a.arg.flag, argument); }
      else if (argument) fail("This script takes no argument.");
      if (a.game && force !== true) { const g = await openGames(a.repo); if (g.length) fail("GAME_OPEN: " + g.join(", ") + " is running. Close it, or run with force."); }
      const name = a.title + (a.arg ? " " + argument : "");
      if ([...scripts.values()].some(s => s.state === "working" && s.action === action && (!a.queues || s.name === name))) fail("That script is already running.");
      const s = { id: "s" + Date.now().toString(36) + (++seq), action, name, state: "working", startedAt: Date.now(), out: "" };
      const p = spawn(WIN ? "powershell.exe" : "powershell", ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", file, ...args], { cwd, windowsHide: true, shell: false, stdio: ["ignore", "pipe", "pipe"] });
      s.proc = p; const add = d => { s.out = (s.out + clean(String(d))).slice(-60000); };
      p.stdout.on("data", add); p.stderr.on("data", add);
      p.on("error", e => { s.state = "failed"; add("\n" + e.message); });
      p.on("exit", c => { if (s.state === "working") s.state = c === 0 ? "done" : "failed"; add("\nExit code " + c); });
      scripts.set(s.id, s);
      const old = [...scripts.values()].filter(x => x.state !== "working"); while (old.length > 30) scripts.delete(old.shift().id);
      return { started: true, id: s.id, name: s.name };
    } },
  list_runs: {
    description: "Lists background Claude Code tasks in the two repos and scripts started here, with their state: working, blocked, done, failed or stopped.", ro: true, props: {},
    async run() { let t = [], note = ""; try { t = await sessions(); } catch (e) { note = e.message; } return { runs: [...scripts.values()].map(scriptRow).concat(t).sort((a, b) => b.startedAt - a.startedAt).slice(0, 40), note }; } },
  run_log: {
    description: "Returns the end of the output of one task or script.", ro: true, props: { id: { type: "string" } }, req: ["id"],
    async run({ id }) {
      if (scripts.has(id)) return { id, log: scripts.get(id).out.slice(-8000) };
      if (!(await sessions()).some(s => s.id === id)) fail("No such run.");
      const r = await claude(["logs", id]); return { id, log: (r.out || r.err).slice(-8000) };
    } },
  stop_run: {
    description: "Stops one task or script listed by list_runs.", props: { id: { type: "string" } }, req: ["id"],
    async run({ id }) {
      if (scripts.has(id)) { const s = scripts.get(id); if (s.state === "working") { s.state = "stopped"; if (WIN && !ACTIONS[s.action].queues) await run("taskkill", ["/PID", String(s.proc.pid), "/T", "/F"]); else s.proc.kill(); } return { id, state: s.state }; }
      if (!(await sessions()).some(s => s.id === id)) fail("No such run.");
      const r = await claude(["stop", id]); if (r.code) fail("Couldn't stop it: " + (r.err || r.out).trim().slice(0, 300)); return { id, state: "stopped" };
    } },
};

const send = m => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...m }) + "\n");
async function handle(m) {
  const { id, method, params = {} } = m; if (id === undefined) return;
  if (method === "initialize") return send({ id, result: { protocolVersion: params.protocolVersion || "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "mod-bench", version: VERSION } } });
  if (method === "ping") return send({ id, result: {} });
  if (method === "tools/list") return send({ id, result: { tools: Object.entries(TOOLS).map(([name, t]) => ({ name, description: t.description,
    inputSchema: { type: "object", properties: t.props, required: t.req || [], additionalProperties: false },
    annotations: { readOnlyHint: !!t.ro, destructiveHint: name === "stop_run", openWorldHint: false } })) } });
  if (method === "tools/call") {
    const t = own(TOOLS, params.name); if (!t) return send({ id, error: { code: -32602, message: "Unknown tool" } });
    try { const r = await t.run(params.arguments || {}); return send({ id, result: { content: [{ type: "text", text: JSON.stringify(r) }], structuredContent: r } }); }
    catch (e) { if (!e.expected) process.stderr.write(String(e.stack) + "\n"); return send({ id, result: { isError: true, content: [{ type: "text", text: e.message }] } }); }
  }
  send({ id, error: { code: -32601, message: "Method not found" } });
}
let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", d => { buf += d; let i; while ((i = buf.indexOf("\n")) >= 0) { const l = buf.slice(0, i).trim(); buf = buf.slice(i + 1); if (l) { let m; try { m = JSON.parse(l); } catch { send({ id: null, error: { code: -32700, message: "Parse error" } }); continue; } handle(m); } } });
process.stdin.on("end", () => process.exit(0));
