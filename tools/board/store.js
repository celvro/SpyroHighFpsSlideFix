#!/usr/bin/env node
// Usage: node tools/board/store.js <command> <path> ...     a path is <collection>/<id>, such as cards/speedway
// The Mod bug board's documents, kept beside the task list in the main checkout's build\tasks.db.
//   get <path>                       print one         list <collection>       print all, one JSON object a line
//   merge <path> a=b ... | <file>    change fields; the file (or - for stdin) holds a JSON object. null removes a field
//   set <path> <file>                replace it        delete <path>
//   load <collection> <file>         add {id, data, updatedAt} lines, keeping a document that is newer here
//   mail                             the player's messages for the watcher (watcher.md), each handed out once
//   mail wait                        the same, but returns only when there is one, so the watcher sleeps until then
//   mail done|failed <id> "text"     what came of one, shown on the board
//   call run|worker <file|json>       have the board run an approved script, or start a session with a card of its own
// A merge into cards/<id> fills in upd, and first when the work starts.
"use strict";
const fs = require("node:fs"), tasks = require("../tasks.js");

const { fail } = tasks;
const PATH = /^(board|cards|parts|tasks|measures|runs|joblog|mail)\/[\w.-]{1,300}$/;
const check = p => PATH.test(p || "") ? p : fail("A path looks like cards/speedway. Collections: board, cards, parts, tasks, measures, runs, joblog.");
const object = v => v && typeof v === "object" && !Array.isArray(v) ? v : fail("That isn't a JSON object.");

function open() {
  const db = tasks.open();
  // A deleted document keeps its row without data, so an open page hears about it.
  db.exec("CREATE TABLE IF NOT EXISTS docs (path TEXT PRIMARY KEY, data TEXT, version INTEGER NOT NULL, updated TEXT NOT NULL)");
  return db;
}
const shape = r => ({ path: r.path, data: r.data === null ? null : JSON.parse(r.data), version: r.version, updated: r.updated });
const since = (db, version) => db.prepare("SELECT * FROM docs WHERE version > ? ORDER BY version").all(version).map(shape);
const get = (db, path) => { const r = db.prepare("SELECT * FROM docs WHERE path = ?").get(check(path)); return r && r.data !== null ? shape(r) : null; };
const list = (db, collection) => db.prepare("SELECT * FROM docs WHERE path LIKE ? AND data IS NOT NULL ORDER BY path").all(collection + "/%").map(shape);

// change gets the document as it is now (null when there is none) and returns the new one, null to delete it, or undefined to leave it.
// Nothing else can write in between.
function update(db, path, change, at = new Date().toISOString()) {
  check(path);
  db.exec("BEGIN IMMEDIATE");
  try {
    const old = get(db, path), data = change(old ? old.data : null);
    if (data !== undefined) db.prepare(`INSERT INTO docs VALUES (?, ?, (SELECT COALESCE(MAX(version), 0) + 1 FROM docs), ?)
      ON CONFLICT (path) DO UPDATE SET data = excluded.data, version = excluded.version, updated = excluded.updated`).run(path, data === null ? null : JSON.stringify(data), at);
    db.exec("COMMIT");
    return data === undefined ? undefined : get(db, path);
  } catch (e) { db.exec("ROLLBACK"); throw e; }
}
const patched = (doc, fields) => { const d = { ...doc, ...fields }; for (const k in d) if (d[k] === null || d[k] === undefined) delete d[k]; return d; };
const patch = (db, path, fields) => update(db, path, doc => patched(doc, fields));

// What a session may write on a card. The start of the work and the time are filled in here, so no session has to.
function report(db, path, fields) {
  object(fields);
  if (!path.startsWith("cards/")) return patch(db, path, fields);
  if ("done" in fields) fail("done is the player's. Use state=review when the work is finished.");
  if ("state" in fields && !/^(working|needs|review)$/.test(fields.state)) fail("state is working, needs or review.");
  const now = new Date().toISOString();
  return update(db, path, doc => patched(doc, { upd: now, ...(fields.state === "working" && !doc?.first ? { first: now } : {}), ...fields }));
}

// Hands out the waiting messages. One taken half an hour ago without an outcome comes again, marked, because its watcher may have stopped.
function takeMail(db, now = Date.now()) {
  const at = new Date(now).toISOString(), lost = d => d?.state === "taken" && now - Date.parse(d.taken) > 1800000, waits = d => d?.state === "new" || lost(d), out = [];
  const found = list(db, "mail").filter(m => waits(m.data));
  // Handling it takes a while. Written before taking any: an error after that would lose what was taken.
  if (found.length) beat(db, 30);
  for (const m of found) {
    let again = false;
    const mine = update(db, m.path, d => { again = lost(d); return waits(d) ? { ...d, state: "taken", taken: at } : undefined; });
    if (mine) out.push({ id: m.path.slice(5), ...mine.data, ...(again ? { again } : {}) });
  }
  return out.sort((a, b) => a.at.localeCompare(b.at));
}
// Until when the board counts on a watcher. One that waits signs in again every 4 minutes.
const beat = (db, minutes = 6, more) => patch(db, "board/watcher", { at: new Date().toISOString(), until: new Date(Date.now() + minutes * 60000).toISOString(), ...more });
// Only one waits, and only while its Claude session (CLAUDE_PID) lives, or it would take a message that nobody reads.
const alive = pid => { try { return !pid || process.kill(pid, 0); } catch { return false; } };
async function waitMail(db) {
  const by = process.pid + "-" + Date.now();
  beat(db, 6, { by });
  for (let last = Date.now(); ; await new Promise(r => setTimeout(r, 2000))) {
    if (get(db, "board/watcher")?.data.by !== by) return "Another watcher took over. Don't start this again.";
    if (!alive(+process.env.CLAUDE_PID)) return "Its session is gone.";
    if (Date.now() - last > 240000) { beat(db); last = Date.now(); }
    const mail = takeMail(db);
    if (mail.length) return lines(mail);
  }
}
const lines = mail => mail.map(m => JSON.stringify(m)).join("\n");
function closeMail(db, state, id, reply) {
  if (!reply) fail('Say what came of it: mail done <id> "Ran the rules check: all passed."');
  const m = update(db, "mail/" + id, d => d ? patched(d, { state, reply, brief: null }) : fail("No message " + id + "."));
  if (state === "failed" && m.data.card) patch(db, "cards/" + m.data.card, { state: "needs", fail: `Not passed on: ${reply} Your message was: ${m.data.text}` });
  // The session has the answer now; if it ends without reporting, the server says so on the card.
  if (state === "done" && m.data.card) update(db, "cards/" + m.data.card, d => d?.state === "answered" ? { ...d, state: "working", upd: new Date().toISOString() } : undefined);
  return m.data;
}
const json = f => { try { return JSON.parse(fs.readFileSync(f === "-" ? 0 : f, "utf8").replace(/^\uFEFF/, "")); } catch (e) { fail("Can't read JSON from " + f + ": " + e.message); } };
async function call(name, arg = "") {
  if (!/^(run|worker)$/.test(name || "")) fail("call takes run or worker.");
  let body; try { body = /^\s*\{/.test(arg) ? JSON.parse(arg) : null; } catch (e) { fail("That isn't JSON: " + e.message); }
  body = JSON.stringify(object(body || json(arg)));
  const port = process.env.SPYRO_BOARD_PORT || 8766;
  const r = await fetch(`http://127.0.0.1:${port}/api/${name}`, { method: "POST", headers: { "x-board": "1" }, body }).catch(() => fail("The board isn't running. Start it with tools\\Open-Board.ps1 -NoBrowser."));
  const out = await r.json();
  return r.ok ? JSON.stringify(out) : fail(out.message);
}

// A field typed on the command line: a list, an object, null and the counters are read as such, everything else is text.
function value(k, v) {
  if (v === "null" || /^(steps?|tries|back)$/.test(k) && /^\d+$/.test(v) || /^\s*[[{]/.test(v)) try { return JSON.parse(v); } catch { }
  return v;
}
function command(db, [cmd, path, ...rest]) {
  const show = d => JSON.stringify(d ? d.data : null, null, 1);
  if (cmd === "mail" && path === "wait") return waitMail(db);
  if (cmd === "mail" && !path) { beat(db); return lines(takeMail(db)) || "No mail."; }
  if (cmd === "mail") { if (!/^(done|failed)$/.test(path)) fail("mail, mail wait, mail done <id> or mail failed <id>."); closeMail(db, path, rest[0], rest.slice(1).join(" ")); return path + " " + rest[0]; }
  // The watcher acts on these as the player's words, so only the board's page adds them.
  if (/^mail(\/|$)/.test(path || "") && !/^(get|list)$/.test(cmd)) fail("Messages come from the board's page. Close one with mail done or mail failed.");
  if (cmd === "get") return show(get(db, path));
  if (cmd === "list") { check(path + "/x"); return list(db, path).map(d => JSON.stringify({ id: d.path.slice(path.length + 1), updated: d.updated, data: d.data })).join("\n"); }
  if (cmd === "delete") { update(db, path, () => null); return "deleted " + path; }
  if (cmd === "set") { update(db, path, () => object(json(rest[0]))); return "saved " + path; }
  if (cmd === "merge") {
    if (!rest.length) fail("Nothing to merge.");
    const pairs = rest.map(a => /^(\w+)=([\s\S]*)$/.exec(a));
    if (rest.length > 1 && pairs.includes(null)) fail("Fields look like state=working. Quote a text with spaces, or put them all in one JSON file.");
    const fields = pairs[0] ? Object.fromEntries(pairs.map(([, k, v]) => [k, value(k, v)])) : json(rest[0]);
    report(db, check(path), fields); return "saved " + path;
  }
  if (cmd === "load") {
    let n = 0;
    for (const l of fs.readFileSync(rest[0], "utf8").split("\n").filter(Boolean)) {
      const d = JSON.parse(l), p = check(path + "/" + d.id), have = get(db, p), at = new Date(d.updatedAt).toISOString();
      if (have && have.updated >= at) continue;
      update(db, p, () => object(d.data), at); n++;
    }
    return "loaded " + n + " into " + path;
  }
  fail("Commands: get, list, merge, set, delete, load. See the top of tools/board/store.js.");
}

module.exports = { open, since, get, list, update, patch, patched };
if (require.main === module) {
  const args = process.argv.slice(2);
  (async () => args[0] === "call" ? call(args[1], args[2]) : command(open(), args))().then(console.log, e => { console.error(e.expected ? "board: " + e.message : e.stack); process.exitCode = 1; });
}
