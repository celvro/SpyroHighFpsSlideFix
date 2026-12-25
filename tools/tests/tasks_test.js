// tools/tasks.js against a throwaway database and git repo. Each entry in BREAKS puts a bug back and must make a check fail.
"use strict";
const fs = require("node:fs"), os = require("node:os"), path = require("node:path"), assert = require("node:assert");
const { execFileSync, spawn } = require("node:child_process");
const file = path.join(__dirname, "..", "tasks.js"), source = fs.readFileSync(file, "utf8");
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "tasks_"));
let n = 0;
function load(js) {
  const d = path.join(dir, "m" + ++n); fs.mkdirSync(d); fs.writeFileSync(path.join(d, "tasks.js"), js);
  process.env.SPYRO_TASKS_DB = path.join(d, "t.db");
  const m = require(path.join(d, "tasks.js")), db = m.open();
  return { m, db, file: path.join(d, "tasks.js"), run: (s, ...a) => m.command(db, a, { CLAUDE_CODE_SESSION_ID: s }), hook: (s, name, x) => m.hook(db, { session_id: s, hook_event_name: name, cwd: dir, ...x }, {}),
    all: () => JSON.parse(m.command(db, ["list", "--all", "--json"], {})), list: () => JSON.parse(m.command(db, ["list", "--json"], {})) };
}
const git = (...a) => execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@t", ...a], { cwd: dir, stdio: "pipe" });
git("init", "-q", "-b", "main"); git("commit", "-q", "--allow-empty", "-m", "a");
git("checkout", "-q", "-b", "work"); git("commit", "-q", "--allow-empty", "-m", "b");
git("branch", "fresh", "main"); git("checkout", "-q", "main"); git("branch", "open"); git("merge", "-q", "--no-ff", "-m", "m", "work");
git("checkout", "-q", "open"); git("commit", "-q", "--allow-empty", "-m", "c");

const CHECKS = {
  oneRowPerTask(t) {
    const said = t.hook("s1", "UserPromptSubmit", { prompt: "<system>x</system>\nMeasure the yeti\nmore" });
    assert.match(said, /T-1\b/); assert.equal(t.all()[0].title, "Measure the yeti");
    assert.equal(t.hook("s1", "UserPromptSubmit", { prompt: "go on" }), "");
    t.run("s1", "start", "Yeti boxing", "--pc", "yes"); assert.equal(t.all().length, 1);
    t.run("s2", "start", "Other"); t.run("s1", "set", "--status", "review", "--action", "say merge");
    const [other, yeti] = t.all(); assert.equal(other.status, "working"); assert.equal(yeti.status, "review"); assert.equal(yeti.pc, true);
    t.run("s1", "done", "measured"); assert.equal(t.all()[1].status, "done"); assert.equal(t.all()[1].action, "");
    assert.match(t.hook("s1", "UserPromptSubmit", { prompt: "thanks" }), /T-1 is closed/); assert.equal(t.all().length, 2);
    t.run("s1", "start", "Second"); assert.equal(t.all()[0].id, "T-3");
  },
  stop(t) {
    t.hook("a", "UserPromptSubmit", { prompt: "x" }); t.hook("a", "Stop", { model: "claude-opus-5-6", effort: { level: "high" } });
    assert.deepEqual([t.all()[0].status, t.all()[0].model, t.all()[0].effort], ["waiting", "opus", "high"]);
    t.hook("a", "UserPromptSubmit", { prompt: "y" }); t.run("a", "set", "--eta", "40m"); t.hook("a", "Stop", {}); assert.equal(t.all()[0].status, "working");
    t.run("a", "set", "--eta", "none"); t.hook("a", "Stop", { background_tasks: [{ id: "b" }] }); assert.equal(t.all()[0].status, "working");
    t.run("a", "set", "--status", "review"); t.run("a", "set", "--action", "say merge"); t.hook("a", "Stop", {}); assert.equal(t.all()[0].action, "say merge"); assert.equal(t.all()[0].status, "review");
    t.hook("a", "UserPromptSubmit", { prompt: "merge" }); assert.deepEqual([t.all()[0].status, t.all()[0].action], ["working", ""]);
  },
  onlyThePlayerAnswers(t) {
    t.hook("a", "UserPromptSubmit", { prompt: '<pasted_content id="1">\nFix the log\n</pasted_content>' }); assert.equal(t.all()[0].title, "Fix the log");
    t.run("a", "set", "--status", "review", "--action", "say merge");
    t.hook("a", "UserPromptSubmit", { prompt: "<system-reminder>x</system-reminder>\n<task-notification>\ndone\n</task-notification>" });
    assert.deepEqual([t.all()[0].status, t.all()[0].action], ["review", "say merge"]);
  },
  everyRowSettles(t) {
    t.run("a", "start", "A", "--eta", "40m"); t.run("a", "start", "B"); t.run("a", "start", "C"); t.hook("a", "Stop", {});
    assert.deepEqual(t.all().map(x => x.status), ["waiting", "waiting", "working"]);
    t.run("a", "set", "T-1", "--status", "review"); assert.equal(t.all()[2].eta, "");
  },
  subagentsWriteNothing(t) { t.hook("a", "UserPromptSubmit", { prompt: "x", agent_id: "h" }); assert.equal(t.all().length, 0); },
  boardCard(t) { t.hook("a", "UserPromptSubmit", { prompt: "Do it.\ndb_get the document cards/high-kills, then" }); assert.equal(t.all()[0].card, "high-kills"); },
  merged(t) {
    const want = { work: true, open: false, fresh: null };
    for (const b of Object.keys(want)) { git("checkout", "-q", b); t.hook(b, "UserPromptSubmit", { prompt: b }); }
    for (const x of t.all()) assert.strictEqual(x.merged, want[x.title], x.title);
  },
  reviewed(t) {
    git("checkout", "-q", "open"); t.hook("a", "UserPromptSubmit", { prompt: "x" }); const x = () => t.all()[0], names = [.../^\$Reviews = (.*)$/m.exec(fs.readFileSync(path.join(__dirname, "..", "Set-ReviewStamp.ps1"), "utf8"))[1].matchAll(/'([^']+)'/g)].map(m => m[1]), stamps = path.join(dir, ".git", "review-stamps"), file = path.join(stamps, x().tip + ".txt");
    fs.rmSync(stamps, { recursive: true, force: true }); assert.equal(x().reviewed, false); fs.mkdirSync(stamps);
    for (const no of names) { fs.writeFileSync(file, names.filter(n => n !== no).join("\r\n")); assert.equal(x().reviewed, false, "without " + no); }
    fs.writeFileSync(file, [...names, "stamped x", ""].join("\r\n")); assert.equal(x().reviewed, true);
  },
  checkmark(t) {
    const x = () => [t.all()[0].status, t.all()[0].read];
    t.run("a", "start", "A"); t.run("a", "done"); assert.deepEqual(x(), ["done", false]);
    t.m.markRead(t.db, 1, true); assert.deepEqual(x(), ["done", true]); t.m.markRead(t.db, 1, false); assert.deepEqual(x(), ["done", false]);
    t.m.markRead(t.db, 1, true); t.run("a", "start", "T-1"); t.run("a", "done", "again"); assert.deepEqual(x(), ["done", false]);
    t.run("a", "set", "T-1", "--status", "review"); t.m.markRead(t.db, 1, true); assert.deepEqual(x(), ["done", true]);
  },
  olderListCountsAsRead(t) {
    t.run("a", "start", "A"); t.run("a", "done"); t.run("b", "start", "B"); t.db.exec("ALTER TABLE tasks DROP COLUMN read"); const db = t.m.open();
    const r = JSON.parse(t.m.command(db, ["list", "--json"], {})); db.close(); assert.deepEqual(r.map(x => x.read), [false, true]);
  },
  quickQuestionsLeave(t) {
    t.hook("a", "UserPromptSubmit", { prompt: "what is this" }); t.run("b", "add", "Keep me");
    t.db.exec("UPDATE tasks SET updated = '2020-01-01T00:00:00.000Z'"); assert.deepEqual(t.list().map(x => x.title), ["Keep me"]);
  },
  time(t) {
    assert.equal(t.m.left(t.m.etaIn("1h30m", 0), 0), "1 h 30 min left"); assert.equal(t.m.left(t.m.etaIn("40m", 0), 45 * 60000), "5 min over");
    assert.throws(() => t.m.etaIn("soon")); assert.throws(() => t.run("a", "add", "x", "--status", "nope"));
  },
};
const BREAKS = [
  ["boardCard", "/\\bcards\\/([\\w-]+)/", "/\\bcard\\/([\\w-]+)/"], ["merged", "firstParent.has(tip) ? null : ", ""],
  ["oneRowPerTask", "c && !c.named ?", "false ?"], ["oneRowPerTask", "session = ? AND ${OPEN}", "? != '' AND ${OPEN}"],
  ["stop", " && !(r.eta && Date.parse(r.eta) > Date.now())", ""], ["stop", " && !e.background_tasks?.length", ""], ["stop", 'r.status === "working" && ', ""],
  ["onlyThePlayerAnswers", "(task-notification|", "("], ["onlyThePlayerAnswers", "(system-reminder|system)", "([\\w-]+)"], ["everyRowSettles", "if (idle(r)) write", "if (0) write"], ["everyRowSettles", "(waiting|review)$/", "(waiting)$/"], ["subagentsWriteNothing", "e.agent_id || ", ""],
  ["stop", "v = { ...v, action: null };", ";"],
  ["reviewed", ".every(x => have", ".some(x => have"], ["checkmark", "v.status ? { read: 0 } : {}", "{}"], ["olderListCountsAsRead", "; UPDATE tasks SET read = 1 WHERE status = 'done'", ""],
  ["quickQuestionsLeave", "named = 1 OR", "1 OR"], ["time", "m >= 0", "true"],
];
let failed = 0;
const attempt = (name, js) => { let t; try { t = load(js); CHECKS[name](t); } catch (e) { return e; } finally { t?.db.close(); } };

// Several sessions write at once: no write is lost and no id is given twice.
async function together() {
  const t = load(source); t.db.close();
  const codes = await Promise.all(Array.from({ length: 12 }, (_, i) => new Promise(r => spawn(process.execPath, [t.file, "add", "p" + i], { stdio: "ignore", env: process.env }).on("exit", r))));
  const db = t.m.open(), c = db.prepare("SELECT COUNT(DISTINCT title) AS n FROM tasks").get().n; db.close();
  return codes.every(x => x === 0) && c === 12 ? null : new Error(`exit codes ${codes}, ${c} of 12 written`);
}
(async () => {
  const say = (name, why) => { failed++; console.log(`FAIL ${name}: ${why}`); };
  for (const name of Object.keys(CHECKS)) { const e = attempt(name, source); if (e) say(name, e.message); }
  for (const [name, a, b] of BREAKS) {
    if (source.split(a).length !== 2) say(name, "PATCH text not found once: " + a);
    else if (!attempt(name, source.replace(a, () => b))) say(name, "passes with " + JSON.stringify(b) + " for " + a);
  }
  const e = await together(); if (e) say("together", e.message);
  fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
  console.log(`${Object.keys(CHECKS).length + 1} checks, ${BREAKS.length} breaks, ${failed} failed`);
  process.exitCode = failed ? 1 : 0;
})();
