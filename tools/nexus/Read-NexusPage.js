// Reads the Posts and Bugs tabs of the mod's Nexus page and returns them as one JSON string.
//
// Run it in a browser tab that is on www.nexusmods.com (any page; signing in is not needed): paste the
// whole file as the code of the built-in browser's javascript_tool. Plain HTTP from PowerShell gets a
// Cloudflare 403, and neither Nexus API has mod comments or mod bug reports (v1 has no such endpoint;
// v2 GraphQL's commentThread/searchComments only know the new comment system, and its bug reports are
// collection bug reports), so the page's own widget endpoints, fetched from inside the page, are the
// only source. Hand the result to tools/Get-NexusReports.ps1 -Snapshot <file>.
//
// Endpoints (the ones the mod page itself loads; they return a page fragment only with
// X-Requested-With, a full page without it):
//   GET  /Core/Libs/Common/Widgets/CommentContainer?object_id=MOD&object_type=1&thread_id=T&game_id=G&tabbed=1&page=N&skip_opening_post=0
//        comments newest first (stickies on top), li.comment#comment-<id>, replies nested inside.
//   GET  /Core/Libs/Common/Widgets/ModBugsTab?id=MOD&game_id=G   (10 per page, sorted by last reply)
//        tr.mod-issue-row#issue_<id>: title, status, reply count, mod version, last post time.
//   POST /Core/Libs/Common/Widgets/ModBugReplyList  issue_id=<id>
//        the report (li#bug-issue-tile-<id>) followed by its replies, each li.comment.
// The thread id is on the Posts tab (thread_id=...) and does not change.
(async () => {
  const CFG = { gameId: 2943, gameDomain: 'spyroreignitedtrilogy', modId: 286, threadId: 17364786,
                commentPages: 2, bugPages: 1 };
  const XHR = { 'X-Requested-With': 'XMLHttpRequest' };
  const base = 'https://www.nexusmods.com';
  const modUrl = `${base}/${CFG.gameDomain}/mods/${CFG.modId}`;
  const parse = html => new DOMParser().parseFromString(html, 'text/html');
  const text = el => {
    if (!el) return '';
    const c = el.cloneNode(true);
    c.querySelectorAll('br').forEach(b => b.replaceWith('\n'));
    c.querySelectorAll('p,div,li').forEach(b => b.append('\n'));
    return c.textContent.replace(/ /g, ' ').replace(/[ \t]+/g, ' ').replace(/ *\n */g, '\n')
      .replace(/\n{3,}/g, '\n\n').trim();
  };
  const unixDate = t => t && t.dataset.date ? new Date(Number(t.dataset.date) * 1000).toISOString() : null;
  const errors = [];

  const comments = [];
  const seenComment = new Set();
  for (let page = 1; page <= CFG.commentPages; page++) {
    const url = `/Core/Libs/Common/Widgets/CommentContainer?object_id=${CFG.modId}&object_type=1` +
      `&thread_id=${CFG.threadId}&game_id=${CFG.gameId}&tabbed=1&page=${page}&skip_opening_post=0`;
    let doc;
    try {
      const r = await fetch(url, { headers: XHR });
      if (!r.ok) { errors.push(`comments page ${page}: HTTP ${r.status}`); break; }
      doc = parse(await r.text());
    } catch (e) { errors.push(`comments page ${page}: ${e}`); break; }
    const items = doc.querySelectorAll('li.comment[id^="comment-"]');
    if (!items.length) break;
    for (const li of items) {
      const id = li.id.replace('comment-', '');
      if (seenComment.has(id)) continue;
      seenComment.add(id);
      const parentLi = li.parentElement && li.parentElement.closest('li.comment[id^="comment-"]');
      comments.push({
        id,
        parentId: parentLi ? parentLi.id.replace('comment-', '') : null,
        author: text(li.querySelector('.comment-name')),
        date: unixDate(li.querySelector('.comment-content time')),
        sticky: !/none/.test((li.querySelector(`#sticky-comment-label-${id}`) || { getAttribute: () => 'none' }).getAttribute('style') || ''),
        text: text(li.querySelector('.comment-content-text')),
        url: `${modUrl}?tab=posts&jump_to_comment=${id}`,
      });
    }
  }

  const bugs = [];
  for (let page = 1; page <= CFG.bugPages; page++) {
    const url = `/Core/Libs/Common/Widgets/ModBugsTab?id=${CFG.modId}&game_id=${CFG.gameId}&page=${page}`;
    let doc;
    try {
      const r = await fetch(url, { headers: XHR });
      if (!r.ok) { errors.push(`bugs page ${page}: HTTP ${r.status}`); break; }
      doc = parse(await r.text());
    } catch (e) { errors.push(`bugs page ${page}: ${e}`); break; }
    const rows = doc.querySelectorAll('tr.mod-issue-row');
    if (!rows.length) break;
    for (const tr of rows) {
      const id = tr.dataset.issueId;
      const bug = {
        id,
        title: text(tr.querySelector('.issue-title')),
        status: text(tr.querySelector('.table-bug-status')),
        priority: text(tr.querySelector('.table-bug-priority')),
        version: text(tr.querySelector('.table-bug-version')),
        replyCount: Number(text(tr.querySelector('.table-bug-replies'))) || 0,
        lastPost: unixDate(tr.querySelector('.table-bug-post time')),
        url: `${modUrl}?tab=bugs`,
        author: null, date: null, text: null, replies: [],
      };
      try {
        const r = await fetch('/Core/Libs/Common/Widgets/ModBugReplyList', {
          method: 'POST', headers: { ...XHR, 'Content-Type': 'application/x-www-form-urlencoded' },
          body: `issue_id=${encodeURIComponent(id)}`,
        });
        const d = parse(`<table><tr>${await r.text()}</tr></table>`);
        const posts = [...d.querySelectorAll('li.comment')].map(li => {
          const c = li.querySelector('.comment-content');
          const t = c && c.querySelector('time');
          const date = t ? (t.getAttribute('datetime') || '').replace(' ', 'T') : null;
          if (t) t.remove();
          return { id: li.id.replace(/^\D+/, ''), author: text(li.querySelector('.comment-name')), date, text: text(c) };
        });
        if (posts.length) {
          const main = posts.find(p => p.id === id) || posts[0];
          bug.author = main.author; bug.date = main.date; bug.text = main.text;
          bug.replies = posts.filter(p => p !== main);
        }
      } catch (e) { errors.push(`bug ${id}: ${e}`); }
      bugs.push(bug);
    }
  }

  return JSON.stringify({ fetchedAt: new Date().toISOString(), source: modUrl, errors, comments, bugs });
})()
