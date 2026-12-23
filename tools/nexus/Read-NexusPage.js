// Usage: paste into the built-in browser's javascript_tool on any www.nexusmods.com page (plain HTTP gets a 403, the Nexus APIs have
// no mod comments). Returns every mod's Posts and Bugs tabs as one JSON string for tools/Get-NexusReports.ps1 -Snapshot <file>.
// Only what changed in the last DAYS days is returned, because the daily task has to retype the result into a file.
(async () => {
  const DAYS = 30;
  const MODS = [
    { key: 'spyro', name: 'Spyro', gameId: 2943, gameDomain: 'spyroreignitedtrilogy', modId: 286, threadId: 17364786 },
    { key: 'subnautica', name: 'Subnautica', gameId: 1155, gameDomain: 'subnautica', modId: 984, threadId: 11418238 },
    { key: 'belowzero', name: 'Below Zero', gameId: 2706, gameDomain: 'subnauticabelowzero', modId: 306, threadId: 12146528 },
  ];
  const cutoff = Date.now() - DAYS * 86400000;
  const recent = date => !date || !(Date.parse(date) < cutoff);
  const XHR = { 'X-Requested-With': 'XMLHttpRequest' };
  const base = 'https://www.nexusmods.com';
  // One request a second: Nexus answers 429 to a faster reader.
  const get = async (url, options) => {
    await new Promise(done => setTimeout(done, 1000));
    return fetch(url, options);
  };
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

  const readMod = async mod => {
    const CFG = { commentPages: 2, bugPages: 1, ...mod };
    const modUrl = `${base}/${CFG.gameDomain}/mods/${CFG.modId}`;
    const errors = [];

    const comments = [];
    const seenComment = new Set();
    for (let page = 1; page <= CFG.commentPages; page++) {
      const url = `/Core/Libs/Common/Widgets/CommentContainer?object_id=${CFG.modId}&object_type=1` +
        `&thread_id=${CFG.threadId}&game_id=${CFG.gameId}&tabbed=1&page=${page}&skip_opening_post=0`;
      let doc;
      try {
        const r = await get(url, { headers: XHR });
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
    let bugsListed = 0;
    for (let page = 1; page <= CFG.bugPages; page++) {
      const url = `/Core/Libs/Common/Widgets/ModBugsTab?id=${CFG.modId}&game_id=${CFG.gameId}&page=${page}`;
      let doc;
      try {
        const r = await get(url, { headers: XHR });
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
        bugsListed++;
        if (!recent(bug.lastPost)) continue; // the detail request below is the most tightly rate-limited
        try {
          const r = await get('/Core/Libs/Common/Widgets/ModBugReplyList', {
            method: 'POST', headers: { ...XHR, 'Content-Type': 'application/x-www-form-urlencoded' },
            body: `issue_id=${encodeURIComponent(id)}`,
          });
          if (!r.ok) throw new Error(`HTTP ${r.status}`);
          const d = parse(`<table><tr>${await r.text()}</tr></table>`);
          const posts = [...d.querySelectorAll('li.comment')].map(li => {
            const c = li.querySelector('.comment-content');
            const t = c && c.querySelector('time');
            const date = t ? (t.getAttribute('datetime') || '').replace(' ', 'T') : null;
            if (t) t.remove();
            return { id: li.id.replace(/^\D+/, ''), author: text(li.querySelector('.comment-name')), date, text: text(c) };
          });
          if (!posts.length) throw new Error('no text');
          const main = posts.find(p => p.id === id) || posts[0];
          bug.author = main.author; bug.date = main.date; bug.text = main.text;
          bug.replies = posts.filter(p => p !== main && recent(p.date));
          bugs.push(bug);
        } catch (e) { errors.push(`bug ${id}: ${e}`); } // left out, so the next run tries it again
      }
    }

    const authors = Object.fromEntries(comments.map(c => [c.id, c.author]));
    for (const c of comments) c.parentAuthor = c.parentId ? authors[c.parentId] || null : null;
    return {
      key: CFG.key, name: CFG.name, source: modUrl, errors, read: { comments: comments.length, bugs: bugsListed },
      comments: comments.filter(c => recent(c.date)),
      bugs,
    };
  };

  const mods = [];
  for (const mod of MODS) mods.push(await readMod(mod));
  return JSON.stringify({ fetchedAt: new Date().toISOString(), mods });
})()
