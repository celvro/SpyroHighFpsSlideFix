#!/usr/bin/env node
// Usage: node tools/tasks.js <command> [T-id] ["text"] [options]     without an id: this session's open task
// The task list every session writes to: one SQLite file in the main checkout, one row per piece of work.
//   add "title"      a task nobody has started      start "title" | start T-5    begin one, or take over one from the list
//   set [T-5]        change fields                  done [T-5] ["result"]        finished
//   drop [T-5]       not worth tracking             list [--all] [--json]        open tasks, or every one
//   hook             reads a Claude Code hook event on stdin (.claude/settings.json)
// Options: --title x  --status todo|working|waiting|review|done|dropped  --action "next step"  --eta 40m|2h|none
//          --pc yes|no (needs the player at the PC)  --card <board card>  --branch x  --model x  --effort x  --note x
"use strict";
const fs = require("node:fs"), path = require("node:path");
const { spawnSync } = require("node:child_process");

const STATUS = ["todo", "working", "waiting", "review", "done", "dropped"];
const OPEN = "status NOT IN ('done','dropped')";
const COLUMNS = ["title", "status", "action", "eta", "pc", "card", "model", "effort", "note", "branch"];

// The main checkout: a worktree's .git is a file that points into it.
function mainRoot(dir) {
  for (let d = path.resolve(dir); ; d = path.dirname(d)) {
    const g = path.join(d, ".git"), s = fs.statSync(g, { throwIfNoEntry: false });
    if (s?.isDirectory()) return d;
    if (s) { const m = /gitdir: (.*?)[\\/]\.git[\\/]worktrees[\\/]/.exec(fs.readFileSync(g, "utf8")); return m ? path.resolve(m[1]) : d; }
    if (path.dirname(d) === d) return null;
  }
}

function open() {
  const file = process.env.SPYRO_TASKS_DB || path.join(mainRoot(__dirname), "build", "tasks.db");
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const emit = process.emitWarning; process.emitWarning = () => {};
  const { DatabaseSync } = require("node:sqlite"); process.emitWarning = emit;
  const db = new DatabaseSync(file);
  db.exec(`PRAGMA busy_timeout = 5000; PRAGMA journal_mode = WAL;
    CREATE TABLE IF NOT EXISTS tasks (n INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, status TEXT NOT NULL, action TEXT, eta TEXT,
      pc INTEGER, card TEXT, model TEXT, effort TEXT, note TEXT, session TEXT, log TEXT, repo TEXT, branch TEXT, tip TEXT,
      named INTEGER NOT NULL DEFAULT 1, created TEXT NOT NULL, updated TEXT NOT NULL, finished TEXT);
    CREATE INDEX IF NOT EXISTS tasks_session ON tasks (session);`);
  addRead(db);
  return db;
}

// read: the player has ticked a finished task off. A list from before the column counts as read.
function addRead(db) {
  const has = () => db.prepare("PRAGMA table_info(tasks)").all().some(c => c.name === "read");
  if (has()) return;
  db.exec("BEGIN IMMEDIATE");
  try { if (!has()) db.exec("ALTER TABLE tasks ADD COLUMN read INTEGER; UPDATE tasks SET read = 1 WHERE status = 'done'"); db.exec("COMMIT"); }
  catch (e) { db.exec("ROLLBACK"); throw e; }
}

const fail = m => { const e = new Error(m); e.expected = true; throw e; };
const now = () => new Date().toISOString();
const get = (db, n) => db.prepare("SELECT * FROM tasks WHERE n = ?").get(n);
const current = (db, session) => session && db.prepare(`SELECT * FROM tasks WHERE session = ? AND ${OPEN} ORDER BY n DESC LIMIT 1`).get(session);

function write(db, n, v) {
  // Work goes on, so what the player was asked to do no longer stands.
  if (v.status === "working" && !v.action && get(db, n).status !== "working") v = { ...v, action: null };
  v = { ...(v.status ? { read: 0 } : {}), ...v, updated: now() };
  if (v.status) v.finished = /^(done|dropped)$/.test(v.status) ? v.updated : null;
  if (v.finished) Object.assign(v, { eta: null, action: null });
  else if (/^(waiting|review)$/.test(v.status) && !v.eta) v.eta = null;
  const k = Object.keys(v);
  db.prepare(`UPDATE tasks SET ${k.map(x => x + " = ?").join(", ")} WHERE n = ?`).run(...k.map(x => v[x] ?? null), n);
  return get(db, n);
}
// The player's checkmark: it finishes a task that waited for a look, and taking it off leaves the task finished but unread.
function markRead(db, n, on) {
  const r = get(db, n) || fail("No task T-" + n + ".");
  return write(db, n, { ...(on && r.status !== "done" ? { status: "done" } : {}), read: +on });
}
function insert(db, v) {
  const t = now(), row = { status: "todo", ...v, created: t, updated: t }, k = Object.keys(row);
  return get(db, db.prepare(`INSERT INTO tasks (${k.join(", ")}) VALUES (${k.map(() => "?").join(", ")})`).run(...k.map(x => row[x] ?? null)).lastInsertRowid);
}

const git = (cwd, ...args) => { const r = spawnSync("git", args, { cwd, encoding: "utf8", windowsHide: true, timeout: 10000 }); return r.status === 0 ? r.stdout.trim() : null; };
function context(cwd, effort) {
  const root = mainRoot(cwd), [tip, branch] = (root && git(cwd, "rev-parse", "HEAD", "--abbrev-ref", "HEAD") || "").split(/\r?\n/);
  return { ...(root ? { repo: root } : {}), ...(branch && !/^(HEAD|main|master)$/.test(branch) ? { branch, tip } : {}), ...(effort ? { effort } : {}) };
}
// A merge commit (--no-ff) leaves the branch's tip in main's history but off its first-parent line. A tip on that line has no work of its own.
function mergedState(tip, inMain, firstParent) { return firstParent.has(tip) ? null : inMain.has(tip); }
// Both reviews ran on this commit (tools/Set-ReviewStamp.ps1); the merge hook refuses one without.
function reviewed(repo, tip) {
  try { const have = fs.readFileSync(path.join(repo, ".git", "review-stamps", tip + ".txt"), "utf8").split(/\r?\n/); return ["simplify", "code-review"].every(x => have.includes(x)); }
  catch { return false; }
}
function findMerged(db, rows) {
  for (const repo of new Set(rows.filter(r => r.branch && r.repo).map(r => r.repo))) {
    const lines = s => (s || "").split(/\r?\n/).filter(Boolean).map(l => l.split(" "));
    const tips = new Map(lines(git(repo, "for-each-ref", "--format=%(refname:short) %(objectname)", "refs/heads"))), main = tips.get("main") || tips.get("master");
    if (!main) continue;
    const parents = new Map(lines(git(repo, "rev-list", "--parents", main)).map(([c, p]) => [c, p])), first = new Set();
    for (let c = main; c; c = parents.get(c)) first.add(c);
    for (const r of rows.filter(r => r.repo === repo && r.branch)) {
      const tip = tips.get(r.branch) || r.tip;
      if (tip !== r.tip) db.prepare("UPDATE tasks SET tip = ? WHERE n = ?").run(tip, r.n);
      r.tip = tip; r.merged = mergedState(tip, parents, first); r.reviewed = r.merged === false && reviewed(repo, tip);
    }
  }
  return rows;
}

const family = text => /fable|opus|sonnet|haiku/.exec(text || "")?.[0];
// The model and effort of the last reply in a session's log; only its end is read.
function lastModel(log) {
  try {
    const fd = fs.openSync(log, "r"), size = fs.fstatSync(fd).size, buf = Buffer.alloc(Math.min(size, 400000));
    fs.readSync(fd, buf, 0, buf.length, size - buf.length); fs.closeSync(fd);
    for (const line of buf.toString("utf8").split("\n").reverse()) {
      if (!line.includes('"assistant"')) continue;
      let j; try { j = JSON.parse(line); } catch { continue; }
      const model = j.type === "assistant" && !j.isSidechain && family(j.message?.model);
      if (model) return { model, ...(j.effort ? { effort: j.effort } : {}) };
    }
  } catch { }
  return {};
}

function minutes(s) {
  const m = /^(?:(\d+(?:\.\d+)?)h)?(?:(\d+)m(?:in)?)?$/.exec(s);
  if (!m || !m[0]) fail("--eta takes 40m, 2h or 1h30m, or none.");
  return (m[1] || 0) * 60 + +(m[2] || 0);
}
const etaIn = (s, at = Date.now()) => s === "none" ? null : new Date(at + minutes(s) * 60000).toISOString();
const left = (eta, at = Date.now()) => { const m = Math.round((Date.parse(eta) - at) / 60000), a = Math.abs(m), t = a < 60 ? a + " min" : Math.floor(a / 60) + " h " + a % 60 + " min"; return m >= 0 ? t + " left" : t + " over"; };

function parse(argv) {
  const v = {}, flags = {}, text = []; let n = null;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i], key = a.startsWith("--") ? a.slice(2) : "";
    if (key === "all" || key === "json") flags[key] = true;
    else if (key) {
      if (!COLUMNS.includes(key)) fail("Unknown option " + a);
      const x = argv[++i]; if (x === undefined) fail(a + " needs a value.");
      v[key] = key === "eta" ? etaIn(x) : key === "pc" ? (/^(yes|no)$/.test(x) ? +(x === "yes") : fail("--pc takes yes or no.")) : x;
    } else if (/^T-\d+$/i.test(a)) n = +a.slice(2);
    else text.push(a);
  }
  if (v.status && !STATUS.includes(v.status)) fail("--status is one of: " + STATUS.join(", "));
  if (v.branch) v.repo = mainRoot(process.cwd());
  return { v, flags, n, text: text.join(" ").trim() };
}

const HIDE = 864e5;
// A row a hook made that no session ever named is a quick question: it leaves the list after a day.
function rows(db, all) {
  const r = all ? db.prepare("SELECT * FROM tasks ORDER BY n DESC").all()
    : db.prepare(`SELECT * FROM tasks WHERE status != 'dropped' AND (${OPEN} OR finished > ?) AND (named = 1 OR updated > ?) ORDER BY n DESC`)
      .all(new Date(Date.now() - 7 * HIDE).toISOString(), new Date(Date.now() - HIDE).toISOString());
  return findMerged(db, r);
}
const shape = r => ({ id: "T-" + r.n, title: r.title, status: r.status, action: r.action || "", model: r.model || "", effort: r.effort || "", merged: r.merged ?? null,
  reviewed: !!r.reviewed, tip: r.tip || "", read: !!r.read, branch: r.branch || "", eta: r.eta || "", pc: r.pc === null ? null : !!r.pc, card: r.card || "", note: r.note || "", repo: path.basename(r.repo || ""), root: r.repo || "", session: r.session || "", created: r.created, updated: r.updated, finished: r.finished || "" });
const line = t => [t.id, t.status, t.title, [t.model, t.effort].filter(Boolean).join(" "), t.merged === null ? "" : t.merged ? "merged" : t.reviewed ? "reviewed, not merged" : "not merged", t.eta && left(t.eta), t.pc ? "PC only" : "", t.action && "next: " + t.action].filter(Boolean).join(" | ");

function command(db, argv, env) {
  const [cmd, ...rest] = argv, { v, flags, n, text } = parse(rest), session = env.CLAUDE_CODE_SESSION_ID || null;
  if (cmd === "list") { const r = rows(db, flags.all).map(shape); return flags.json ? JSON.stringify(r) : r.map(line).join("\n") || "No open tasks."; }
  const mine = () => ({ session, ...context(process.cwd(), env.CLAUDE_EFFORT) });
  if (cmd === "add") { if (!text) fail('add needs a title: add "Measure the yeti"'); return line(shape(insert(db, { title: text, ...v }))); }
  if (cmd === "start" && n === null) {
    if (!text) fail("start needs a title or a T-id.");
    // The row the hook made for this prompt takes the title, so one piece of work has one id.
    const c = current(db, session), row = { title: text, status: "working", ...mine(), ...v };
    return line(shape(c && !c.named ? write(db, c.n, { ...row, named: 1 }) : insert(db, { ...row, log: db.prepare("SELECT log FROM tasks WHERE session = ? AND log IS NOT NULL LIMIT 1").get(session)?.log })));
  }
  if (!["start", "set", "done", "drop"].includes(cmd)) fail("Commands: add, start, set, done, drop, list. See the top of tools/tasks.js.");
  const row = n === null ? current(db, session) : get(db, n);
  if (!row) fail(n === null ? "This session has no open task. Give a T-id, or start one." : "No task T-" + n + ".");
  let set = { ...v };
  if (cmd === "start") {
    const c = current(db, session);
    // The row the hook made for this prompt gives way to the one taken over.
    if (c && !c.named && c.n !== row.n) { db.prepare("DELETE FROM tasks WHERE n = ?").run(c.n); set.log = c.log; }
    set = { ...set, ...mine(), ...v, status: "working" };
  }
  if (cmd === "done") set = { ...set, status: "done", ...(text ? { note: text } : {}) };
  if (cmd === "drop") set.status = "dropped";
  if (cmd === "set" && !Object.keys(set).length) fail("Nothing to set.");
  if (session && row.session === session) set = { ...lastModel(row.log), ...set };
  return line(shape(write(db, row.n, { ...set, named: 1 })));
}

// The first line the player wrote, or nothing for a prompt the app or another session sent.
function titleOf(prompt) {
  const own = String(prompt || "").replace(/<(system-reminder|system)\b[^>]*>[\s\S]*?<\/\1>/g, " ").trim();
  if (/^(<(task-notification|agent-message|side-sessions-event|ci-monitor-event)\b|\[SYSTEM NOTIFICATION|Another Claude session sent)/.test(own)) return "";
  const t = own.replace(/<\/?[a-z][\w-]*(\s[^>]*)?>/gi, " ").split("\n").map(l => l.trim()).find(Boolean) || "";
  return t.length > 90 ? t.slice(0, 87) + "..." : t;
}
// What a hook adds to the session's context, or nothing.
function hook(db, e, env) {
  if (e.agent_id || !e.session_id) return "";
  const c = current(db, e.session_id), cli = `node "${path.join(__dirname, "tasks.js").replace(/\\/g, "/")}"`;
  if (e.hook_event_name === "UserPromptSubmit") {
    const title = titleOf(e.prompt);
    if (!title) return "";
    if (c) { write(db, c.n, { status: "working", log: e.transcript_path }); return ""; }
    const last = db.prepare("SELECT n FROM tasks WHERE session = ? ORDER BY n DESC LIMIT 1").get(e.session_id);
    if (last) return `Task list: this session's T-${last.n} is closed. If this message starts new work, run ${cli} start "<short title>"; if it reopens T-${last.n}, run start T-${last.n}. Otherwise do nothing.`;
    const card = /\bcards\/([\w-]+)/.exec(e.prompt)?.[1];
    const t = insert(db, { title, status: "working", session: e.session_id, log: e.transcript_path, card, named: 0, ...context(e.cwd || process.cwd(), env.CLAUDE_EFFORT) });
    return `Task list: this session's work is T-${t.n}. Give it a short title now, in the same message as another tool call: ${cli} start "<title>" (add --pc yes if it needs the player at the PC). ` +
      `Before a run over 5 minutes: set --eta 40m. When the player must act: set --status waiting --action "<what they do>". Finished: done "<result>", or set --status review --action "<e.g. say merge>" if it waits on them. ` +
      `Another separate piece of work: start "<title>" again. Only a quick question: drop. Status, model, effort, branch and merged are filled in for you.`;
  }
  if (e.hook_event_name === "Stop" && c) {
    const idle = r => r.status === "working" && !e.background_tasks?.length && !(r.eta && Date.parse(r.eta) > Date.now());
    for (const r of db.prepare(`SELECT * FROM tasks WHERE session = ? AND n != ? AND ${OPEN}`).all(e.session_id, c.n)) if (idle(r)) write(db, r.n, { status: "waiting" });
    const model = family(JSON.stringify(e.model));
    write(db, c.n, { ...(idle(c) ? { status: "waiting" } : {}), log: e.transcript_path, ...lastModel(e.transcript_path), ...(model ? { model } : {}), ...context(e.cwd || process.cwd(), e.effort?.level || env.CLAUDE_EFFORT) });
  }
  return "";
}

module.exports = { command, markRead, git, hook, open, mainRoot, fail, etaIn, left };
if (require.main === module) {
  const isHook = process.argv[2] === "hook";
  try {
    // Every worktree shares one database, so the main checkout's script, the newest merged one, does the work.
    const newest = path.join(mainRoot(__dirname), "tools", "tasks.js"), { command, hook, open } = !process.env.SPYRO_TASKS_DB && fs.existsSync(newest) ? require(newest) : module.exports;
    const out = isHook ? hook(open(), JSON.parse(fs.readFileSync(0, "utf8")), process.env) : command(open(), process.argv.slice(2), process.env);
    if (out) console.log(out);
  } catch (e) {
    // A hook must never hold up a prompt.
    console.error(e.expected || isHook ? "tasks: " + e.message : e.stack);
    process.exitCode = isHook ? 0 : 1;
  }
}
