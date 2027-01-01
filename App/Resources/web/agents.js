// What programs do through carTerm, as the page shows it (technical-design.md §24.5–§24.7): what
// they ask first, the commands that they run, and the commands of the user's scripts; and what is
// selected in a terminal goes to one of them. Each service of the network tells of its own.
import { el, more } from './sheet.js';

// No longer than this (§14.8): an agent reads the rest in the tab itself.
const LIMIT = 16384;
// The list of tabs has those that take longer than a moment; one that took a while stays there
// for a minute after its end, and the way to all of them for ten.
const MOMENT = 1500, WHILE = 5000, STAYS = 60000, ALL = 600000;

// Neither control characters nor those that turn the direction of what follows.
const clean = s => s.replace(/\r\n?/g, '\n').replace(/(?![\n\t\u200C\u200D])[\p{Cc}\p{Cf}]/gu, '');
const trimmed = s => clean(s).split('\n').map(l => l.trimEnd()).join('\n').replace(/^\n+|\n+$/g, '');
// The beginning and the end, in whole lines: how it ended says more than how it began.
function cut(s, left) {
  const size = t => new TextEncoder().encode(t).length, lines = s.split('\n');
  if (size(s) <= LIMIT) return s;
  const take = (l, room) => { let n = 0, used = 0; for (const t of l) { used += size(t) + 1; if (used > room) break; n++; } return n; };
  const head = take(lines, LIMIT / 4), tail = Math.min(lines.length - head, take([...lines].reverse(), LIMIT * 3 / 4)), out = lines.length - head - tail;
  return head + tail && out > 0 ? [...lines.slice(0, head), left(out), ...lines.slice(lines.length - tail)].join('\n') : s.slice(0, LIMIT / 8) + ' … ' + s.slice(-LIMIT / 8);
}
// As ⌘L on the Mac puts it: where it is from, and the text between fences.
export function quote(place, text, left) {
  const body = cut(trimmed(text), left), fence = '`'.repeat(Math.max(3, ...[...body.matchAll(/`+/g)].map(m => m[0].length + 1)));
  return `${clean(place)}\n${fence}\n${body}\n${fence}\n`;
}

// A command in one line: its first that says something, without the way there.
export function brief(s) {
  const lines = s.split('\n').map(l => l.trim()).filter(Boolean), goes = /^(cd\s+("[^"]*"|'[^']*'|\S+)|set\s+[-+]\S+)\s*(&&|;|$)\s*/;
  let i = 0, l = lines[0] ?? '';
  while (goes.test(l)) { l = l.replace(goes, ''); if (!l) { if (i + 1 >= lines.length) return lines[0]; l = lines[++i]; } }
  return l + (i + 1 < lines.length ? ' ⏎…' : '');
}

export class Agents {
  // page: { links(): the services that are there, words(), sheet: the settings' own, show(), toast, drop(items, at), item,
  // tab(id), tabs(), choose(id), current(): the tab in front, main(), link(id): that keeps the tab, put(text), copy(text), back() }
  constructor(page, dialog, hand) {
    Object.assign(this, { page, el: dialog, hand, now: null, open: null });
    dialog.addEventListener('cancel', e => { e.preventDefault(); this.says(-1); });
    dialog.addEventListener('close', () => { const q = this.now; this.now = null; if (q) page.back(); this.ask(); });
    setInterval(() => this.tick(), 1000);
    this.select();
  }

  // What a service says. true: it was one of these.
  heard(l, m) {
    if (m.t === 'asks') { l.asks = m.list; this.ask(); }
    else if (m.t === 'works') { l.works = m.list; l.ahead = Date.now() - (m.now ?? Date.now()); this.page.show(); this.look(); }
    else if (m.t === 'scripts') { l.scripts = m.list; this.page.show(); this.page.sheet.changed(); }
    else if (m.t === 'note') this.note(m);
    else return false;
    return true;
  }
  // It knows nothing any more of what it has said, or is not there.
  gone(l) { l.asks = []; l.works = []; l.scripts = []; this.ask(); }

  // MARK: What they ask

  // One at a time, the first answer counts, wherever it is given; the others take it away.
  ask() {
    const all = this.page.links().flatMap(l => (l.asks ?? []).map(q => ({ l, q }))), now = this.now;
    if (now) { if (!all.some(a => a.q.id === now.q.id)) this.el.close(); return; }
    const next = all[0];
    if (!next || this.el.open) return;
    this.now = next;
    const W = this.page.words().agent, { q } = next, form = el('form'), d = this.el;
    const text = W.asks[q.kind]?.(q.by || W.someone, q) ?? W.asks.run(q.by || W.someone, q), pre = el('pre', '', (q.detail ?? '').slice(0, 4000)), many = el('div', 'many');
    form.append(el('h3', '', q.kind === 'ask' ? q.title : text), el('p', '', [q.kind === 'ask' && q.by, q.from && W.from(q.from), q.red && W.red].filter(Boolean).join('\n')), pre, many);
    const answers = q.kind === 'ask' ? (q.options?.length ? [...q.options.map((o, i) => [o, i]), [W.noAnswer, -1]] : [[W.yes, 0], [W.no, -1]]) : [[W.allow, 0], ...(q.always ? [[W.always, 1]] : []), [W.refuse, -1]];
    for (const [s, n] of answers) {
      const b = el('button', n === 0 && q.kind !== 'ask' ? 'first' : '', s);
      b.type = 'button'; b.onclick = () => this.says(n);
      // It comes while somebody types, or taps.
      if (n >= 0) { b.disabled = true; setTimeout(() => { b.disabled = false; }, 800); }
      many.append(b);
    }
    form.onsubmit = e => e.preventDefault();
    d.className = 'several'; d.replaceChildren(form); d.tabIndex = -1;
    d.showModal(); d.focus();
  }
  says(n) {
    const a = this.now;
    if (!a) return;
    a.l.asks = (a.l.asks ?? []).filter(q => q.id !== a.q.id);
    a.l.say({ t: 'answer', id: a.q.id, n });
    this.el.close();
  }
  note(m) {
    const t = m.tab && this.page.tab(m.tab), W = this.page.words();
    this.page.toast([m.script ? W.agent.failed(m.script) : m.title, m.text].filter(Boolean).join(W.colon) || m.name, 8000, t && t.id !== this.page.current() ? [W.agent.look, () => this.page.choose(t.id)] : null);
  }

  // MARK: What they run

  // Those that run first, then the latest.
  works() { return this.page.links().flatMap(l => (l.works ?? []).map(w => ({ l, w }))).sort((a, b) => !a.w.ended - !b.w.ended ? !b.w.ended - !a.w.ended : b.w.began + b.l.ahead - a.w.began - a.l.ahead); }
  recent() {
    const now = l => Date.now() - l.ahead, all = this.works();
    return [...all.filter(({ l, w }) => !w.ended && now(l) - w.began > MOMENT).slice(0, 8), ...all.filter(({ l, w }) => w.ended && w.ended - w.began > WHILE && now(l) - w.ended < STAYS).slice(0, 3)];
  }
  get some() { return this.works().some(({ l, w }) => !w.ended || Date.now() - l.ahead - w.ended < ALL); }
  took({ l, w }) {
    const s = Math.max(0, ((w.ended ?? Date.now() - l.ahead) - w.began) / 1000), W = this.page.words().agent;
    return w.ended && s < 1 ? `${Math.round(s * 1000)} ms` : s < 60 ? W.seconds(w.ended ? s.toFixed(1) : Math.floor(s)) : s < 3600 ? W.minutes(Math.floor(s / 60), Math.floor(s % 60)) : W.hours(Math.floor(s / 3600), Math.floor(s / 60) % 60);
  }
  how(x) {
    const W = this.page.words().agent, { w } = x, t = this.took(x);
    return w.ended ? (w.stopped ? [W.stopped(t)] : w.status ? [W.exit(w.status, t), 'fails'] : [W.finished(t)]) : w.stopped ? [W.stopping] : w.left ? [W.left(t)] : [W.runs(t)];
  }
  // For the list of tabs: [its title, its rows]; null: there are none.
  list(ring) {
    const all = this.recent(), W = this.page.words().agent;
    if (!this.some) return null;
    const h = el('h3', 'with', W.running), b = el('button', '', W.all);
    b.onclick = () => this.all();
    h.append(b);
    return [h, all.map((x, i, l) => this.row(x, ring, i === l.length - 1))];
  }
  row(x, ring, last) {
    const { w } = x, b = el('button', 'tab work' + (last ? ' last' : '')), mark = el('span', 'sign'), inside = el('div', 'in'), what = el('div', 'what'), side = el('div', 'side'), [how, kind] = w.ended || w.stopped ? this.how(x) : [this.took(x)];
    if (!w.ended) mark.append(ring());
    what.append(el('div', 'name', brief(w.what)), el('div', 'sub', this.where(x)));
    const s = el('span', kind, how);
    if (!w.ended && !w.stopped) s.dataset.took = w.id;
    side.append(s); inside.append(what, side); b.append(mark, inside);
    b.title = `${this.where(x)}\n${w.what}`;
    b.onclick = () => this.one(x);
    return b;
  }
  where({ w }) { const t = w.tab && this.page.tab(w.tab); return [w.machine, t?.title ?? w.by].filter(Boolean).join(' · '); }
  sign() { return JSON.stringify([this.some, this.recent().map(({ w }) => [w.id, w.ended, w.stopped, w.left]), this.commands()]); }
  tick() {
    const at = document.querySelectorAll('[data-work], [data-took]');
    if (at.length) { const all = new Map(this.works().map(x => [x.w.id, x])); for (const s of at) { const x = all.get(s.dataset.work ?? s.dataset.took); if (x) s.textContent = s.dataset.took ? this.took(x) : this.how(x)[0]; } }
    // One comes after a moment, and goes after a while.
    const n = this.some + ' ' + this.recent().map(x => x.w.id);
    if (n !== this.count) { this.count = n; this.page.show(); }
    if (this.open && !this.open.x.w.ended && document.visibilityState === 'visible') this.read();
  }
  all() {
    const { sheet } = this.page, W = this.page.words().agent;
    sheet.show({ title: W.running, body: [sheet.head(''), ...this.works().slice(0, 30).map(x => this.line(x))] });
  }
  line(x) {
    const { sheet } = this.page, name = el('span', 'two one', brief(x.w.what)), [how, kind] = this.how(x), s = el('span', kind, how);
    name.append(el('small', '', this.where(x)));
    if (!x.w.ended) s.dataset.work = x.w.id;
    return sheet.row('', name, [s, more()], () => this.one(x));
  }
  // One of them: its whole command, what it has printed, and an end to it.
  one(x) {
    const { sheet } = this.page, W = this.page.words().agent, view = { title: x.w.machine, body: [], end: () => { this.open = null; } };
    this.open = { x, view, output: null };
    this.drawOne();
    sheet.show(view);
    this.read();
  }
  drawOne() {
    const { sheet } = this.page, W = this.page.words().agent, o = this.open;
    if (!o) return;
    const { x, view } = o, { w } = x, [how, kind] = this.how(x), t = w.tab && this.page.tab(w.tab), s = el('span', kind, how);
    if (!w.ended) s.dataset.work = w.id;
    view.body = [
      sheet.head(''), sheet.row(W.status, s), sheet.row(W.by, t?.title ?? w.by, t ? more() : null, t ? () => { sheet.close(); this.page.choose(t.id); } : null), ...(w.cwd ? [sheet.row(W.folder, w.cwd)] : []),
      sheet.head(W.command), el('pre', 'out', w.what), ...(o.output ? [sheet.head(W.output), el('pre', 'out', o.output)] : []),
    ];
    view.bad = w.ended || w.stopped ? null : { text: W.stop, act: () => { x.l.say({ t: 'stopwork', id: w.id }); } };
    if (sheet.view === view) sheet.draw();
  }
  async read() {
    const o = this.open;
    if (!o || o.reads) return;
    o.reads = true;
    const r = await o.x.l.question({ t: 'work', id: o.x.w.id }, 8000);
    o.reads = false;
    if (this.open !== o || !r.work || r.work.output === (o.output ?? '') && r.work.ended === o.x.w.ended) return;
    o.output = r.work.output ?? ''; o.x.w = r.work;
    this.drawOne();
  }
  // What is known of them is another now.
  look() {
    const o = this.open, w = o && (o.x.l.works ?? []).find(w => w.id === o.x.w.id);
    if (!w || w.ended === o.x.w.ended && w.stopped === o.x.w.stopped && w.left === o.x.w.left) return;
    o.x.w = w;
    this.drawOne(); this.read();
  }

  // MARK: The commands of scripts

  // The same on every service: as the one has them that is asked for it.
  commands() { return (this.page.main().scripts ?? []).flatMap(s => s.commands.map(c => ({ file: s.file, name: c }))); }
  // Given the tab in front, and what is selected in it.
  run(c) {
    const tab = this.page.current(), l = (tab && this.page.link(tab)) ?? this.page.main(), has = (l.scripts ?? []).some(s => s.file === c.file && s.commands.includes(c.name));
    (has ? l : this.page.main()).say({ t: 'script', do: 'run', file: c.file, command: c.name, tab: tab ?? null, text: trimmed(this.page.selected()) || null });
  }
  items() { return this.commands().map(c => this.page.item(c.name, () => this.run(c))); }

  // MARK: What is selected, for one of them

  // A word beside what is selected, where an agent runs: asked for a moment after the last change.
  select() {
    let wait = 0;
    this.found = []; this.at = -1e6;
    document.addEventListener('selectionchange', () => { clearTimeout(wait); this.hand.hidden = true; wait = setTimeout(() => this.offer(), 350); });
    // Pressed, it takes neither the selection nor the keyboard away.
    this.hand.addEventListener('pointerdown', e => e.preventDefault());
    this.hand.addEventListener('mousedown', e => e.preventDefault());
    this.hand.onclick = () => this.give();
  }
  async offer() {
    const text = this.page.selected(), from = this.page.current();
    if (!text.trim() || !from) return;
    if (performance.now() - this.at > 5000 || this.from?.id !== from) {
      this.at = performance.now(); this.found = []; this.from = { id: from };
      const same = this.from, source = this.page.link(from);
      await Promise.all(this.page.links().map(async l => {
        const r = await l.question({ t: 'agents', tab: from }, 6000);
        if (this.from !== same) return;
        if (l === source && r.from) Object.assign(same, r.from);
        this.found.push(...(r.list ?? []).map(a => ({ ...a, l })));
        this.show(text);
      }));
    }
    this.show(text);
  }
  // Its own tab last: what is quoted goes back into it only when there is no other.
  others() { const from = this.page.current(), all = this.found.filter(a => this.page.tab(a.id)), o = all.filter(a => a.id !== from?.toLowerCase()); return o.length ? o : all; }
  show(text) {
    if (this.page.selected() !== text || !this.others().length) return;
    const b = this.hand, W = this.page.words().agent, r = getSelection().getRangeAt(0).getBoundingClientRect(), all = b.parentNode.getBoundingClientRect();
    b.textContent = W.hand; b.hidden = false; this.text = text;
    // Below its end; on a screen that is touched the system's own menu is above it.
    b.style.left = Math.max(8, Math.min(r.right - all.left - b.offsetWidth, all.width - b.offsetWidth - 8)) + 'px';
    b.style.top = Math.max(8, Math.min(r.bottom - all.top + 10, this.page.floor() - all.top - b.offsetHeight - 10)) + 'px';
  }
  give() {
    // A tap may have taken the selection away.
    const all = this.others(), text = this.text, W = this.page.words().agent, title = a => this.page.tab(a.id).title;
    if (all.length > 1) return this.page.drop([el('h3', '', W.handTo), ...all.map(a => this.page.item(all.some(b => b !== a && title(b) === title(a)) ? a.name : title(a), () => this.into(a, text)))], this.hand);
    if (all.length) this.into(all[0], text);
  }
  into(a, text) {
    const W = this.page.words().agent, t = this.page.tab(a.id), { machine, folder } = this.from;
    const what = quote([machine, folder].filter(Boolean).join(':') || this.page.tab(this.page.current())?.place || '', text, W.leftOut);
    getSelection().removeAllRanges(); this.hand.hidden = true;
    this.page.choose(t.id);
    // What is pasted now might be taken for the answer to its question.
    if (t.state === 'blocked' || a.state === 'waiting') { this.page.copy(what, W.itWaits); return; }
    this.page.put(what);
  }
}
