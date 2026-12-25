// What each mod has on main that its last release doesn't, for the board's Unreleased list. The repo's .claude/nexus.json, which the
// deploy-nexus skill releases from, says where the changelog is, or (ships) which folders a repo without one releases.
"use strict";
const fs = require("node:fs"), path = require("node:path");
const { spawnSync } = require("node:child_process");

const lines = s => (s || "").split(/\r?\n/).filter(Boolean);
const quoted = s => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

// The entries under the changelog's Unreleased heading, up to the next heading of its level or above.
function section(text, heading, name) {
  const all = text.split(/\r?\n/), from = all.findIndex(l => new RegExp(`^${quoted(heading)} ${quoted(name)}\\s*$`).test(l)), out = [];
  if (from < 0) return out;
  for (const l of all.slice(from + 1)) {
    const level = /^(#+) /.exec(l)?.[1].length;
    if (level && level <= heading.length) break;
    if (/^[-*] /.test(l)) out.push(l.slice(2).trim());
    else if (/^\s+\S/.test(l) && out.length) out[out.length - 1] += " " + l.trim();
  }
  return out.map(l => l.replace(/\*\*|`/g, ""));
}

const known = new Map();
// Null when the repo isn't here or never had a release. Asks git for more than its refs only after main or a tag has moved.
function unreleased(dir) {
  const git = (...a) => { const r = spawnSync("git", a, { cwd: dir, encoding: "utf8", windowsHide: true, timeout: 10000 }); return r.status === 0 ? r.stdout : ""; };
  let raw; try { raw = fs.readFileSync(path.join(dir, ".claude", "nexus.json"), "utf8"); } catch { return null; }
  const config = JSON.parse(raw.replace(/^\uFEFF/, "")), branch = config.releaseBranch || "main";
  const refs = git("for-each-ref", "--format=%(refname) %(objectname) %(creatordate:iso-strict)", "refs/heads/" + branch, "refs/tags"), key = raw + refs;
  if (known.get(dir)?.key === key) return known.get(dir).value;
  const tag = git("describe", "--tags", "--abbrev=0", branch).trim(), log = config.changelog, since = tag + ".." + branch, ships = config.ships || [];
  const value = !tag ? null : {
    version: tag.replace(/^v/, ""), at: lines(refs).find(l => l.startsWith(`refs/tags/${tag} `))?.split(" ")[2] || "",
    items: log ? section(git("show", branch + ":" + log.path), log.heading, log.unreleased || "Unreleased") : lines(git("log", "--no-merges", "--format=%s", since, "--", ...ships)),
    // Only texts changed: players would notice nothing.
    texts: !log && lines(git("diff", "--name-only", tag, branch, "--", ...ships)).every(f => /\.(txt|md)$/i.test(f)),
  };
  known.set(dir, { key, value });
  return value;
}

module.exports = { unreleased, section };
