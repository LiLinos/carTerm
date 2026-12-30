// What git says, read and laid out for the page (technical-design.md §22.12): as `Git.swift` in
// carTerm does it, which a test holds this to. Nothing here knows of a page.

const NONE = '.';
const mark = c => ({ T: 'M', C: 'R', U: '!' })[c] ?? ('MADR'.includes(c) && c !== '' ? c : null);

// Of `git status --porcelain=v2 --branch -z`. staged, unstaged: a letter each, null for nothing.
export function status(text) {
  const s = { branch: null, head: null, upstream: null, ahead: 0, behind: 0, changes: [] }, f = text.split('\0');
  // The first so many words of a record, and all that is left of it.
  const words = (r, n) => { const w = []; let at = 0; for (; w.length < n; at++) { const to = r.indexOf(' ', at); if (to < 0) return null; w.push(r.slice(at, to)); at = to; } return [...w, r.slice(at)]; };
  for (let i = 0; i < f.length; i++) {
    const r = f[i];
    if (r.startsWith('# ')) {
      const [, k, v] = /^# (\S+) (.*)$/s.exec(r) ?? [];
      if (k === 'branch.oid') s.head = v === '(initial)' ? null : v;
      if (k === 'branch.head') s.branch = v === '(detached)' ? null : v;
      if (k === 'branch.upstream') s.upstream = v;
      if (k === 'branch.ab') for (const n of v.split(' ')) if (n[0] === '+') s.ahead = +n.slice(1); else s.behind = +n.slice(1);
    } else if (r.startsWith('1 ')) {
      const p = words(r, 8);
      if (p) s.changes.push({ path: p[8], from: null, staged: mark(p[1][0]), unstaged: mark(p[1][1]) });
    } else if (r.startsWith('2 ')) {
      const p = words(r, 9), [x, y] = p?.[1] ?? '';
      // Where it was is a record of its own.
      const from = f[++i] ?? null;
      if (p) s.changes.push({ path: p[9], from, staged: x === NONE ? null : mark(x), unstaged: mark(y) });
    } else if (r.startsWith('u ')) {
      const p = words(r, 10);
      if (p) s.changes.push({ path: p[10], from: null, staged: null, unstaged: '!' });
    } else if (r.startsWith('? ')) s.changes.push({ path: r.slice(2), from: null, staged: null, unstaged: '?' });
  }
  return s;
}

// Of `git log`, in the form that the script asks for.
export function commits(text) {
  return text.split('\x1e').flatMap(r => {
    const f = r.replace(/^[\r\n]+/, '').split('\0');
    if (f.length < 6 || f[0].length < 7) return [];
    return [{ hash: f[0], parents: f[1].split(' ').filter(Boolean), refs: f[2] ? f[2].split(', ') : [], author: f[3], at: +f[4] || 0, subject: f.slice(5).join('\0') }];
  });
}

// Of `git show`: the whole message, and what it changed against its first parent.
export function details(text) {
  const end = text.indexOf('\x1e'), f = text.slice(0, end).split('\0');
  if (end < 0 || f.length < 4) return null;
  const message = f.slice(3).join('\0').trim(), cut = message.indexOf('\n');
  const files = text.slice(end + 1).split('\n').flatMap(l => {
    const p = l.split('\t'), m = p.length > 1 && mark(p[0][0] ?? '');
    return !m ? [] : [p.length > 2 ? { path: p[2], from: p[1], mark: m } : { path: p[1], from: null, mark: m }];
  });
  return { author: f[0], email: f[1], at: +f[2] || 0, subject: cut < 0 ? message : message.slice(0, cut), body: cut < 0 ? '' : message.slice(cut).trim(), files };
}

// The local ones, and those of a remote that no local one stands for.
export function branches(text) {
  const b = { current: null, local: [], remote: [] }, all = [];
  for (const l of text.split('\n')) {
    const [here, ref] = l.split('\0');
    if (ref?.startsWith('refs/heads/')) { b.local.push(ref.slice(11)); if (here === '*') b.current = ref.slice(11); }
    if (ref?.startsWith('refs/remotes/') && !ref.endsWith('/HEAD')) all.push(ref.slice(13));
  }
  b.remote = all.filter(r => !r.includes('/') || !b.local.includes(r.slice(r.indexOf('/') + 1)));
  return b;
}

// Each commit's place in the history (§19.4): its lane, its line's colour, and the lines through
// its row, from a lane at the top to one at the bottom; null: from or to its own dot. Newest first.
export function layout(list, most = 8) {
  // The branch that is checked out has the first lane to itself, down its first parents.
  const chain = new Set(), known = new Map(list.map(c => [c.hash, c])), head = list.find(c => c.refs.some(r => r === 'HEAD' || r.startsWith('HEAD -> ')))?.hash;
  for (let h = head; h && known.has(h) && !chain.has(h); h = known.get(h).parents[0]) chain.add(h);
  // What each lane waits for: [hash, colour].
  const lanes = [], rows = [];
  let next = 1;
  for (const c of list) {
    const before = lanes.slice(), waiting = before.flatMap((l, i) => (l?.[0] === c.hash ? [i] : [])), lines = [];
    // One that ends in this row is not free yet: what comes in above and goes out below would seem one line.
    const free = () => { let i = chain.size ? 1 : 0; while (lanes[i] || waiting.includes(i)) i++; return i; };
    const [lane, colour] = chain.has(c.hash) ? [0, 0] : waiting.length ? [waiting[0], before[waiting[0]][1]] : [free(), next++];
    for (const w of waiting) lanes[w] = undefined;
    before.forEach((l, i) => { if (l && !waiting.includes(i)) lines.push({ from: i, to: i, colour: l[1] }); });
    for (const w of waiting) lines.push({ from: w, to: null, colour: before[w][1] });
    c.parents.forEach((p, n) => {
      const there = n ? [...lanes.keys()].filter(i => lanes[i]?.[0] === p && i !== lane).sort((a, b) => Math.abs(a - lane) - Math.abs(b - lane) || a - b)[0] : undefined;
      if (!n) { lanes[lane] = [p, colour]; lines.push({ from: null, to: lane, colour }); }
      else if (there !== undefined) lines.push({ from: null, to: there, colour: lanes[there][1] });
      else if (p === head && lane && !lanes[0]) { lanes[0] = [p, 0]; lines.push({ from: null, to: 0, colour: 0 }); }
      else if (p !== c.parents[0]) { const l = free(); lanes[l] = [p, next]; lines.push({ from: null, to: l, colour: next++ }); }
    });
    while (lanes.length && !lanes.at(-1)) lanes.pop();
    // What does not fit is one grey line after the last.
    const hidden = Math.max(0, Math.max(before.length, lanes.length, lane + 1) - most), fit = i => (i === null ? null : Math.min(i, most));
    let shown = lines;
    if (hidden) {
      shown = [];
      for (const l of lines) {
        if ((l.from ?? lane) >= most && (l.to ?? lane) >= most) continue;
        const f = { from: fit(l.from), to: fit(l.to), colour: l.colour };
        if (!shown.some(s => s.from === f.from && s.to === f.to)) shown.push(f);
      }
    }
    rows.push({ lane: Math.min(lane, most), colour, lines: shown, hidden });
  }
  return rows;
}
// The lanes that go straight on under a line which reaches the dot from the side.
export function crossed(row) {
  const out = new Set();
  for (const l of row.lines) {
    const end = l.from ?? l.to;
    if ((l.from === null) === (l.to === null) || Math.abs(end - row.lane) < 2) continue;
    for (let k = Math.min(end, row.lane) + 1; k < Math.max(end, row.lane); k++) if (row.lines.some(s => s.from === k && s.to === k)) out.add(k);
  }
  return [...out];
}
