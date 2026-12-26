// The page's side of server.js: the documents with live updates, and the calls that start and answer sessions.
"use strict";
const Board = (() => {
  const docs = new Map(), subs = [];
  const board = { cli: "", ontrouble() {}, ontasks() {}, onreleases() {} };
  async function post(call, body) {
    let r;
    try { r = await fetch("/api/" + call, { method: "POST", headers: { "x-board": "1" }, body: JSON.stringify(body) }); }
    catch { throw new Error("The board isn't running. Start it with tools\\Open-Board.ps1."); }
    const j = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(j.message || "The board refused that.");
    return j;
  }
  const notify = c => { for (const s of subs) if (s.c === c) s.f([...docs].filter(([p]) => p.startsWith(c + "/")).map(([p, data]) => ({ id: p.slice(c.length + 1), data: () => structuredClone(data) }))); };
  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

  board.post = post;
  // f gets every document of the collection, now and after each change. The page subscribes before the first event arrives.
  board.watch = (c, f) => { subs.push({ c, f }); };
  board.again = notify;
  // Sends only what changed since the page last saw the document, so a session's own fields stay.
  board.save = async (path, value, before) => {
    const fields = {}, old = before || {};
    for (const k of new Set([...Object.keys(old), ...Object.keys(value)])) if (!same(old[k], value[k])) fields[k] = value[k] ?? null;
    if (Object.keys(fields).length) await post("doc", { path, fields });
  };
  board.remove = path => post("doc", { path, remove: true });

  const es = new EventSource("/events");
  es.addEventListener("hello", e => {
    const h = JSON.parse(e.data); board.cli = h.cli; docs.clear();
    for (const d of h.docs) docs.set(d.path, d.data);
    for (const c of new Set(subs.map(s => s.c))) notify(c);
    board.ontrouble(h.trouble);
  });
  es.addEventListener("docs", e => {
    const list = JSON.parse(e.data);
    for (const d of list) d.data === null ? docs.delete(d.path) : docs.set(d.path, d.data);
    for (const c of new Set(list.map(d => d.path.split("/")[0]))) notify(c);
  });
  es.addEventListener("tasks", e => board.ontasks(JSON.parse(e.data)));
  es.addEventListener("releases", e => board.onreleases(JSON.parse(e.data)));
  es.addEventListener("trouble", e => board.ontrouble(JSON.parse(e.data)));
  es.onerror = () => board.ontrouble("The board isn't running. Start it with tools\\Open-Board.ps1.");
  return board;
})();
