// The repository that the shown folder is in (technical-design.md §22.12): its branch, what is
// changed, and the history. What git says is read in `commits.js`; diffs open in tabs.
import { status, commits, details, branches, layout, crossed } from './commits.js';
import { name, nameOf, when } from './files.js';

const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };
const draw = (tag, a) => { const e = document.createElementNS('http://www.w3.org/2000/svg', tag); for (const k in a) e.setAttribute(k, a[k]); return e; };
const icon = (size, ...ds) => { const s = draw('svg', { viewBox: `0 0 ${size} ${size}` }); s.append(...ds.map(d => draw('path', { d }))); return s; };
const icons = {
  branch: () => icon(16, 'M4.5 5.3a1.8 1.8 0 1 0 0-3.6 1.8 1.8 0 0 0 0 3.6zM4.5 14.3a1.8 1.8 0 1 0 0-3.6 1.8 1.8 0 0 0 0 3.6zM11.5 6.8a1.8 1.8 0 1 0 0-3.6 1.8 1.8 0 0 0 0 3.6zM4.5 5.3v5.4M11.5 6.8c0 2.7-4 2.4-6.3 4.2'),
  more: () => icon(10, 'm2 3.4 3 3 3-3'), down: () => icon(14, 'M7 2v9.5M3 7.7l4 4 4-4'), up: () => icon(14, 'M7 12V2.5M3 6.3l4-4 4 4'),
  plus: () => icon(14, 'M7 2v10M2 7h10'), minus: () => icon(14, 'M2 7h10'),
};
const PAGE = 60, NEXT = 100, FAR = 480, MOST = 40, FILES = 12, BRANCHES = 20;
const short = hash => hash.slice(0, 7);
// A name and the folder it is in; one of a folder that git does not know ends with /.
const split = path => { const p = path.replace(/\/$/, ''), n = nameOf(p); return [path.slice(p.length - n.length), p.slice(0, Math.max(0, p.length - n.length - 1))]; };
const said = text => text.trim().split('\n').slice(0, 40).join('\n').slice(0, 2000);

export class Git {
  // page: as for Files, and { opens(host, git, seen): a tab for it, shown(): the id of the one on the screen, sure(q), choose(q), toast(text) }.
  // files: whose folder it goes by.
  constructor(page, box) {
    Object.assign(this, { page, box, files: null });
    this.branch = el('button', 'b'); this.pull = el('button', 's'); this.push = el('button', 's'); this.top = el('div', 'g-branch', this.branch, this.pull, this.push);
    this.text = el('input'); this.send = el('button', 'go'); this.form = el('form', 'g-commit', this.text, this.send); this.rows = el('div', 'rows');
    Object.assign(this.text, { type: 'text', autocapitalize: 'off', autocomplete: 'off', spellcheck: false, enterKeyHint: 'done' });
    box.append(this.top, this.form, this.rows);
    this.branch.onclick = () => this.choose(); this.pull.onclick = () => this.sync('pull'); this.push.onclick = () => this.sync('push');
    this.text.oninput = () => { this.written.set(this.root, this.text.value); this.mark(); };
    this.form.onsubmit = e => { e.preventDefault(); this.commit(); };
    // Whose tab is which row; what was written for a repository and not used yet; what is known of commits.
    this.tabs = new Map(); this.written = new Map(); this.known = new Map();
    this.remotes = page.kept.get('remotes', false);
    this.clear();
    this.hold();
  }
  get seen() { return this.page.state.side === 'git' && !!this.files?.seen; }
  // Nothing is known of a repository.
  clear() {
    clearTimeout(this.next); this.next = 0; this.asks = this.held = this.busy = false; this.turn = (this.turn ?? 0) + 1;
    this.key = null; this.forget(null);
  }
  forget(why) {
    this.box.classList.remove('slow');
    this.why = why; this.root = this.sign = this.tag = null; this.status = null; this.list = []; this.lines = []; this.count = PAGE; this.most = [MOST, MOST]; this.open = null; this.took = 0;
    this.draw();
  }

  // Whenever anything may have changed: another folder, the view shown again.
  look() {
    if (!this.seen) { clearTimeout(this.next); this.next = 0; return; }
    const { host, path, why, of } = this.files, key = JSON.stringify([host ?? null, path, why ?? null]);
    // The files are not there yet: what is known is of another service.
    if (of !== this.page.service()) return;
    if (key !== this.key || of !== this.of) {
      const other = this.key === null || (this.host ?? null) !== (host ?? null) || of !== this.of;
      clearTimeout(this.next); this.next = 0;
      Object.assign(this, { key, host, path, of });
      // Where the files cannot be shown, this cannot either, and for the same reason.
      if (why) { this.turn++; this.asks = false; this.forget(why); }
      else {
        if (other || isNaN(this.why)) this.forget(null);
        if (path) this.load();
      }
    } else if (!why && path && !this.next && !this.asks) this.load();
    this.mark();
  }
  // The same again, in a while: not where git takes too long.
  later() { clearTimeout(this.next); this.next = this.seen && this.why !== 143 ? setTimeout(() => this.load(), Math.max(4000, 20 * this.took)) : 0; }
  ask(what, args, more, patience) { return this.page.ask({ t: 'git', host: this.host ?? undefined, path: this.root ?? this.path, do: what, args, ...more }, patience, !!patience); }

  async load() {
    const turn = ++this.turn, slow = setTimeout(() => this.box.classList.add('slow'), this.root ? 1500 : 250), from = performance.now();
    clearTimeout(this.next); this.next = 0; this.asks = true;
    const r = await this.page.ask({ t: 'git', host: this.host ?? undefined, path: this.path, do: 'look', args: [this.sign ?? '', '' + this.count, this.remotes ? '1' : ''], tag: this.tag ?? undefined });
    clearTimeout(slow);
    if (turn !== this.turn) return;
    this.asks = false; this.box.classList.remove('slow'); this.took = performance.now() - from;
    if (!r.same) this.heard(r);
    if (this.asks) return;
    this.later();
  }
  heard(r) {
    // A finger is on it; no answer this once.
    if (this.held || this.root && ['none', 'away'].includes(r.why)) return;
    if (r.why || r.status) { const why = r.why ?? r.status; if (why !== this.why || this.root) this.forget(why); return; }
    const cut = r.out.indexOf('\0\x1d\0'), f = (cut < 0 ? r.out : r.out.slice(0, cut + 1)).split('\0'), [root, sign] = f, moved = root !== this.root;
    if (moved) { this.forget(null); this.root = root; this.text.value = this.written.get(root) ?? ''; }
    this.why = null; this.tag = r.tag; this.sign = sign; this.status = status(f.slice(2).join('\0'));
    if (cut >= 0) {
      const l = commits(r.out.slice(cut + 3));
      this.further = l.length > this.count;
      this.list = this.further ? l.slice(0, this.count) : l;
      this.lines = layout(this.list);
      // Others have gone on for long since the one that is checked out: until it is there.
      if (this.further && this.count < FAR && this.status.head && !this.list.some(c => c.hash === this.status.head)) { this.count = Math.min(FAR, this.count * 2); this.load(); }
    }
    this.draw();
  }

  // MARK: What is done

  get red() { return this.page.closed(this.host); }
  // One at a time; then the repository says what has come of it, also when nobody else does.
  async perform(what, args) {
    if (this.busy || this.red) return false;
    this.busy = true; this.mark();
    const slow = setTimeout(() => this.box.classList.add('slow'), 400), W = this.page.words().git;
    const r = await this.ask(what, args, {}, 75000);
    clearTimeout(slow); this.busy = false; this.box.classList.remove('slow'); this.mark();
    this.held = false;
    this.load();
    if (r.why) { if (r.why !== 'none') this.page.toast(this.page.trouble(r.why, this.host), 3000); return false; }
    if (r.status) this.page.choose({ title: W.failed, text: r.status === 143 ? W.tooLong : said(r.out) || W.silent(r.status), choices: [], cancel: this.page.words().closeIt });
    return !r.status;
  }
  async commit() {
    const text = this.text.value.trim(), { root } = this;
    if (!text || !this.status?.changes.some(c => c.staged)) return;
    if (await this.perform('save', [text])) { this.written.delete(root); if (this.root === root) { this.text.value = ''; this.text.blur(); this.mark(); } }
  }
  async discard(c) {
    const W = this.page.words().git, isNew = c.unstaged === '?';
    if (await this.page.sure({ title: isNew ? W.delete(c.path) : W.discard(c.path), text: isNew ? W.deleteText : W.discardText, ok: isNew ? W.deleteDo : W.discardDo, bad: true }) !== null) this.perform(isNew ? 'clean' : 'discard', [c.path]);
  }
  toggle(c, staged) { this.perform(staged ? 'unstage' : 'stage', staged ? [c.from, c.path].filter(Boolean) : [c.path]); }
  sync(what) {
    const W = this.page.words().git, s = this.status, first = what === 'push' && !s.upstream ? ['-u', 'origin', s.branch] : [];
    this.page.opens(this.host, { path: this.root, do: what, args: [W.ended, W.unended, ...first], title: `${what === 'push' ? '↑' : '↓'} ${what}` });
  }
  diff(c, staged) { this.shows(`${staged ? '+' : '-'}${c.path}`, 'diff', [staged ? 'staged' : c.unstaged === '?' ? 'new' : '', c.path], '± ' + split(c.path)[0]); }
  // row: what it is of. The tab goes when one turns to another, where only one is on the screen.
  shows(row, what, args, title) { if (!this.red) this.page.opens(this.host, { path: this.root, do: what, args: [this.page.words().git.hint, ...args], title }, id => { this.tabs.set(id, row); this.mark(); }); }

  // The branches of others in the history as well, or not.
  draws(remotes) { this.remotes = remotes; this.page.kept.set('remotes', remotes); if (this.key) this.load(); }
  async choose() {
    const W = this.page.words().git, { item } = this.page, r = await this.ask('branches', []);
    if (r.why || r.status) return this.page.toast(r.why ? this.page.trouble(r.why, this.host) : W.failed, 2500);
    const b = branches(r.out), far = b.remote.slice(0, BRANCHES), note = s => el('h3', '', s);
    this.page.menu([
      item(W.create, () => this.create()), item(W.fetch, () => this.sync('fetch')),
      item(W.showRemotes, () => this.draws(!this.remotes), this.remotes),
      el('hr', 'wide'), ...b.local.map(n => item(n, () => n !== b.current && this.perform('checkout', [n]), n === b.current)),
      ...(far.length ? [note(W.remote), ...far.map(n => item(n, () => this.perform('track', [n])))] : []), ...(b.remote.length > far.length ? [note(W.others(b.remote.length - far.length))] : []),
    ], this.branch);
  }
  async create() {
    const W = this.page.words().git, name = await this.page.sure({ title: W.createTitle, text: W.createText, value: '', hint: W.name, ok: W.createDo });
    if (name?.trim()) this.perform('create', [name.trim()]);
  }

  // MARK: How it looks

  draw() {
    const W = this.page.words(), G = W.git, s = this.status, { red } = this;
    this.top.hidden = !s; this.form.hidden = !s || red || !s.changes.length && !this.text.value;
    const count = n => (n ? [el('span', '', '' + n)] : []);
    if (s) {
      this.branch.replaceChildren(icons.branch(), el('span', '', s.branch ?? G.detached(short(s.head ?? ''))), ...(red ? [] : [icons.more()])); this.branch.title = red ? '' : G.switch;
      this.pull.replaceChildren(icons.down(), ...count(s.behind)); this.push.replaceChildren(icons.up(), ...count(s.ahead));
      this.pull.title = this.pull.ariaLabel = s.upstream ? G.pull(s.upstream, s.behind) : G.noUpstream; this.push.title = this.push.ariaLabel = !s.branch ? G.noBranch : s.upstream ? G.push(s.upstream, s.ahead) : G.pushNew(s.branch);
      this.pull.classList.toggle('has', s.behind > 0); this.push.classList.toggle('has', s.ahead > 0);
      this.pull.hidden = this.push.hidden = red;
      this.text.placeholder = G.message; this.send.textContent = G.commit;
    }
    const rows = [], y = this.rows.scrollTop;
    if (this.why) rows.push(this.trouble());
    for (const [staged, title] of [[true, G.staged], [false, G.unstaged]]) {
      const l = s?.changes.filter(c => (staged ? c.staged : c.unstaged)) ?? [];
      if (!l.length) continue;
      const all = this.end(staged, staged ? G.unstageAll : G.stageAll, () => this.perform(staged ? 'unstage' : 'stage', []));
      rows.push(el('div', 'g-h', el('b', '', title(l.length)), ...all), ...l.slice(0, this.most[+staged]).map(c => this.change(c, staged)));
      if (l.length > this.most[+staged]) rows.push(this.more(G.others(l.length - this.most[+staged]), () => { this.most[+staged] += 5 * MOST; this.draw(); }));
    }
    if (this.list.length) {
      const w = Math.max(...this.lines.map(r => Math.max(r.lane, r.hidden ? 8 : 0, ...r.lines.flatMap(l => [l.from ?? 0, l.to ?? 0]))));
      rows.push(el('div', 'g-h', el('b', '', G.history)), ...this.list.map((c, i) => this.one(c, this.lines[i], w)));
      if (this.further) rows.push(this.more(G.earlier, () => { this.count += NEXT; this.load(); }));
    } else if (s && !s.head) rows.push(el('p', 'empty', G.none));
    this.rows.replaceChildren(...rows);
    this.rows.scrollTop = y;
    this.mark();
  }
  more(text, act) { const b = el('button', 'g-more', text); b.onclick = act; return b; }
  end(staged, what, act) {
    if (this.red) return [];
    const b = el('button', 'e', staged ? icons.minus() : icons.plus());
    b.title = b.ariaLabel = what;
    b.onclick = e => { e.stopPropagation(); act(); };
    return [b];
  }
  change(c, staged) {
    const G = this.page.words().git, [its, folder] = split(c.path), letter = staged ? c.staged : c.unstaged;
    const go = el('button', 'n', el('span', 'l', letter), name(its), ...(folder ? [el('span', 'd', folder)] : [])), e = el('div', 'g-f k' + ({ '?': 'N', '!': 'C' }[letter] ?? letter), go, ...this.end(staged, staged ? G.unstage : G.stage, () => this.toggle(c, staged)));
    e.title = (c.from ? c.from + ' → ' : '') + c.path;
    e.of = { c, staged, row: `${staged ? '+' : '-'}${c.path}` };
    go.onclick = () => this.diff(c, staged);
    return e;
  }
  // One commit; its lines go down past what is told of it.
  one(c, r, wide) {
    const W = this.page.words(), open = this.open === c.hash, what = el('div', 't'), meta = el('div', 'w'), b = el('button', 'g-c' + (open ? ' open' : ''), this.lane(r), what);
    b.style.setProperty('--w', wide + 1);
    for (const n of c.refs) {
      const tag = n.startsWith('tag: '), here = n.startsWith('HEAD -> '), e = el('b', here ? 'here' : '', tag ? '◇ ' + n.slice(5) : here ? n.slice(8) : n);
      if (!tag) e.style.setProperty('--c', this.colour(r.colour));
      meta.append(e);
    }
    meta.append(`${c.author} · ${when(c.at, W)}`);
    what.append(el('div', 'm', c.subject), meta);
    b.onclick = () => { this.open = open ? null : c.hash; this.draw(); if (!open) this.tell(c); };
    if (!open) return b;
    const box = el('div', 'g-c more', this.under(r), el('div', 't', ...this.told(c)));
    box.style.setProperty('--w', wide + 1);
    const both = document.createDocumentFragment();
    both.append(b, box);
    return both;
  }
  told(c) {
    const W = this.page.words(), G = W.git, d = this.known.get(c.hash), out = [];
    if (!d) return [el('p', 'q', d === null ? G.unreadable : W.opening)];
    if (d.body) out.push(el('p', 'body', d.body));
    const hash = el('button', 'q', short(c.hash)); hash.title = G.copyHash; hash.onclick = () => this.page.copy(c.hash);
    out.push(el('p', 'q', `${d.author} · ${new Date(d.at * 1000).toLocaleString(W.locale, { dateStyle: 'medium', timeStyle: 'short' })} · `, hash), el('p', 'q', d.files.length ? G.changed(d.files.length) : G.unchanged));
    const files = d.files.slice(0, FILES).map(f => { const [its, folder] = split(f.path), e = el('p', 'g-f k' + f.mark, el('span', 'l', f.mark), name(its), ...(folder ? [el('span', 'd', folder)] : [])); e.title = (f.from ? f.from + ' → ' : '') + f.path; return e; });
    out.push(...files);
    if (d.files.length > FILES) out.push(el('p', 'q', G.others(d.files.length - FILES)));
    if (!this.red) { const b = el('button', 'act', G.whole); b.onclick = () => this.shows(c.hash, 'show', [c.hash], '◆ ' + short(c.hash)); out.push(b); }
    return out;
  }
  async tell(c) {
    if (this.known.get(c.hash)) return;
    const r = await this.ask('commit', [c.hash]);
    this.known.set(c.hash, r.why || r.status ? null : details(r.out));
    if (this.open === c.hash) this.draw();
  }
  trouble() {
    const W = this.page.words(), G = W.git, said = { 3: G.noRepository, 4: G.distrusts, 127: G.noGit(this.host ?? this.page.state.mac), 143: G.slow }[this.why];
    if (said && this.why !== 143) return el('p', 'empty', said);
    const off = this.why === 'connect' && this.host, b = el('button', 'act', off ? W.connect(this.host) : W.retry);
    b.onclick = () => { if (off) this.page.connect(this.host); else if (this.files.why) this.files.go(this.host, this.path); else { this.why = null; this.load(); } };
    return el('div', 'trouble', el('p', '', said ?? (Number(this.why) ? G.silent(this.why) : this.page.trouble(this.why, this.host))), ...(off && this.red ? [] : [b]));
  }

  // The one whose tab is on the screen is marked; what cannot be done now is dim.
  mark() {
    const row = this.tabs.get(this.page.shown()), s = this.status;
    for (const e of this.rows.querySelectorAll('.g-f[title]')) if (e.of) e.classList.toggle('on', e.of.row === row);
    this.box.classList.toggle('busy', this.busy);
    this.branch.disabled = this.red;
    this.pull.disabled = this.busy || !s?.upstream || !s.branch; this.push.disabled = this.busy || !s?.branch;
    this.send.disabled = this.busy || !this.text.value.trim() || !s?.changes.some(c => c.staged);
  }

  // MARK: Lines (as `GitCommitCell` in carTerm draws them)

  colour(n) { return n ? `var(--l${(n - 1) % 6})` : 'var(--accent)'; }
  get at() { return this.page.computer ? { step: 11, first: 14, mid: 14 } : { step: 12, first: 16, mid: 19 }; }
  // svg without a box of its own: as high as the row, whatever that is.
  lane(r) {
    const { step, first, mid } = this.at, x = n => first + n * step, s = draw('svg', { class: 'lines' }), over = new Set(crossed(r)), side = [], along = new Set(), R = 6;
    const line = (n, y1, y2, colour) => s.append(draw('line', { x1: x(n), x2: x(n), y1, y2, style: `stroke:${this.colour(colour)}` }));
    for (const l of r.lines) {
      if (l.from !== null && l.from === l.to) { along.add(l.from); if (over.has(l.from)) { line(l.from, 0, mid - 3, l.colour); line(l.from, mid + 3, '100%', l.colour); } else line(l.from, 0, '100%', l.colour); }
      else if (l.from === r.lane && l.to === null) line(l.from, 0, mid, l.colour);
      else if (l.to === r.lane && l.from === null) line(l.to, mid, '100%', l.colour);
      else side.push(l);
    }
    if (r.hidden) s.append(draw('line', { x1: x(8), x2: x(8), y1: 0, y2: '100%', class: 'others' }));
    // Level with the dot, and round the corner onto the lane; the farthest first.
    for (const l of side.sort((a, b) => Math.abs((b.from ?? b.to) - r.lane) - Math.abs((a.from ?? a.to) - r.lane))) {
      const n = l.from ?? l.to, to = Math.sign(n - r.lane) || 1, style = `stroke:${this.colour(l.colour)}`;
      if (l.from !== null) s.append(draw('path', { style, d: `M${x(n)} ${along.has(n) ? mid - R : 0}V${mid - R}Q${x(n)} ${mid} ${x(n) - to * R} ${mid}H${x(r.lane)}` }));
      else { s.append(draw('path', { style, d: `M${x(r.lane)} ${mid}H${x(n) - to * R}Q${x(n)} ${mid} ${x(n)} ${mid + R}` })); if (!along.has(n)) line(n, mid + R, '100%', l.colour); }
    }
    s.append(draw('circle', { cx: x(r.lane), cy: mid, r: this.page.computer ? 3.8 : 4, style: `fill:${r.lane >= 8 ? 'var(--dim)' : this.colour(r.colour)}` }));
    return s;
  }
  // What leaves a row goes on beside what is told below it.
  under(r) {
    const { step, first } = this.at, s = draw('svg', { class: 'lines' });
    for (const l of r.lines) if (l.to !== null) s.append(draw('line', { x1: first + l.to * step, x2: first + l.to * step, y1: 0, y2: '100%', style: `stroke:${this.colour(l.colour)}` }));
    return s;
  }

  // Held, or with the right button: what can be done with a file.
  hold() {
    let wait = 0, at = null, dull = false;
    const opens = e => {
      const f = e?.closest('.g-f'), { c, staged } = f?.of ?? {};
      if (!c || this.red || this.busy) return false;
      const G = this.page.words().git, { item } = this.page, last = item(c.unstaged === '?' ? G.deleteIt : G.discardIt, () => this.discard(c));
      last.classList.add('bad');
      this.held = false;
      this.page.menu([item(G.diff, () => this.diff(c, staged)), item(staged ? G.unstage : G.stage, () => this.toggle(c, staged)), ...(staged || c.unstaged === '!' ? [] : [last])], f, f.getBoundingClientRect().left + 24);
      return true;
    };
    this.rows.addEventListener('pointerdown', e => {
      this.held = true; dull = false; clearTimeout(wait); at = { x: e.clientX, y: e.clientY };
      if (e.pointerType !== 'mouse') wait = setTimeout(() => { dull = opens(e.target); }, 450);
    });
    this.rows.addEventListener('pointermove', e => { if (at && Math.hypot(e.clientX - at.x, e.clientY - at.y) > 9) clearTimeout(wait); });
    for (const n of ['pointerup', 'pointercancel']) addEventListener(n, () => { clearTimeout(wait); this.held = false; });
    this.rows.addEventListener('click', e => { if (dull) { dull = false; e.stopPropagation(); e.preventDefault(); } }, true);
    this.rows.addEventListener('contextmenu', e => { clearTimeout(wait); if (!dull && opens(e.target) || dull) e.preventDefault(); });
  }
}
