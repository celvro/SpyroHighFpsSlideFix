#!/usr/bin/env node
// Usage: node tools/board/server.js [port]     default 8766; tools\Open-Board.ps1 starts it and opens the page
// The Mod bug board on this PC only: serves index.html (to the player's own phone too, allowed() below), keeps its documents in SQLite (store.js), and starts and answers the
// Claude Code sessions that do the jobs, through mod-bench's code. It uses no tokens itself.
"use strict";
const http = require("node:http"), fs = require("node:fs"), os = require("node:os"), path = require("node:path");
const { spawn } = require("node:child_process");
globalThis.MOD_BENCH_LIBRARY = true;
const bench = require("../mod-bench/server/index.js"), tasks = require("../tasks.js"), store = require("./store.js"), { unreleased } = require("./releases.js");

const PORT = +process.argv[2] || 8766, HERE = __dirname;
// How many jobs work at once; the rest wait their turn.
const LIMIT = 3;
const now = () => new Date().toISOString();
const root = tasks.mainRoot(HERE), main = path.join(root, "tools", "board", "store.js");
const CLI = `node "${(fs.existsSync(main) ? main : path.join(HERE, "store.js")).replace(/\\/g, "/")}"`;

// A server started from a Claude session must not pass that session's identity on to the ones it starts.
for (const k of ["CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_HOST_SESSION_ID", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_EFFORT"]) delete process.env[k];

// Windows can't remove a folder that a running program was started in.
process.chdir(root);
const db = store.open(), pages = new Set();
let seen = store.since(db, 0).at(-1)?.version || 0, trouble = "";
const send = (res, event, data) => res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
// Sessions write to the file from their own processes, so changes are looked up rather than announced.
function tell() {
  const docs = store.since(db, seen);
  if (!docs.length) return;
  seen = docs.at(-1).version;
  for (const p of pages) send(p, "docs", docs);
}
const setTrouble = t => { if (t !== trouble) { trouble = t; for (const p of pages) send(p, "trouble", t); } };

// "backgrounded · df45301c · name": the short id is the start of the session's own id.
async function sessionId(text) {
  const id = /backgrounded · (\w+)/.exec(text)?.[1];
  return id && ((await bench.listAgents()).find(a => a.id === id)?.sessionId || id);
}
function sessionFolder(id) {
  const all = path.join(os.homedir(), ".claude", "projects");
  for (const d of fs.readdirSync(all)) {
    const f = path.join(all, d, id + ".jsonl");
    if (!fs.existsSync(f)) continue;
    // The folder is in the first lines; a long session's log can pass 100 MB.
    const buf = Buffer.alloc(1 << 20), fd = fs.openSync(f, "r"), n = fs.readSync(fd, buf, 0, buf.length, 0); fs.closeSync(fd);
    const cwd = /"cwd":("(?:[^"\\]|\\.)*")/.exec(buf.toString("utf8", 0, n));
    return cwd && JSON.parse(cwd[1]);
  }
  return null;
}
// The session that did a card's job: noted when the board started it, else from the task list or the job log.
function sessionOf(id, card) {
  return card.session || db.prepare("SELECT session FROM tasks WHERE card = ? AND session IS NOT NULL ORDER BY n DESC LIMIT 1").get(id)?.session
    || store.list(db, "joblog").filter(d => d.data.job === id && d.data.session).sort((a, b) => String(b.data.at).localeCompare(String(a.data.at)))[0]?.data.session;
}

// In the middle of a turn, or waiting for a run of its own that ends with the session. Claude Code's "state" stays on working after a
// turn, so "status" tells the turn, and the task list, whose hook sees background runs, tells the rest.
function inWork(card, a) {
  if (!a?.pid) return false;
  if (a.status !== "idle") return true;
  if (card.state !== "working") return false;
  const row = db.prepare("SELECT status FROM tasks WHERE session = ? ORDER BY n DESC LIMIT 1").get(a.sessionId);
  // Only this repo's sessions have a row. Another one may be waiting for a run, so it gets half an hour since its last report.
  return row ? row.status === "working" : Date.now() - Date.parse(card.upd) < 1800000;
}

// A session noted before it was listed is known by its short id.
const listedAs = (all, sid) => all.find(a => a.sessionId === sid || a.id === sid);

const RUN = ["repo", "name", "model", "effort", "agent"];
const pickRun = r => Object.fromEntries(RUN.filter(k => typeof r?.[k] === "string" && r[k]).map(k => [k, r[k]]));
async function begun(run, prompt) {
  const r = pickRun(run);
  // The brief names the role as well, so a repo without its file can still do the job.
  if (r.agent && !bench.agents(bench.REPOS[r.repo] || "").includes(r.agent)) delete r.agent;
  return sessionId((await bench.TOOLS.start_task.run({ ...r, prompt })).message);
}
const id = c => c.path.slice(6);

async function start(c) {
  // Claimed in one step, so a second press or a second server can't start it twice.
  const mine = store.update(db, c.path, d => d?.state === "go" && d.start ? store.patched(d, { state: "sent", start: null, fail: null }) : undefined);
  if (!mine) return;
  tell();
  try {
    const session = await begun(mine.data.run, mine.data.prompt);
    // A quick session may have reported already.
    store.update(db, c.path, d => store.patched(d, { session, first: d.first || now(), ...(d.state === "sent" ? { state: "working", upd: now() } : {}) }));
  } catch (e) { store.update(db, c.path, d => store.patched(d, { state: "go", fail: "Not started. " + e.message })); }
  tell();
}

// The watcher (watcher.md) reads these. store.js says until when one counts as running.
const watched = () => Date.now() < Date.parse(store.get(db, "board/watcher")?.data.until);
const post = m => store.update(db, "mail/m" + Date.now().toString(36) + Math.random().toString(36).slice(2, 5), () => ({ ...m, at: now(), state: "new" }));

async function deliver(c, all) {
  const card = c.data, mail = card.inbox, text = mail.map(m => m.text).join("\n\n"), known = sessionOf(id(c), card), a = known && listedAs(all, known), sid = a?.sessionId || known;
  // Passing a message on stops the session first, so it waits for the end of its work.
  if (a?.kind === "background" && inWork(card, a)) return;
  const settle = fields => store.update(db, c.path, d => { const left = (d.inbox || []).filter(m => !mail.some(x => x.at === m.at)); return store.patched(d, { inbox: left.length ? left : null, ...fields }); });
  if (a && a.kind !== "background") {
    // Only another session of the app can write to one that is open there.
    if (watched()) {
      post({ kind: "session", card: id(c), session: sid, name: a.name || "", text, brief: REPORT(id(c)).trim() });
      settle({ state: "answered", session: sid, ask: null, options: null, approve: null, fail: null }); return tell();
    }
    settle({ state: "needs", fail: `Not sent: this job's session, "${a.name || sid}", is open in the Claude app. Answer it there. Your message was: ${text}` });
    return tell();
  }
  settle({ state: "working", upd: now(), ask: null, options: null, approve: null, fail: null });
  tell();
  try {
    const at = sid && (a?.cwd || sessionFolder(sid)), cwd = at && fs.existsSync(at) ? at : null, said = `My message on the Mod bug board, about card ${id(c)}: ${text}`;
    let session;
    if (cwd) {
      // A session that still runs would only be copied.
      if (a?.pid) await bench.claude(["stop", a.id], { timeout: 30000 });
      const r = await bench.claude(["--bg", "--resume", sid, said], { cwd, timeout: 90000 });
      if (r.code) throw new Error((r.err || r.out).trim().slice(0, 300));
      session = await sessionId(r.out + r.err);
    } else session = await begun(card.run, (card.prompt || `Work on card ${id(c)} of my Mod bug board. Read it with: ${CLI} get cards/${id(c)}`)
      + `\n\nAn earlier session worked on this and is gone.${card.reply ? " Its last report was: " + card.reply : ""}\n\n${said}`);
    store.patch(db, c.path, { session: session || sid });
  } catch (e) { store.update(db, c.path, d => store.patched(d, { state: "needs", fail: "Not sent: " + e.message + " Your message was: " + text })); }
  tell();
}

// Runs of the scripts, kept as runs/<id> so an open page shows them and a finished one stays.
let noted = {};
function noteScripts() {
  for (const s of bench.scripts()) {
    const tail = s.tail.trim(), key = s.state + tail;
    if (noted[s.id] === key) continue;
    noted[s.id] = key;
    store.update(db, "runs/" + s.id, d => d ? store.patched(d, { state: s.state, tail }) : undefined);
  }
}
// The task list, for the open pages: worked out again after a change, and once a minute because a merge changes no row. That asks git,
// so after a change to a document only the cards are looked at again.
let rows = [], listed = "", listedAt = 0, told = "", toldAt = -1;
const readRows = () => JSON.parse(tasks.command(db, ["list", "--json"], {}));
function withMerge(L) {
  // By commit: two tasks can share a branch, and a new session can have taken over the card.
  const asked = new Set(store.list(db, "cards").map(c => c.data).filter(c => c.merging && (c.inbox?.length || /^(answered|sent|working)$/.test(c.state))).map(c => c.merging));
  return L.map(t => ({ ...t, at: rowCard(t), ...(t.merged === false ? mergeOf(t, asked) : {}) }));
}
const taskList = () => withMerge(readRows());
// The card a merge or a message goes through: the task's own, unless another session than the row's works on it; then one made for it.
function cardFor(t, kind = "merge") {
  const find = i => store.get(db, "cards/" + i)?.data, own = /^[\w.-]+$/.test(t.card) && find(t.card), at = kind + "-" + t.id.toLowerCase();
  return own && (!t.session || sessionOf(t.card, own) === t.session) ? { at: t.card, card: own } : { at, card: find(at) };
}
// The card to show with a row: its own while it is still that session's, or one made for it from the task list. One in use goes first.
function rowCard(t) {
  const n = t.id.toLowerCase(), L = [cardFor(t).at, "merge-" + n, "reply-" + n].map(at => ({ at, card: store.get(db, "cards/" + at)?.data })).filter(x => x.card);
  return (L.find(x => !x.card.done) || L[0])?.at || "";
}
// The card for a press on a row, made with its task when there is none yet.
function openCard(t, kind, { act, title, prompt, run, ...fields }) {
  const { at, card } = cardFor(t, kind);
  if (!card) store.update(db, "tasks/" + at, () => ({ g: run.repo === "spyro" ? "s" : "n", k: "tool", src: "Task list", t: title, w: "", p: prompt, at: now() }));
  store.patch(db, "cards/" + at, { ...fields, done: null, ...(card ? {} : { act, session: t.session, run }) });
  return at;
}
// merge: "ready" (reviewed, or its session asks for it), "asked", "unreviewed", or "" while its session works.
function mergeOf(t, asked) {
  if (path.relative(t.root, root)) return { merge: "" };
  if (asked.has(t.tip)) return { merge: "asked" };
  if (!/^(waiting|review|done)$/.test(t.status)) return { merge: "" };
  const { card } = cardFor(t), wanted = Array.isArray(card?.approve) && card.approve.some(w => /^merge\b/i.test(w));
  return { merge: t.reviewed || wanted ? "ready" : "unreviewed", ...(card?.merging === t.tip && card.fail ? { fail: card.fail } : {}) };
}
// What waits for a release in each repo that is on this PC, looked at once a minute.
const releases = () => Object.entries(bench.REPOS).flatMap(([repo, dir]) => { try { const r = unreleased(dir); return r ? [{ repo, ...r }] : []; } catch (e) { console.error(e.stack); return []; } });
let released = "", releasedAt = 0;
function tellReleases() {
  if (!pages.size || Date.now() - releasedAt < 60000) return;
  releasedAt = Date.now();
  const list = releases(), now = JSON.stringify(list);
  if (now === released) return;
  released = now;
  for (const p of pages) send(p, "releases", list);
}
function tellTasks() {
  const mark = tasksMark(), old = mark !== listed || Date.now() - listedAt >= 60000;
  if (!pages.size || !old && toldAt === seen) return;
  if (old) { listed = mark; listedAt = Date.now(); rows = readRows(); }
  toldAt = seen;
  const list = withMerge(rows), now = JSON.stringify(list);
  if (now === told) return;
  told = now;
  for (const p of pages) send(p, "tasks", list);
}

let busy = false, again = false, looked = 0, before = "";
// Moves with every hook of every session, so also when one ends its turn.
const tasksMark = () => { const r = db.prepare("SELECT COUNT(*) AS n, MAX(updated) AS t FROM tasks").get(); return r.n + " " + r.t; };
// Everything the board does by itself: start approved jobs, pass messages on, and notice a session that died.
async function work(asked) {
  if (busy) { again ||= asked; return; }
  busy = true;
  try {
    const cards = store.list(db, "cards"), go = cards.filter(c => c.data.state === "go" && c.data.start).sort((a, b) => a.data.start.localeCompare(b.data.start));
    const mail = cards.filter(c => c.data.inbox?.length), live = cards.filter(c => c.data.state === "working" && c.data.session);
    if (!go.length && !mail.length && !live.length) return;
    // Asking Claude Code starts a process, so without a press or a session's own news once a minute is enough.
    const mark = tasksMark();
    if (!asked && mark === before && Date.now() - looked < 60000) return;
    before = mark;
    const all = await bench.listAgents(); looked = Date.now();
    const its = c => listedAs(all, c.data.session);
    // A session that just started, or just reported, may not show as busy yet.
    const ended = c => !inWork(c.data, its(c)) && !(Date.now() - Date.parse(c.data.upd) < 120000);
    for (const c of live) if (ended(c) && !c.data.inbox?.length)
      store.update(db, c.path, d => d.state === "working" && d.session === c.data.session && d.upd === c.data.upd ? store.patched(d, { state: "needs", fail: "Its session ended without reporting back. Send a message to carry on." }) : undefined);
    for (const c of mail) await deliver(c, all);
    for (const c of go.slice(0, Math.max(0, LIMIT - live.filter(c => inWork(c.data, its(c))).length))) await start(c);
    setTrouble("");
  } catch (e) { setTrouble(e.message); }
  finally { busy = false; safe(tell)(); if (again) { again = false; setImmediate(work, true); } }
}

const text = (v, max) => typeof v === "string" && v.trim() && v.length <= max ? v.trim() : tasks.fail(`Needs a text of up to ${max} characters.`);
const REPORT = id => `

Report on card ${id} of my Mod bug board, where I follow you: ${CLI} merge cards/${id} state=working step=2 steps=5 reply="One or two plain sentences." (or give a JSON file outside the repo in place of the fields). state is working at each real step; needs when you need me, with ask (the question, under 45 characters), reply (all of it) and options (up to four short answers) or, for a merge or push, approve (a list such as "merge"), and then end your turn; review when you finish, with reply holding the result and what you did not check. My answer arrives as my next message. Don't merge, push, publish or post anything without it.`;
const FEEDBACK = `This is my feedback on sections of my Mod bug board, a page on this PC: tools/board/index.html in the SpyroFpsFixes repo. Make each change on a branch, in a worktree, and check it in a browser. For each section, say in one or two plain sentences what you did or need to know: ${CLI} merge parts/<section> reply="..." (the section's name in lower case, with - for spaces). Don't merge or push.`;
const API = {
  // The page sends only the fields it changed, so a session's report in the meantime stays.
  doc: ({ path, fields, remove }) => { if (remove) store.update(db, path, () => null); else store.patch(db, path, fields); return {}; },
  start: ({ jobs }) => {
    const started = jobs.filter(j => store.update(db, "cards/" + j.id, d => d?.state === "go" && d.prompt && !d.start ? store.patched(d, { start: now(), run: pickRun(j.run), session: null, fail: null }) : undefined)).length;
    work(true); return { started };
  },
  // pick: the press on an offered answer, which may have changed since the page drew it. It must never say yes to something else.
  send: ({ id, run, prompt, message, pick }) => {
    const m = { at: now(), text: text(message, 4000) }, c = store.get(db, "cards/" + id)?.data;
    const offered = c?.state !== "needs" ? [] : [...(Array.isArray(c.approve) && c.approve.length ? c.approve : c.approve ? ["go"] : []), ...(Array.isArray(c.options) ? c.options : [])];
    if (pick && !offered.some(x => String(x).trim() === m.text)) tasks.fail("The question has changed. Read it again.");
    store.update(db, "cards/" + id, d => store.patched(d, { inbox: [...(d?.inbox || []), m], msgAt: m.at, fail: null, options: null, approve: null, ...(d?.run ? {} : { run: pickRun(run) }), ...(d?.prompt || !prompt ? {} : { prompt }), ...(d?.state === "working" ? {} : { state: "answered" }) }));
    work(true); return {};
  },
  tell: ({ message }) => { post({ kind: "message", text: text(message, 4000) }); return { watched: watched() }; },
  // A job the watcher hands out: a task and a card like any other, started at once.
  worker: ({ id, title, prompt, repo, model, effort, agent }) => {
    if (!/^[\w-]{1,60}$/.test(id || "")) tasks.fail("id is a short name such as check-yeti.");
    const t = text(title, 90), p = text(prompt, 9000), g = repo === "quickslots" ? "n" : "s";
    const mine = store.update(db, "cards/" + id, d => d ? undefined : { state: "go", start: now(), act: t, sent: now(), prompt: p + REPORT(id), run: pickRun({ repo: g === "n" ? "quickslots" : "spyro", name: t, model: model || "opus", effort: effort || "medium", agent }) });
    if (!mine) tasks.fail("There is a card " + id + " already. Take another id.");
    store.update(db, "tasks/" + id, () => ({ g, k: "tool", src: "Your message", t, w: "", p }));
    work(true); return { card: id };
  },
  feedback: async ({ message }) => watched() ? (post({ kind: "feedback", text: text(message, 10000), brief: FEEDBACK }), {})
    : bench.TOOLS.start_task.run({ repo: "spyro", name: "Board feedback", model: "sonnet", effort: "medium", prompt: text(message, 10000) + "\n\n" + FEEDBACK }),
  // The script's own id names the document, so a stop needs nothing else.
  run: async ({ title, action, argument, card }) => {
    const { id } = await bench.TOOLS.run_script.run({ action, ...(argument ? { argument } : {}) });
    store.update(db, "runs/" + id, () => ({ title: String(title), action, argument: argument || "", ...(card ? { card } : {}), at: Date.now(), state: "working", tail: "" }));
    return {};
  },
  stop: ({ id }) => bench.TOOLS.stop_run.run({ id }),
  read: ({ id, read }) => { tasks.markRead(db, +String(id).slice(2), read === true); tellTasks(); return {}; },
  // A message to a task's session when the task has no card of its own.
  reply: ({ id, message }) => {
    const t = readRows().find(t => t.id === id), said = text(message, 3000);
    if (!t?.session) tasks.fail("This task has no session to write to.");
    const repo = Object.keys(bench.REPOS).find(r => !path.relative(bench.REPOS[r], t.root)) || "spyro", run = { repo, name: t.title.slice(0, 60), model: "opus", effort: "medium" };
    const at = openCard(t, "reply", { act: "Reply", title: t.title, prompt: `Go on with this task of the task list (${t.id}).`, run });
    return API.send({ id: at, run, message: said + `\n\nReport on this card: ${CLI} merge cards/${at} state=review reply="<result>", or state=needs ask="<question>" reply="<all of it>" when you need me.` });
  },
  // Only asks: the branch's own session does the merge, with the press as the player's word for this one commit.
  merge: ({ id, tip }) => {
    const t = taskList().find(t => t.id === id);
    if (!/^(ready|unreviewed)$/.test(t?.merge) || t.tip !== tip) tasks.fail("Not asked: the branch has changed, or its merge is already on the way.");
    const run = { repo: "spyro", name: "Merge " + t.id, model: "opus", effort: "medium" };
    const at = openCard(t, "merge", { act: "Merge", title: "Merge: " + t.title, prompt: `Merge the branch ${t.branch} into main.`, run, merging: tip });
    return API.send({ id: at, run, message: `Merge the branch ${t.branch} into main, at commit ${tip.slice(0, 10)}. I pressed ${t.merge === "ready" ? "Merge" : "Review and merge"} on the task list (${t.id}): that is my yes for this merge only, not for a push. Follow the merge steps in CLAUDE.md. `
      + (t.reviewed ? "" : "This commit has no review stamp, so run both reviews and the tests first, apply what they find, stamp the new tip and merge that. Ask me before merging if a review changes what the branch does, or if its work isn't finished. ")
      + `If the branch has moved on for another reason, or you need a decision, don't merge and ask me on the card: ${CLI} merge cards/${at} state=needs ask="<question>" reply="<all of it>". When it is merged: state=review reply="<result>".` });
  },
};

const FILES = { "/": ["index.html", "text/html"], "/client.js": ["client.js", "text/javascript"] };
async function answer(req, res) {
  const end = (code, body, type = "application/json") => { res.writeHead(code, { "content-type": type + "; charset=utf-8", "cache-control": "no-store", "x-frame-options": "SAMEORIGIN" }); res.end(body); };
  // Another site's page must not reach this one: its name isn't this PC's, and it can't send the header without asking.
  if (!allowed(req.headers)) return end(403, "{}");
  if (req.method === "GET" && req.url === "/events") {
    res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-store" });
    tell();
    send(res, "hello", { docs: store.since(db, 0).filter(d => d.data !== null), cli: CLI, trouble });
    send(res, "tasks", taskList());
    send(res, "releases", releases());
    pages.add(res); req.on("close", () => pages.delete(res)); return;
  }
  const file = req.method === "GET" && FILES[req.url.split("?")[0]];
  if (file) return end(200, fs.readFileSync(path.join(HERE, file[0])), file[1]);
  const call = req.method === "POST" && /^\/api\/(\w+)$/.exec(req.url)?.[1];
  if (!call || !Object.hasOwn(API, call)) return end(404, "{}");
  if (req.headers["x-board"] !== "1") return end(403, "{}");
  calls++;
  try {
    let body = ""; req.setEncoding("utf8");
    for await (const d of req) { body += d; if (body.length > 1e6) return end(413, "{}"); }
    const out = await API[call](JSON.parse(body)); tell(); end(200, JSON.stringify(out));
  } catch (e) { if (!e.expected) console.error(e.stack); end(400, JSON.stringify({ message: e.message })); }
  finally { calls--; }
}
// An error in one request or one round must not end the server, which also follows the running scripts.
const server = http.createServer((req, res) => answer(req, res).catch(e => { console.error(e.stack); if (!res.headersSent) res.writeHead(500); res.end(); }));
const safe = f => () => { try { f(); } catch (e) { console.error(e.stack); } };
const HOSTS = ["localhost", "127.0.0.1"].map(h => h + ":" + PORT);
// The player's phone comes through Tailscale's proxy on this PC, which names the signed-in person and drops that header from outside.
// Open-Board.ps1 -Phone writes the one address and login that count. Anything else that was forwarded is refused, a public (Funnel) visit too.
function allowed(h) {
  if (!h["x-forwarded-for"] && !h["tailscale-user-login"]) return HOSTS.includes(h.host);
  let own; try { own = JSON.parse(fs.readFileSync(path.join(root, "build", "board-phone.json"), "utf8")); } catch { return false; }
  return !!own.host && !!own.login && h.host === own.host && h["tailscale-user-login"] === own.login;
}

// After a merge the code on disk is newer: once nothing runs, a fresh server takes over. The open page connects again by itself.
const CODE = [__filename, ...Object.keys(require.cache)], stamp = () => CODE.map(f => fs.statSync(f, { throwIfNoEntry: false })?.mtimeMs).join(), loaded = stamp();
let changed = loaded, calls = 0;
function renew() {
  // A merge writes its files one by one, so they must have stayed the same for a round.
  const last = changed; changed = stamp();
  if (busy || calls || changed === loaded || changed !== last || bench.scripts().some(s => s.state === "working")) return;
  // A worktree's server moves to the main checkout once the worktree is gone.
  const next = [__filename, path.join(root, "tools", "board", "server.js")].find(f => fs.existsSync(f));
  if (!next) return;
  spawn(process.execPath, [next, String(PORT)], { detached: true, stdio: "ignore", windowsHide: true }).unref();
  process.exit();
}

let tries = 0;
server.on("error", e => {
  // The server this one takes over from may need a moment to let go of the port.
  if (e.code === "EADDRINUSE" && ++tries < 6) return setTimeout(listen, 500);
  console.error(e.code === "EADDRINUSE" ? "The board already runs on port " + PORT + "." : e.message); process.exit(1);
});
const listen = () => server.listen(PORT, "127.0.0.1");
server.on("listening", () => {
  // A job claimed by a server that then stopped may or may not run.
  for (const c of store.list(db, "cards")) if (c.data.state === "sent") store.update(db, c.path, d => store.patched(d, { state: "go", fail: "The board stopped while starting this. Check that no session has it before you start it again." }));
  for (const r of store.list(db, "runs")) if (/^(working|starting)$/.test(r.data.state)) store.patch(db, r.path, { state: "lost" });
  console.log("Mod bug board: http://localhost:" + PORT);
  setInterval(safe(() => { noteScripts(); tell(); tellTasks(); tellReleases(); }), 700); setInterval(work, 15000); setInterval(safe(renew), 5000); work();
});
listen();
