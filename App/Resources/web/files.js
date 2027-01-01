// The files of the Mac and of its servers, as a list that goes along with the tab one works in
// (technical-design.md §22.11).
const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };
const svg = (box, ...ds) => {
  const make = (tag, a) => { const e = document.createElementNS('http://www.w3.org/2000/svg', tag); for (const k in a) e.setAttribute(k, a[k]); return e; }, s = make('svg', { viewBox: box });
  s.append(...ds.map(d => make('path', { d })));
  return s;
};
export const icons = {
  folder: () => svg('0 0 18 18', 'M2 5.2a1.6 1.6 0 0 1 1.6-1.6h3.6l1.8 2h5.4A1.6 1.6 0 0 1 16 7.2v6.2a1.6 1.6 0 0 1-1.6 1.6H3.6A1.6 1.6 0 0 1 2 13.4z'),
  file: () => svg('0 0 18 18', 'M4.6 2.2h5.6l3.6 3.6v8.6a1.4 1.4 0 0 1-1.4 1.4H4.6a1.4 1.4 0 0 1-1.4-1.4V3.6a1.4 1.4 0 0 1 1.4-1.4z', 'M10 2.4V6h3.6'),
  picture: () => svg('0 0 18 18', 'M3.6 3.4h10.8A1.6 1.6 0 0 1 16 5v8a1.6 1.6 0 0 1-1.6 1.6H3.6A1.6 1.6 0 0 1 2 13V5a1.6 1.6 0 0 1 1.6-1.6z', 'm2.4 13 4-4 3 3 2-2 4 3.6', 'M11.6 6.8h.01'),
  up: () => svg('0 0 18 18', 'M9 15V4M5 7.6 9 3.6l4 4'), on: () => svg('0 0 10 10', 'm3.4 2 3 3-3 3'), more: () => svg('0 0 10 10', 'm2 3.4 3 3 3-3'),
  mac: () => svg('0 0 18 14', 'M4 2h10a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1z', 'M1 12.4h16'),
};
const picture = /\.(?:png|jpe?g|gif|webp|heic|avif|bmp|tiff?|icns)$/i;
export const isPicture = s => picture.test(s);

export const nameOf = p => p.slice(p.lastIndexOf('/') + 1) || '/';
export const folderOf = p => p.slice(0, p.lastIndexOf('/')) || '/';
// '..' and '.' taken out; from: the folder that a relative one is in.
export function join(from, p) {
  const out = [];
  for (const c of (p[0] === '/' ? p : from + '/' + p).split('/')) if (c === '..') out.pop(); else if (c && c !== '.') out.push(c);
  return '/' + out.join('/');
}
export const short = (p, home) => (home && home !== '/' && (p === home || p.startsWith(home + '/')) ? '~' + p.slice(home.length) : p);

// Too long, a name is cut in the middle: its end says what it is.
export function name(s) {
  const n = s.length > 14 ? Math.min(10, Math.max(5, s.length - s.lastIndexOf('.') + 3)) : 0, c = [...s];
  return el('span', 'nm', el('span', '', c.slice(0, c.length - n).join('')), ...(n ? [el('span', '', c.slice(c.length - n).join(''))] : []));
}
export function bytes(n) {
  if (n < 1000) return n + ' B';
  const k = Math.min(4, Math.floor(Math.log10(n) / 3)), x = n / 1000 ** k;
  return (x < 9.95 && k > 0 ? x.toFixed(1).replace(/\.0$/, '') : Math.round(x)) + ' ' + ['B', 'KB', 'MB', 'GB', 'TB'][k];
}
export function when(at, W, now = Date.now() / 1000) {
  const d = new Date(at * 1000), day = t => { const x = new Date(t * 1000); return new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime(); };
  const ago = now - at, days = Math.round((day(now) - day(at)) / 864e5), time = d.toLocaleTimeString(W.locale, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  if (ago >= -60 && ago < 60) return W.justNow;
  if (ago > 0 && ago < 3600) return W.minutesAgo(Math.floor(ago / 60));
  if (days === 0) return W.today(time);
  if (days === 1) return W.yesterday(time);
  return d.toLocaleDateString(W.locale, { year: d.getFullYear() === new Date(now * 1000).getFullYear() ? undefined : 'numeric', month: W.month, day: 'numeric' });
}

export class Files {
  // page: { ask(message), words(), state, open(file), sign(host), menu(items, below), item(text, act, on), connect(host), ahead(): the file in front, last(): the tab, service(): the one this is of, places(): the machines there are, stay(): of the tab's own again, moved(): it may show another folder now }.
  constructor(page, box) {
    Object.assign(this, { page, box });
    this.at = el('button', 'on-host'); this.crumbs = el('div', 'crumbs'); this.rows = el('div', 'rows');
    this.crumbs.onscroll = () => this.crumbs.classList.toggle('faded', this.crumbs.scrollLeft > 2);
    box.prepend(el('div', 'spot', this.at, this.crumbs), this.rows);
    this.at.onclick = () => this.choose();
    this.host = null; this.path = null; this.items = null; this.tab = this.place = undefined; this.turn = 0; this.took = 0; this.scrolled = new Map();
    this.hidden = page.kept.get('hidden', false);
    this.rows.addEventListener('pointerdown', () => { this.held = true; });
    for (const n of ['pointerup', 'pointercancel']) addEventListener(n, () => { this.held = false; });
  }
  get seen() { return !!this.box.offsetParent && getComputedStyle(this.box).visibility !== 'hidden' && this.page.state.online && !document.hidden; }

  // Whenever anything may have changed: another tab, the list shown again.
  look() {
    if (!this.seen) { clearTimeout(this.next); this.next = 0; return this.page.moved(); }
    const t = this.page.last();
    if ((t?.id ?? null) !== this.tab) return this.follow();
    if (!this.next && !this.asks) this.poll();
    this.mark(); this.page.moved();
  }
  follow() { this.page.stay(); const t = this.page.last(); this.tab = t?.id ?? null; this.place = null; return this.load(t ? { tab: t.id } : {}); }
  // It stays there until the tab is another one, or goes somewhere else itself.
  go(host, path) { this.tab ??= this.page.last()?.id ?? null; return this.load({ host: host ?? undefined, path }); }

  async load(where) {
    const turn = ++this.turn;
    clearTimeout(this.next); this.next = 0; this.asks = true;
    // Slow: it says so, and what is there is not what was asked for.
    const slow = setTimeout(() => this.box.classList.add('slow'), 200);
    const r = await this.timed({ t: 'folder', ...where });
    clearTimeout(slow);
    if (turn !== this.turn) return;
    this.box.classList.remove('slow'); this.asks = false;
    // Where the tab is, and on which host.
    if (where.tab) { this.place = r.place ?? null; this.there = r.host ?? null; }
    this.heard(r);
    this.later();
  }
  async timed(m) { const from = performance.now(), r = await this.page.ask(m); this.took = performance.now() - from; return r; }
  later() { clearTimeout(this.next); this.next = this.seen ? setTimeout(() => this.poll(), Math.max(4000, 20 * this.took)) : 0; }
  // The same again: what is new in it, and whether the tab is somewhere else now.
  async poll() {
    if (!this.seen || this.path === null) { this.next = 0; return; }
    const turn = this.turn;
    this.next = -1;
    const r = await this.timed({ t: 'folder', host: this.host ?? undefined, path: this.path || undefined, tag: this.tag, ...(this.tab && !this.visits && { tab: this.tab, was: this.place ?? '' }) });
    if (turn !== this.turn) return;
    if (this.place === undefined) { this.place = r.place; } else if (r.place && r.place !== this.place) return this.follow();
    if (!r.same && r.why !== 'none') this.heard(r);
    this.later();
  }

  heard(r) {
    // A finger is on it.
    if (this.held && r.path === this.path && this.of === this.page.service()) return;
    const of = this.page.service(), moved = (r.host ?? null) !== this.host || of !== this.of, other = moved || r.path !== this.path;
    if (other && this.path) this.scrolled.set(this.key, this.rows.scrollTop);
    // Of another machine nothing is known yet when it does not answer.
    if (moved) this.path = this.home = '';
    this.of = of; this.host = r.host ?? null; this.path = r.path || this.path; this.home = r.home || this.home; this.why = r.why; this.tag = r.tag;
    if (r.why) this.items = null; else { this.items = r.items; this.all = r.all; this.drafts = r.drafts ?? []; }
    const y = other ? this.scrolled.get(this.key) ?? 0 : this.rows.scrollTop;
    this.draw();
    this.rows.scrollTop = y;
    this.page.moved();
  }
  // Of another machine altogether.
  clear() {
    this.turn++; clearTimeout(this.next); this.next = 0; this.asks = this.held = false;
    this.host = this.path = this.items = this.drafts = this.why = this.tag = null; this.tab = this.place = undefined; this.home = '';
    this.scrolled.clear(); this.rows.replaceChildren(); this.crumbs.replaceChildren(); this.at.replaceChildren();
  }
  get key() { return [this.of?.id, this.host ?? '', this.path].join('\n'); }
  // It shows another service than the tab is with.
  get visits() { const t = this.page.last(); return !!t && (t.of ? t.of !== this.page.service().id : !this.page.service().home); }

  // MARK: How it looks

  draw() {
    const W = this.page.words(), { state, computer } = this.page, h = state.hosts.find(h => h.name === this.host);
    this.at.replaceChildren(h ?? state.mark ? this.page.sign(h ?? state.mark) : icons.mac(), el('b', '', this.host ?? state.mac), icons.more());
    const crumb = (s, to, last) => { const b = el('button', last ? 'last' : '', s); b.onclick = () => this.go(this.host, to); return b; };
    const said = short(this.path, this.home), parts = said.split('/').filter(Boolean), out = [], root = said[0] === '/';
    if (root) out.push(crumb('/', '/', !parts.length));
    parts.forEach((p, i) => {
      const to = root ? '/' + parts.slice(0, i + 1).join('/') : this.home + parts.slice(1, i + 1).map(p => '/' + p).join('');
      if (i || root) out.push(el('i', '', '›'));
      out.push(crumb(p, to, i === parts.length - 1));
    });
    this.crumbs.replaceChildren(...out);
    this.crumbs.scrollLeft = 1e6;

    const rows = [], now = Date.now() / 1000;
    if (this.drafts?.length) {
      rows.push(el('h3', '', W.drafts), ...this.drafts.map(d => this.row(icons.file(), nameOf(d.path), `${d.host ?? state.mac} · ${short(folderOf(d.path), d.host === (this.host ?? undefined) ? this.home : '')}`, () => this.page.open({ host: d.host ?? null, path: d.path }), 'file draft', d)));
      rows.push(el('h3', '', W.folder));
    }
    if (this.path && this.path !== '/') rows.push(this.row(icons.up(), '..', '', () => this.go(this.host, folderOf(this.path)), 'up'));
    if (this.why) rows.push(this.trouble());
    // By a dot, or by the word of the system it is on.
    const shows = i => this.hidden || i.n[0] !== '.' && !i.h;
    for (const i of this.items ?? []) {
      if (!shows(i)) continue;
      const path = join(this.path, i.n), time = i.m ? when(i.m, W, now) : '';
      if (i.d) rows.push(this.row(icons.folder(), i.n, time, () => this.go(this.host, path), 'folder', { path }));
      else rows.push(this.row(isPicture(i.n) ? icons.picture() : icons.file(), i.n, computer ? bytes(i.s ?? 0) : [i.s != null && bytes(i.s), time].filter(Boolean).join(' · '), () => this.page.open({ host: this.host, path }), 'file', { path, host: this.host }, time));
    }
    if (this.items && !this.items.some(shows)) rows.push(el('p', 'empty', this.items.length ? W.onlyHidden : W.empty));
    if (this.all) rows.push(el('p', 'empty', W.notAll(this.items.length, this.all)));
    this.rows.replaceChildren(...rows);
    this.mark();
  }
  row(icon, said, sub, act, kind, of, time) {
    const { computer } = this.page, what = el('div', '', name(said)), b = el('button', 'f ' + kind, el('i', '', icon), what);
    if (computer) { if (kind !== 'folder' && sub) b.append(el('em', '', sub)); b.title = [said, time].filter(Boolean).join('\n'); } else {
      if (sub) what.append(el('span', 'sub', sub));
      if (kind === 'folder') what.append(icons.on());
    }
    b.of = of;
    b.onclick = act;
    return b;
  }
  // The one that is open is marked.
  mark() {
    const f = this.page.ahead();
    for (const b of this.rows.children) if (b.of) b.classList.toggle('on', !!f && b.of.path === f.path && (b.of.host ?? null) === (f.host ?? null));
  }
  trouble() {
    const W = this.page.words(), off = this.why === 'connect' && this.host, b = el('button', 'act', off ? W.connect(this.host) : W.retry);
    b.onclick = () => (off ? this.page.connect(this.host) : this.go(this.host, this.path));
    return el('div', 'trouble', el('p', '', this.page.trouble(this.why, this.host)), ...(off && this.page.closed(this.host) ? [] : [b]));
  }

  // Another machine; hidden files.
  // Those that are hidden as well, or not: chosen here or in the settings.
  shows(hidden) { this.hidden = hidden; this.page.kept.set('hidden', hidden); const y = this.rows.scrollTop; this.draw(); this.rows.scrollTop = y; }
  choose() {
    const W = this.page.words(), { state, item } = this.page, t = this.page.last();
    const l = this.page.places().map(p => { const b = item(p.name, () => p.go(), p.on); b.disabled = !p.go; return b; });
    // The rest is about folders.
    if (state.side === 'ports') return this.page.menu(l, this.at);
    l.push(el('hr'));
    if (t && (this.visits || this.place && (this.path !== this.place || this.there !== this.host))) l.push(item(W.toTab, () => this.follow()));
    l.push(item(W.hidden, () => this.shows(!this.hidden), this.hidden));
    this.page.menu(l, this.at);
  }
}
