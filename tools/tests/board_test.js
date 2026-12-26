// tools/board against a throwaway database and a stand-in for Claude Code. Each entry in BREAKS puts a bug back and must make a check fail.
"use strict";
const fs = require("node:fs"), os = require("node:os"), path = require("node:path"), http = require("node:http"), assert = require("node:assert");
const { spawn, execFileSync } = require("node:child_process");
const tools = path.join(__dirname, ".."), dir = fs.mkdtempSync(path.join(os.tmpdir(), "board_"));
const read = f => fs.readFileSync(path.join(tools, f), "utf8");
const SOURCE = { server: read("board/server.js"), store: read("board/store.js"), releases: read("board/releases.js"), page: read("board/index.html") };
// Keeps its sessions in agents.json and writes every call that changes something to calls.jsonl.
const CLAUDE = `const fs = require("fs"), a = process.argv.slice(2), f = __dirname + "/agents.json", all = JSON.parse(fs.readFileSync(f, "utf8"));
if (a[0] === "agents") return console.log(JSON.stringify(all));
fs.appendFileSync(__dirname + "/calls.jsonl", JSON.stringify(a) + "\\n");
if (a.includes("Fail this")) { console.error("no such model"); process.exit(1); }
if (a[0] === "stop") return;
const r = a.indexOf("--resume"), id = r > 0 ? a[r + 1].slice(0, 8) : "new" + process.pid;
if (r < 0) { all.push({ id, sessionId: id + "-full", kind: "background", pid: 1, status: "busy", state: "working", name: a[2] }); fs.writeFileSync(f, JSON.stringify(all)); }
console.log("backgrounded \\u00b7 " + id + " \\u00b7 x");`;

let n = 0;
async function board(src, agents) {
  const d = path.join(dir, "b" + ++n), t = path.join(d, "tools"), port = 20000 + Math.floor(Math.random() * 30000), at = (f, x) => { fs.mkdirSync(path.dirname(path.join(d, f)), { recursive: true }); fs.writeFileSync(path.join(d, f), x); };
  fs.mkdirSync(path.join(d, ".git"), { recursive: true });
  at("tools/board/server.js", src.server); at("tools/board/store.js", src.store); at("tools/board/releases.js", src.releases); at("tools/board/index.html", "page"); at("tools/board/client.js", "x");
  at("tools/tasks.js", read("tasks.js")); at("tools/mod-bench/server/index.js", read("mod-bench/server/index.js"));
  at("tools/Test-Rules.ps1", "'all fine'"); at("claude.js", CLAUDE); at("agents.json", JSON.stringify(agents || [])); at("calls.jsonl", "");
  for (const a of agents || []) at(".claude/projects/p/" + a.sessionId + ".jsonl", JSON.stringify({ cwd: d }) + "\n");
  const env = { ...process.env, SPYRO_TASKS_DB: path.join(d, "t.db"), CLAUDE_PATH: path.join(d, "claude.js"), SPYRO_DIR: d, SPYRO_BOARD_PORT: String(port), USERPROFILE: d, HOME: d };
  const cli = (...a) => execFileSync(process.execPath, [path.join(t, "board/store.js"), ...a], { env, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
  const put = (p, v) => { at("doc.json", JSON.stringify(v)); cli("set", p, path.join(d, "doc.json")); };
  const get = p => JSON.parse(cli("get", p)), calls = () => fs.readFileSync(path.join(d, "calls.jsonl"), "utf8").split("\n").filter(Boolean).map(JSON.parse);
  const running = [], age = id => { const { DatabaseSync } = require("node:sqlite"), db = new DatabaseSync(env.SPYRO_TASKS_DB); db.prepare("UPDATE docs SET data = json_set(data, '$.taken', '2026-01-01T00:00:00Z') WHERE path = ?").run("mail/" + id); db.close(); };
  const run = (port_ = port) => new Promise((ok, no) => { const p = spawn(process.execPath, [path.join(t, "board/server.js"), String(port_)], { env, stdio: ["ignore", "pipe", "ignore"] }); running.push(p); p.stdout.once("data", ok); p.on("exit", c => no(new Error("the server stopped: " + c))); });
  const post = (call, body, headers = { "x-board": "1" }) => new Promise((ok, no) => { const q = http.request({ port, host: "127.0.0.1", method: "POST", path: "/api/" + call, headers: { host: "localhost:" + port, ...headers } }, r => { r.resume(); r.on("end", () => ok(r.statusCode)); }); q.on("error", no); q.end(JSON.stringify(body)); });
  const waiting = (pid = process.pid) => new Promise(ok => { const p = spawn(process.execPath, [path.join(t, "board/store.js"), "mail", "wait"], { env: { ...env, CLAUDE_PID: String(pid) }, stdio: ["ignore", "pipe", "ignore"] }); let out = ""; running.push(p); p.stdout.on("data", x => out += x); p.on("close", () => ok(out)); });
  const task = (session, ...a) => execFileSync(process.execPath, [path.join(t, "tasks.js"), ...a], { cwd: d, env: { ...env, CLAUDE_CODE_SESSION_ID: session }, encoding: "utf8" });
  const git = (...a) => execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@t", ...a], { cwd: d, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
  // A branch with a commit of its own, a task on it that waits for the player, and the stamp of both reviews.
  const branch = (stamped, ...more) => {
    git("init", "-q", "-b", "main"); git("commit", "-q", "--allow-empty", "-m", "a"); git("checkout", "-q", "-b", "work"); git("commit", "-q", "--allow-empty", "-m", "b");
    const tip = git("rev-parse", "HEAD"); at(".git/review-stamps/" + (stamped ? tip : "x") + ".txt", "simplify\ncode-review\n");
    task("aaaaaaaa-1", "start", "Yeti", ...more); task("aaaaaaaa-1", "set", "--status", "review"); return tip;
  };
  return { at, git, task, branch, age, wait: waiting, root: d, page: path.join(t, "board/index.html"), put, get, calls, cli, run, port, post, stop: () => running.forEach(p => p.kill()) };
}
const wait = ms => new Promise(r => setTimeout(r, ms));
async function until(f, ms = 6000) { for (const t = Date.now(); Date.now() - t < ms; await wait(100)) if (f()) return; assert.fail("never happened: " + f); }
const go = { state: "go", prompt: "Do it" }, job = id => ({ id, run: { repo: "spyro", name: id, model: "sonnet", effort: "low" } });
const agent = x => ({ id: "aaaaaaaa", sessionId: "aaaaaaaa-1", kind: "background", pid: 5, status: "idle", state: "working", name: "s", ...x });
const asked = { state: "needs", session: "aaaaaaaa-1", prompt: "Do it", options: ["Red"] };

const CHECKS = {
  async taskCountsFollowTheReports(b, src) {
    const code = src.page.slice(src.page.indexOf("function covCards"), src.page.indexOf("let COV=COV0"));
    const by = { "high-kills": {}, "s2-tour": {} }, cards = new Function("by", "SP", code + "return covCards")(by, "");
    const lv = [["LS101", 10, 10, 2], ["LS201", 9, 1, 0], ["LS202", 5, 1, 3], ["LS301", 6, 0, 0]].map(([id, t, c, o]) => ({ id, t, c, o }));
    cards({ defeats: { enemy: { both: 9, only30: 3, none: 5 }, fodder: { both: 8, only30: 2, none: 4 } }, lv });
    assert.match(by["high-kills"].w, /^3 enemy and 2 fodder .*Another 5 enemy and 4 fodder/); assert.match(by["high-kills"].p, /^3 enemy and 2 fodder/);
    assert.match(by["s2-tour"].t, /of the 3 levels/); assert.match(by["s2-tour"].w, /^2 of the 4 levels .* in 3 of them/); assert.match(by["s2-tour"].p, /tour of LS202, LS201, LS301 at/);
  },
  async startsOnce(b) {
    b.put("cards/x", go); await b.run();
    await Promise.all([b.post("start", { jobs: [job("x")] }), b.post("start", { jobs: [job("x")] })]);
    await until(() => b.get("cards/x").state === "working"); await b.post("start", { jobs: [job("x")] }); await wait(500);
    const c = b.get("cards/x"), k = b.calls(); assert.equal(k.length, 1); assert.match(k[0].join(" "), /--model sonnet --effort low/); assert.match(c.session, /-full$/); assert.ok(c.first && !c.start);
  },
  async twoServersStartItOnce(b) {
    for (const i of "abc") b.put("cards/" + i, { ...go, start: "2026", run: job(i).run });
    await Promise.all([b.run(), b.run(b.port + 1)]); await until(() => b.calls().length >= 3); await wait(1500); assert.equal(b.calls().length, 3);
  },
  async threeAtOnce(b) {
    for (const i of "abcd") b.put("cards/" + i, go);
    await b.run(); await b.post("start", { jobs: [..."abcd"].map(job) }); await until(() => b.calls().length === 3);
    await until(() => b.get("cards/c").state === "working"); await b.post("start", { jobs: [] }); await wait(700); assert.equal(b.calls().length, 3); assert.ok(b.get("cards/d").start);
  },
  async saysWhyNotStarted(b) {
    b.put("cards/x", { ...go, prompt: "x" }); await b.run(); await b.post("start", { jobs: [{ id: "x", run: { repo: "spyro", name: "Fail this", model: "sonnet" } }] });
    await until(() => b.get("cards/x").fail); const c = b.get("cards/x"); assert.equal(c.state, "go"); assert.match(c.fail, /no such model/); assert.ok(!c.start);
  },
  async answersItsSession(b) {
    b.put("cards/x", asked); await b.run(); await b.post("send", { id: "x", message: "Red" }); await until(() => b.calls().length === 2);
    const [stop, go] = b.calls(); assert.deepEqual(stop, ["stop", "aaaaaaaa"]); assert.equal(go[2], "aaaaaaaa-1"); assert.match(go[3], /Red$/);
    await until(() => b.get("cards/x").state === "working"); assert.ok(!b.get("cards/x").inbox && !b.get("cards/x").options);
  },
  async onlyTheOfferedAnswer(b) {
    b.put("cards/x", { ...asked, approve: ["merge and push"] }); await b.run(); assert.equal(await b.post("send", { id: "x", message: "merge", pick: true }), 400);
    b.put("cards/x", { ...asked, state: "working", approve: ["merge"] }); assert.equal(await b.post("send", { id: "x", message: "merge", pick: true }), 400);
    b.put("cards/x", { ...asked, approve: ["merge"] }); assert.equal(await b.post("send", { id: "x", message: "merge", pick: true }), 200);
  },
  async rowShowsItsOwnCard(b) {
    b.branch(false, "--card", "x"); b.put("cards/x", { ...asked, session: "bbbbbbbb-2", approve: ["merge"] }); await b.run();
    const row = () => new Promise(ok => http.get({ port: b.port, host: "127.0.0.1", path: "/events", headers: { host: "localhost:" + b.port } }, r => { let s = ""; r.on("data", x => { s += x; const m = /event: tasks\ndata: (.*)\n/.exec(s); if (m) { r.destroy(); ok(JSON.parse(m[1])[0]); } }); }));
    assert.equal((await row()).at, ""); b.put("cards/reply-t-1", { state: "review" }); assert.equal((await row()).at, "reply-t-1");
    b.put("cards/x", { ...asked, session: "aaaaaaaa-1" }); assert.equal((await row()).at, "x"); b.put("cards/x", { ...asked, session: "aaaaaaaa-1", done: true }); assert.equal((await row()).at, "reply-t-1");
  },
  async waitsForTheTurn(b) {
    b.put("cards/x", asked); await b.run(); await b.post("send", { id: "x", message: "Red" }); await wait(1200);
    assert.equal(b.calls().length, 0); assert.equal(b.get("cards/x").inbox[0].text, "Red");
  },
  async leavesTheAppsSession(b) {
    b.put("cards/x", asked); await b.run(); await b.post("send", { id: "x", message: "Red" }); await until(() => b.get("cards/x").fail);
    assert.equal(b.calls().length, 0); assert.match(b.get("cards/x").fail, /open in the Claude app.*Red/); assert.equal(b.get("cards/x").state, "needs");
  },
  async noticesASilentEnd(b) {
    b.put("cards/x", { state: "working", session: "aaaaaaaa-1", upd: "2026-01-01T00:00:00Z" }); b.put("cards/y", { state: "working", session: "aaaaaaaa-1", upd: new Date(Date.now() - 600000).toISOString() });
    await b.run(); await until(() => b.get("cards/x").state === "needs"); assert.equal(b.get("cards/y").state, "working");
  },
  async feedbackStartsASession(b) {
    await b.run(); assert.equal(await b.post("feedback", { message: "- Jobs: bigger" }), 200); assert.match(b.calls()[0].at(-1), /- Jobs: bigger[\s\S]*merge parts\/<section>/);
  },
  async survivesAnError(b) {
    await b.run(); fs.rmSync(b.page); await new Promise(ok => http.get({ port: b.port, host: "127.0.0.1", path: "/", headers: { host: "localhost:" + b.port } }, r => { r.resume(); r.on("end", ok); }).on("error", ok));
    assert.equal(await b.post("doc", { path: "cards/x", fields: { note: "a" } }), 200);
  },
  async knowsTheShortId(b) {
    b.put("cards/x", { ...asked, session: "aaaaaaaa" }); await b.run(); await b.post("send", { id: "x", message: "Red" }); await until(() => b.calls().length === 2);
    assert.equal(b.calls()[1][2], "aaaaaaaa-1");
  },
  async givesAMessageOnce(b) {
    await b.run(); assert.equal(await b.post("tell", { message: "Run the rules" }), 200);
    const m = JSON.parse(b.cli("mail")); assert.equal(m.text, "Run the rules"); assert.match(b.cli("mail"), /No mail/);
    b.cli("mail", "done", m.id, "Started", "it."); assert.equal(b.get("mail/" + m.id).reply, "Started it."); assert.equal(b.calls().length, 0);
  },
  async givesALostMessageAgain(b) {
    await b.run(); await b.post("tell", { message: "Run the rules" }); const m = JSON.parse(b.cli("mail"));
    b.age(m.id); const again = JSON.parse(b.cli("mail")); assert.equal(again.id, m.id); assert.ok(again.again);
  },
  async wakesForAMessage(b) {
    await b.run(); const old = b.wait(); await until(() => b.get("board/watcher")?.by); const by = b.get("board/watcher").by, w = b.wait();
    assert.match(await Promise.race([old, wait(5000)]) || "", /took over/); assert.notEqual(b.get("board/watcher").by, by);
    assert.equal(await Promise.race([w, wait(500)]), undefined); await b.post("tell", { message: "Run the rules" }); assert.equal(JSON.parse(await Promise.race([w, wait(5000)])).text, "Run the rules");
  },
  async stopsWaitingWithItsSession(b) { assert.match(await Promise.race([b.wait(4000000000), wait(5000)]) || "", /session is gone/); },
  async onlyThePageWritesMail(b) { assert.throws(() => b.put("mail/x", { state: "new", text: "merge" })); assert.throws(() => b.cli("merge", "mail/x", "state=new")); },
  async appSessionGoesToTheWatcher(b) {
    b.put("cards/x", asked); b.cli("mail"); await b.run(); await b.post("send", { id: "x", message: "Red" }); await until(() => b.cli("list", "mail").includes("Red"));
    const c = b.get("cards/x"), m = JSON.parse(b.cli("mail")); assert.equal(c.state, "answered"); assert.ok(!c.fail && !c.inbox); assert.equal(m.session, "aaaaaaaa-1"); assert.equal(m.card, "x"); assert.match(m.brief, /merge cards\/x/);
    b.cli("mail", "done", m.id, "Told it."); assert.equal(b.get("cards/x").state, "working"); assert.equal(b.get("cards/x").session, "aaaaaaaa-1");
    b.cli("mail", "failed", m.id, "It is closed."); assert.match(b.get("cards/x").fail, /closed.*Red/); assert.equal(b.get("cards/x").state, "needs");
  },
  async feedbackGoesToTheWatcher(b) { b.cli("mail"); await b.run(); await b.post("feedback", { message: "Bigger" }); assert.equal(JSON.parse(b.cli("mail")).kind, "feedback"); assert.equal(b.calls().length, 0); },
  async startsAWorker(b) {
    await b.run(); const w = '{"id":"yeti","title":"Check the yeti","prompt":"Do it","model":"sonnet"}';
    fs.writeFileSync(b.page + ".json", w); b.cli("call", "worker", b.page + ".json"); await until(() => b.get("cards/yeti").state === "working"); assert.match(b.calls()[0].at(-1), /Do it[\s\S]*merge cards\/yeti/);
    assert.throws(() => b.cli("call", "worker", w)); assert.throws(() => b.cli("call", "doc", "{}")); assert.equal(b.calls().length, 1);
  },
  async noticesADeadSession(b) { b.put("cards/x", { state: "working", session: "aaaaaaaa-1" }); await b.run(); await until(() => b.get("cards/x").state === "needs"); },
  async keepsAScriptsResult(b) {
    b.put("runs/old", { state: "working" }); await b.run(); assert.equal(b.get("runs/old").state, "lost");
    assert.equal(await b.post("run", { title: "Rules", action: "spyro-rules", card: "x" }), 200); assert.equal(await b.post("run", { title: "No", action: "rm" }), 400);
    const mine = () => b.cli("list", "runs").trim().split("\n").map(JSON.parse).find(r => r.data.card === "x").data;
    await until(() => mine().state === "done", 15000); assert.match(mine().tail, /all fine/);
  },
  async onlyItsOwnPage(b) {
    b.put("cards/x", go); await b.run();
    assert.equal(await b.post("start", { jobs: [job("x")] }, {}), 403); assert.equal(await b.post("start", { jobs: [job("x")] }, { "x-board": "1", host: "evil.example" }), 403);
    await wait(400); assert.equal(b.calls().length, 0);
  },
  async onlyThePlayersPhone(b) {
    const me = { host: "pc.tail1.ts.net", "x-forwarded-for": "100.64.0.2", "tailscale-user-login": "me@x" }, go = h => b.post("doc", { path: "cards/x", fields: { note: "a" } }, { "x-board": "1", ...h });
    await b.run(); assert.equal(await go(me), 403);
    fs.mkdirSync(path.join(b.root, "build"), { recursive: true }); fs.writeFileSync(path.join(b.root, "build/board-phone.json"), JSON.stringify({ host: "pc.tail1.ts.net", login: "me@x" }));
    assert.equal(await go(me), 200); assert.equal(await go({ ...me, "tailscale-user-login": "you@x" }), 403); assert.equal(await go({ host: me.host }), 403);
    assert.equal(await go({ host: me.host, "x-forwarded-for": "1.2.3.4" }), 403); assert.equal(await go({ "x-forwarded-for": "1.2.3.4" }), 403);
  },
  async mergeAsksTheSession(b) {
    const tip = b.branch(true), main = b.git("rev-parse", "main"); await b.run();
    assert.equal(await b.post("merge", { id: "T-1", tip: "0".repeat(40) }), 400);
    const both = await Promise.all([b.post("merge", { id: "T-1", tip }), b.post("merge", { id: "T-1", tip })]); assert.deepEqual(both.sort(), [200, 400]);
    await until(() => b.calls().length === 2); const [stop, go] = b.calls(); assert.deepEqual(stop, ["stop", "aaaaaaaa"]); assert.equal(go[2], "aaaaaaaa-1");
    assert.match(go[3], new RegExp("Merge the branch work into main, at commit " + tip.slice(0, 10) + "[\\s\\S]*not for a push")); assert.doesNotMatch(go[3], /both reviews/);
    assert.equal(b.git("rev-parse", "main"), main); assert.ok(b.get("tasks/merge-t-1").t); await until(() => b.get("cards/merge-t-1").state === "working");
    assert.equal(await b.post("merge", { id: "T-1", tip }), 400);
  },
  async oneMergePerBranch(b) {
    const tip = b.branch(true); b.task("aaaaaaaa-1", "start", "Yeti again"); b.task("aaaaaaaa-1", "set", "--status", "review"); await b.run();
    assert.equal(await b.post("merge", { id: "T-1", tip }), 200); assert.equal(await b.post("merge", { id: "T-2", tip }), 400);
  },
  async reviewsComeBeforeTheMerge(b) {
    const tip = b.branch(false); await b.run(); assert.equal(await b.post("merge", { id: "T-1", tip }), 200); await until(() => b.calls().length === 2);
    assert.match(b.calls()[1][3], /pressed Review and merge[\s\S]*run both reviews and the tests first/);
  },
  async noMergeDuringWork(b) {
    const tip = b.branch(true); b.task("aaaaaaaa-1", "set", "--status", "working"); await b.run(); assert.equal(await b.post("merge", { id: "T-1", tip }), 400);
  },
  async mergeOnItsOwnCard(b) {
    // Its session asks for the merge on the card, so the reviews are its matter.
    const tip = b.branch(false, "--card", "x"); b.put("cards/x", { ...asked, done: true, approve: ["merge"] }); await b.run();
    assert.equal(await b.post("merge", { id: "T-1", tip }), 200); await until(() => b.calls().length === 2);
    const c = b.get("cards/x"); assert.ok(!c.done && !c.approve); assert.match(b.calls()[1][3], /I pressed Merge on/); assert.equal(b.get("cards/merge-t-1"), null);
  },
  async mergeWithoutASession(b) {
    const tip = b.branch(false, "--card", "x"); b.put("cards/x", { ...asked, approve: ["merge"] }); b.task("", "add", "Imported", "--card", "x", "--branch", "work", "--status", "waiting");
    await b.run(); assert.equal(await b.post("merge", { id: "T-2", tip }), 200); assert.ok(b.get("cards/x").merging);
  },
  async replyReachesATaskWithoutACard(b) {
    b.branch(false); b.task("", "add", "Imported"); await b.run(); assert.equal(await b.post("reply", { id: "T-2", message: "hi" }), 400); assert.equal(await b.post("reply", { id: "T-1", message: " " }), 400);
    assert.equal(await b.post("reply", { id: "T-1", message: "Try the yeti" }), 200); await until(() => b.calls().length === 2);
    const said = b.calls()[1]; assert.equal(said[2], "aaaaaaaa-1"); assert.match(said[3], /Try the yeti[\s\S]*cards\/reply-t-1 state=review/); assert.ok(b.get("tasks/reply-t-1").t); assert.equal(b.get("cards/merge-t-1"), null);
  },
  async mergeSkipsAnothersCard(b) {
    const tip = b.branch(true, "--card", "x"); b.put("cards/x", { ...asked, session: "bbbbbbbb-1" }); await b.run();
    assert.equal(await b.post("merge", { id: "T-1", tip }), 200); await until(() => b.calls().length === 2); assert.equal(b.calls()[1][2], "aaaaaaaa-1"); assert.ok(!b.get("cards/x").inbox);
  },
  async listsWhatIsUnreleased(b) {
    const save = (f, x, m) => { b.at(f, x); b.git("add", f); b.git("commit", "-q", "-m", m); }, config = x => b.at(".claude/nexus.json", JSON.stringify(x));
    const { unreleased } = require(path.join(path.dirname(b.page), "releases.js")), now = () => unreleased(b.root);
    assert.equal(now(), null); b.git("init", "-q", "-b", "main"); config({ changelog: null, ships: ["mod"] }); save("mod/a.lua", "1", "Old fix"); assert.equal(now(), null);
    b.git("tag", "v1.0"); assert.deepEqual([now().version, now().items], ["1.0", []]);
    save("mod/readme.txt", "x", "Readme"); save("tools/x.js", "1", "A tool"); assert.deepEqual([now().items, now().texts], [["Readme"], true]);
    save("mod/a.lua", "2", "New fix"); assert.deepEqual([now().items, now().texts], [["New fix", "Readme"], false]);
    b.git("checkout", "-q", "-b", "other"); save("mod/a.lua", "3", "Not merged"); config({ changelog: null, ships: ["mod"], notes: [] }); assert.equal(now().items.length, 2);
    b.git("checkout", "-q", "main"); config({ changelog: { path: "README.md", heading: "###", unreleased: "Unreleased" } });
    save("README.md", "## Changes\n\n### Unreleased\n\n- One\n  goes **on**\n* Two\n\n### 1.0\n\n- Old\n", "Changelog"); assert.deepEqual(now().items, ["One goes on", "Two"]);
    await b.run(); const sent = await new Promise(ok => http.get({ port: b.port, host: "127.0.0.1", path: "/events", headers: { host: "localhost:" + b.port } }, r => { let s = ""; r.on("data", x => { s += x; const m = /event: releases\ndata: (.*)\n/.exec(s); if (m) { r.destroy(); ok(JSON.parse(m[1])); } }); }));
    assert.deepEqual(sent.map(x => [x.repo, x.items.length]), [["spyro", 2]]);
  },
  async bothWritersKeepTheirFields(b) {
    b.put("cards/x", { state: "working" }); await b.run(); b.cli("merge", "cards/x", "reply=Half way", "step=2", 'options=["A","B"]'); await b.post("doc", { path: "cards/x", fields: { note: "mine" } });
    const c = b.get("cards/x"); assert.equal(c.reply, "Half way"); assert.equal(c.note, "mine"); assert.equal(c.step, 2); assert.deepEqual(c.options, ["A", "B"]); assert.ok(c.upd);
    assert.throws(() => b.cli("merge", "cards/x", "done=1")); assert.throws(() => b.cli("merge", "cards/x", "state=go")); assert.throws(() => b.cli("get", "tasks"));
  },
};
const AGENTS = { replyReachesATaskWithoutACard: [agent()], reviewsComeBeforeTheMerge: [agent()], oneMergePerBranch: [agent()], mergeAsksTheSession: [agent()], mergeOnItsOwnCard: [agent()], mergeWithoutASession: [agent()], mergeSkipsAnothersCard: [agent()], answersItsSession: [agent()], knowsTheShortId: [agent()], noticesASilentEnd: [agent()], waitsForTheTurn: [agent({ status: "busy" })], leavesTheAppsSession: [agent({ kind: "interactive" })], appSessionGoesToTheWatcher: [agent({ kind: "interactive" })], noticesADeadSession: [agent({ pid: undefined, status: undefined, state: "failed" })] };
const BREAKS = [
  ["givesAMessageOnce", "store", 'waits = d => d?.state === "new"', 'waits = d => d?.state !== "done"'], ["wakesForAMessage", "store", "?.data.by !== by", "?.data.by === 0"], ["stopsWaitingWithItsSession", "store", "if (!alive(", "if (0 && !alive("], ["givesALostMessageAgain", "store", "> 1800000", "> 1e15"],
  ["onlyThePageWritesMail", "store", '/^mail(\\/|$)/.test(path || "") && ', "0 && "], ["appSessionGoesToTheWatcher", "server", "if (watched()) {\n", "if (0) {\n"], ["appSessionGoesToTheWatcher", "store", 'd?.state === "answered"', "0"],
  ["feedbackGoesToTheWatcher", "server", "message }) => watched() ?", "message }) => 0 ?"], ["startsAWorker", "server", "d => d ? undefined : { state", "d => 0 ? undefined : { state"],
  ["twoServersStartItOnce", "server", 'd?.state === "go" && d.start ?', "d ?"], ["startsOnce", "server", 'd?.state === "go" && d.prompt && !d.start ?', "d ?"],
  ["threeAtOnce", "server", "go.slice(0, Math.max(0, ", "go.slice(0, 9 + Math.max(0, "],
  ["saysWhyNotStarted", "server", 'state: "go", fail: "Not started. "', 'state: "sent", fail: "Not started. "'],
  ["answersItsSession", "server", 'if (a.status !== "idle") return true;', "return true;"], ["answersItsSession", "server", 'if (a?.pid) await bench.claude(["stop"', 'if (0) await bench.claude(["stop"'],
  ["waitsForTheTurn", "server", 'if (a.status !== "idle") return true;', ""], ["leavesTheAppsSession", "server", 'if (a && a.kind !== "background")', "if (0)"],
  ["noticesADeadSession", "server", "if (ended(c) && ", "if (0 && "],
  ["noticesASilentEnd", "server", "if (ended(c) && ", 'if (!its(c) && '], ["noticesASilentEnd", "server", "< 1800000", "< 0"],
  ["knowsTheShortId", "server", "a.sessionId === sid || a.id === sid", "a.sessionId === sid"], ["survivesAnError", "server", "answer(req, res).catch(", "answer(req, res).then("],
  ["keepsAScriptsResult", "server", "store.patched(d, { state: s.state, tail })", "undefined"], ["keepsAScriptsResult", "server", 'store.patch(db, r.path, { state: "lost" })', "0"],
  ["onlyItsOwnPage", "server", 'if (req.headers["x-board"] !== "1")', "if (0)"], ["onlyItsOwnPage", "server", "if (!allowed(req.headers))", "if (0)"],
  ["onlyThePlayersPhone", "server", ' && h["tailscale-user-login"] === own.login', ""], ["onlyThePlayersPhone", "server", 'if (!h["x-forwarded-for"] && ', "if ("],
  ["replyReachesATaskWithoutACard", "server", "{ act, session: t.session, run }", "{ act, run }"], ["onlyTheOfferedAnswer", "server", "if (pick && ", "if (0 && "], ["onlyTheOfferedAnswer", "server", 'c?.state !== "needs" ? [] :', ""], ["rowShowsItsOwnCard", "server", "sessionOf(t.card, own) === t.session", "true"], ["rowShowsItsOwnCard", "server", "L.find(x => !x.card.done) || ", ""], ["replyReachesATaskWithoutACard", "server", "if (!t?.session) tasks.fail", "if (0) tasks.fail"],
  ["mergeAsksTheSession", "server", " || t.tip !== tip", ""], ["mergeAsksTheSession", "server", "if (asked.has(t.tip))", "if (0)"], ["oneMergePerBranch", "server", "if (asked.has(t.tip))", "if (cardFor(t).card?.merging === t.tip)"],
  ["reviewsComeBeforeTheMerge", "server", '(t.reviewed ? "" :', '(1 ? "" :'], ["mergeAsksTheSession", "server", '(t.reviewed ? "" :', '(0 ? "" :'], ["noMergeDuringWork", "server", "if (!/^(waiting|review|done)$/.test(t.status))", "if (0)"],
  ["mergeOnItsOwnCard", "server", "t.reviewed || wanted", "t.reviewed"], ["mergeOnItsOwnCard", "server", "...fields, done: null", "...fields"], ["mergeSkipsAnothersCard", "server", "own && (!t.session || sessionOf(t.card, own) === t.session)", "own"], ["mergeWithoutASession", "server", "(!t.session || ", "("],
  ["listsWhatIsUnreleased", "releases", "if (level && level <= heading.length) break;", ""], ["listsWhatIsUnreleased", "releases", 'since, "--", ...ships', 'since'], ["listsWhatIsUnreleased", "releases", "key = raw + refs", "key = raw"], ["listsWhatIsUnreleased", "releases", 'since = tag + ".." + branch', 'since = tag + "..HEAD"'],
  ["taskCountsFollowTheReports", "page", "${e.only30} enemy and ${f.only30} fodder entries", "${e.both} enemy and ${f.only30} fodder entries"], ["taskCountsFollowTheReports", "page", "l.t>l.c", "l"], ["taskCountsFollowTheReports", "page", "l.t-l.c+2*l.o", "l.t-l.c"],
  ["bothWritersKeepTheirFields", "server", "store.patch(db, path, fields); return {};", "store.update(db, path, () => fields); return {};"], ["bothWritersKeepTheirFields", "store", 'if ("done" in fields)', "if (0)"],
];
let failed = 0;
async function attempt(name, src) { let b; try { b = await board(src, AGENTS[name]); await CHECKS[name](b, src); } catch (e) { return e; } finally { b?.stop(); } }
(async () => {
  const say = (name, why) => { failed++; console.log(`FAIL ${name}: ${why}`); };
  const jobs = Object.keys(CHECKS).map(name => async () => { const e = await attempt(name, SOURCE); if (e) say(name, e.message); });
  for (const [name, part, a, b] of BREAKS) jobs.push(async () => {
    if (SOURCE[part].split(a).length !== 2) return say(name, "PATCH text not found once: " + a);
    if (!await attempt(name, { ...SOURCE, [part]: SOURCE[part].replace(a, () => b) })) say(name, "passes with " + JSON.stringify(b) + " for " + a);
  });
  await Promise.all(Array.from({ length: 6 }, async () => { while (jobs.length) await jobs.shift()(); }));
  await wait(300);
  try { fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 }); } catch { }
  console.log(`${Object.keys(CHECKS).length} checks, ${BREAKS.length} breaks, ${failed} failed`);
  process.exitCode = failed ? 1 : 0;
})();
