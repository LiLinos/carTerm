// The window on a computer (technical-design.md §22.10): areas beside and under one another, each
// with a row of tabs and one terminal. How it is divided is known to this browser alone.
import { Pane } from './pane.js';
import { Find } from './find.js';

const el = (tag, name = '', ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };
const within = (n, least, most) => Math.max(least, Math.min(most, n));
const LEAST = { row: 200, column: 100 };
const sides = { left: ['row', true], right: ['row', false], up: ['column', true], down: ['column', false] };

class Area {
  constructor(page, stage, { tabs = [], on = null } = {}) {
    // file: the open one that is in front, instead of the terminal (§22.11).
    this.tabs = tabs; this.on = on; this.leaves = new Map(); this.file = null;
    this.strip = el('div', 'strip');
    this.said = el('span'); this.again = el('button'); this.foot = el('div', 'foot', this.said, this.again); this.foot.hidden = true;
    this.el = el('section', 'area', this.strip, stage, this.foot);
    this.pane = new Pane(stage, page, this.el);
  }
  toJSON() { return { tabs: this.tabs, on: this.on }; }
}

export class Desk {
  // page: as for a Pane, and { layout: { get(), set(it) }, front(pane), show(), list(on), listed(), sign(tab), end(tab), icons, add(like, room), close(tab), reconnect(tab), menu(tab, x, y) }.
  constructor(page, host, stage) {
    Object.assign(this, { page, host });
    this.blank = stage.cloneNode(true);
    this.blank.querySelector('textarea').remove();
    for (const e of [this.blank, ...this.blank.querySelectorAll('[id]')]) e.removeAttribute('id');
    this.corner = el('button', 'corner', page.icons.side()); this.corner.onclick = () => page.list(!page.listed());
    // The list has one of its own, in the same place.
    this.shut = el('button', 'corner on', page.icons.side()); this.shut.onclick = () => page.list(false);
    document.querySelector('#list .top').prepend(this.shut);
    this.status = el('span', 'status');
    // Beside the list's own while that is shut.
    this.gear = el('button', 'gear', page.icons.gear()); this.gear.onclick = () => page.settings();
    // The commands of scripts, where there are any.
    this.scripts = el('button', 'gear', page.icons.scripts()); this.scripts.onclick = () => page.scripts.open(this.scripts);
    this.zone = el('div', 'zone'); this.zone.hidden = true;
    host.append(this.zone);
    this.load(stage);

    const w = navigator.windowControlsOverlay, fit = () => {
      // What is left of the title bar between the window's buttons.
      const r = w?.visible ? w.getTitlebarAreaRect() : null;
      this.title = r && r.width ? { left: r.x, right: innerWidth - r.x - r.width, high: r.height } : { left: 0, right: 0, high: 0 };
      host.parentNode.parentNode.style.setProperty('--title', this.title.left + 'px');
      this.lay();
    };
    w?.addEventListener('geometrychange', fit);
    new ResizeObserver(fit).observe(host);
    const wake = () => host.classList.toggle('asleep', !document.hasFocus());
    addEventListener('focus', wake); addEventListener('blur', wake); wake();
    host.addEventListener('pointerdown', e => { const a = this.areas.find(a => a.el.contains(e.target)); if (a) this.focus(a); }, true);
    fit();
  }

  // As it was left, of the machine that the page is with; what was there before goes.
  // An area, or { way: 'row' | 'column', at: how much of it the first has, a, b, gap }.
  load(stage) {
    const { tree, now = 0 } = this.page.layout.get(), old = [], all = n => { if (n) old.push(n); if (n?.way) { all(n.a); all(n.b); } };
    all(this.tree);
    const revive = n => {
      if (n?.way) return this.join(n.way, n.at, revive(n.a), revive(n.b));
      const a = this.area(stage ?? this.blank.cloneNode(true), n);
      stage = null;
      return a;
    };
    this.tree = revive(tree);
    this.now = this.areas[now] ?? this.areas[0];
    this.page.front(this.now.pane);
    for (const n of old) if (n.way) n.gap.remove(); else { n.pane.end(); n.el.remove(); }
    if (old.length) this.lay();
  }
  area(stage, kept) {
    const a = new Area(this.page, stage, kept);
    a.again.onclick = () => this.page.reconnect(a.pane.tab);
    // The terminal keeps the keyboard; an open file has it once it is in front.
    a.strip.addEventListener('mousedown', e => e.preventDefault());
    this.host.append(a.el);
    return a;
  }
  join(way, at, a, b) {
    const n = { way, at, a, b, gap: el('div', 'gap ' + way) };
    n.gap.addEventListener('pointerdown', e => this.stretch(e, n));
    n.gap.addEventListener('dblclick', () => { n.at = .5; this.lay(); this.save(); });
    this.host.append(n.gap);
    return n;
  }
  get areas() { const out = [], go = n => { if (n.way) { go(n.a); go(n.b); } else out.push(n); }; go(this.tree); return out; }
  get panes() { return this.areas.map(a => a.pane); }
  parent(of, n = this.tree) { return !n.way ? null : n.a === of || n.b === of ? n : this.parent(of, n.a) ?? this.parent(of, n.b); }
  swap(old, now) { const p = this.parent(old); if (!p) this.tree = now; else if (p.a === old) p.a = now; else p.b = now; }
  save() { const plain = n => (n.way ? { way: n.way, at: n.at, a: plain(n.a), b: plain(n.b) } : n); this.page.layout.set({ tree: plain(this.tree), now: this.areas.indexOf(this.now) }); }

  // Each has a place of its own, and stays where it is in the page: moved, it would lose where it was scrolled to.
  lay() {
    const put = (n, x, y, w, h) => {
      if (!n.way) {
        n.box = { x, y, w, h };
        Object.assign(n.el.style, { left: x + 'px', top: y + 'px', width: w + 'px', height: h + 'px' });
        n.strip.style.paddingLeft = !x && !y ? Math.max(0, this.title.left - this.host.offsetLeft) + 'px' : ''; n.strip.style.paddingRight = !y && x + w >= this.host.clientWidth - 1 ? this.title.right + 'px' : '';
        return;
      }
      const row = n.way === 'row', all = (row ? w : h) - 1, one = Math.round(all * n.at);
      n.box = { x, y, w, h };
      if (row) { put(n.a, x, y, one, h); put(n.b, x + one + 1, y, all - one, h); } else { put(n.a, x, y, w, one); put(n.b, x, y + one + 1, w, all - one); }
      Object.assign(n.gap.style, { left: (row ? x + one : x) + 'px', top: (row ? y : y + one) + 'px', width: (row ? 1 : w) + 'px', height: (row ? h : 1) + 'px' });
    };
    const s = this.host.closest('.desk').style;
    if (this.title.high) s.setProperty('--strip', this.title.high + 'px'); else s.removeProperty('--strip');
    put(this.tree, 0, 0, this.host.clientWidth, this.host.clientHeight);
    this.draw();
  }
  stretch(e, n) {
    if (e.button) return;
    const row = n.way === 'row', box = this.host.getBoundingClientRect(), all = row ? n.box.w : n.box.h, from = row ? box.left + n.box.x : box.top + n.box.y;
    const least = Math.min(.45, LEAST[n.way] / all), move = m => { n.at = within(((row ? m.clientX : m.clientY) - from) / all, least, 1 - least); this.lay(); };
    e.preventDefault();
    n.gap.setPointerCapture(e.pointerId);
    n.gap.addEventListener('pointermove', move);
    n.gap.addEventListener('lostpointercapture', () => { n.gap.removeEventListener('pointermove', move); this.save(); }, { once: true });
  }

  // MARK: Tabs

  // Tabs are what they are on the Mac; those gone there are gone here. Of one on the screen the Mac
  // says so itself, or which other one has taken its place.
  sync() {
    // Not all of the services have said yet which tabs they keep (§23.14).
    const coming = this.page.coming();
    for (const a of this.areas) {
      for (const id of [...a.tabs]) if (!coming && !this.page.tab(id) && (id !== a.on || a.pane.stream === null)) this.remove(a, id);
      if (a.on && (a.file?.id ?? a.pane.id) !== a.on) { if (!coming || this.page.tab(a.on)) this.turn(a, a.on); }
      else if (!a.on) a.pane.none.textContent = this.page.words().start;
    }
  }
  of(id) { return this.areas.find(a => a.tabs.includes(id)); }
  // The keyboard goes to what is in front.
  hand() { if (this.now.file) this.now.file.focus(); else this.page.take(); }
  focus(a) {
    if (this.now === a) return;
    this.now = a;
    this.page.front(a.pane);
    this.save(); this.page.show();
  }
  choose(id, area = this.now) {
    const a = this.of(id) ?? area;
    if (!a.tabs.includes(id)) a.tabs.splice(a.tabs.indexOf(a.on) + 1, 0, id);
    this.turn(a, id);
    this.focus(a);
    this.save(); this.page.show();
  }
  turn(a, id) {
    const f = id?.startsWith('file:') ? this.page.tab(id) : null;
    if (a.file !== f) {
      // It may be in another area by now.
      if (a.file?.el.parentNode === a.el) { a.file.hides(); a.file.el.remove(); }
      a.file = f;
      if (f) { a.pane.leave(); a.el.append(f.el); f.shown(); }
    }
    if (f || !id) a.on = id; else if (a.on !== id || a.pane.id !== id) { a.on = id; a.pane.look(id); }
  }
  // An open file: where it is, beside other files, or here.
  file(id) { this.choose(id, this.areas.filter(a => a.tabs.some(t => t.startsWith('file:'))).sort((a, b) => (b === this.now) - (a === this.now))[0]); }

  // Opened for this page, or in the place of what a terminal showed.
  opened(id, stream) {
    const a = stream == null ? null : this.areas.find(a => a.pane.stream === stream), ask = this.asked;
    if (a && !this.of(id)) { a.tabs[a.tabs.indexOf(a.on)] = id; this.turn(a, id); this.save(); this.page.show(); return; }
    this.asked = null;
    if (ask && performance.now() - ask.at < 20000 && this.areas.includes(ask.area) && !this.of(id)) return this.divide(ask.area, ask.side, id);
    this.choose(id);
  }
  gone(stream) { const a = this.areas.find(a => a.pane.stream === stream); if (a?.on) { this.remove(a, a.on); this.page.show(); } }

  // The Mac's own tabs go on there; one of this page's is closed.
  drop(id) { const t = this.page.tab(id), a = this.of(id); if (t?.file) t.close().then(ok => { if (ok && this.of(id)) { this.remove(this.of(id), id); this.page.show(); } }); else if (t?.loose && !t.readOnly && !t.away) this.page.close(t); else if (a) { this.remove(a, id); this.page.show(); } }
  remove(a, id) {
    const i = a.tabs.indexOf(id);
    a.tabs.splice(i, 1);
    if (a.on === id) {
      a.on = null;
      const next = a.tabs[i] ?? a.tabs[i - 1];
      this.turn(a, next ?? null);
      if (!next) a.pane.leave(this.page.words().start);
    }
    if (id.startsWith('file:')) this.page.forget(id);
    if (!a.tabs.length) this.dissolve(a);
    this.save();
  }
  // Closed, and back again: where it was, while that is there.
  take(id) { const a = this.of(id), at = a?.tabs.indexOf(id); if (a) this.remove(a, id); return { a, at }; }
  put(id, { a, at }) {
    if (this.areas.includes(a) && !this.of(id)) a.tabs.splice(at, 0, id);
    this.choose(id); this.hand();
  }
  // The other half takes its room.
  dissolve(a) {
    const p = this.parent(a);
    if (!p) return;
    const rest = p.a === a ? p.b : p.a;
    this.swap(p, rest);
    if (this.now === a) { let n = rest; while (n.way) n = n.a; this.now = n; this.page.front(n.pane); }
    a.pane.end(); a.el.remove(); p.gap.remove();
    this.lay();
  }

  divide(a, side, id) {
    const [way, before] = sides[side], n = this.area(this.blank.cloneNode(true)), from = this.of(id);
    if (from) { from.tabs.splice(from.tabs.indexOf(id), 1); if (from.on === id) from.on = null; }
    this.swap(a, this.join(way, .5, before ? n : a, before ? a : n));
    n.tabs = [id];
    n.pane.none.textContent = '';
    this.lay();
    this.turn(n, id);
    this.focus(n);
    this.settle(from);
  }
  // What a tab was taken from.
  settle(from) {
    if (from && !from.tabs.length) this.dissolve(from); else if (from && !from.on) this.turn(from, from.tabs[from.tabs.length - 1]);
    this.save(); this.page.show();
  }
  move(id, a, at = a.tabs.length) {
    const from = this.of(id), i = from.tabs.indexOf(id);
    if (from === a) { a.tabs.splice(i, 1); a.tabs.splice(at, 0, id); this.save(); return this.page.show(); }
    from.tabs.splice(i, 1);
    if (from.on === id) from.on = from.tabs[i] ?? from.tabs[i - 1] ?? null;
    a.tabs.splice(at, 0, id);
    if (from.on) this.turn(from, from.on);
    this.turn(a, id); this.focus(a);
    this.settle(from);
  }

  // Another one like the one that is there, on that side of it.
  split(side) {
    // Beside a file: a terminal like the last one that was looked at.
    const a = this.now, t = a.file ? this.page.last() : a.pane.tab;
    if (!t && !a.file || t?.readOnly) return;
    const r = this.page.room(a.pane), row = sides[side][0] === 'row';
    this.asked = { area: a, side, at: performance.now() };
    this.page.add(t?.id, { cols: row ? Math.max(20, r.cols >> 1) : r.cols, rows: row ? r.rows : Math.max(5, r.rows >> 1) });
  }
  seek() {
    const p = this.now.pane;
    if (!p.id) return;
    p.find ??= new Find(p, this.page.words, { more: () => p.all(), closed: () => this.page.take() });
    p.find.open();
  }

  // MARK: Keys (by their places on the keyboard, whatever the input method)

  key(e) {
    if (!e.ctrlKey || e.altKey || e.metaKey) return false;
    const a = this.now, step = by => { const n = a.tabs.length; if (n > 1) this.choose(a.tabs[(a.tabs.indexOf(a.on) + by + n) % n]); };
    if (e.code === 'Tab') { step(e.shiftKey ? -1 : 1); this.hand(); return true; }
    if (!e.shiftKey) return false;
    const side = /^Arrow(Left|Right|Up|Down)$/.exec(e.code)?.[1].toLowerCase(), digit = /^Digit([1-9])$/.exec(e.code)?.[1];
    if (side) { if (!this.tree.way) return false; const n = this.beside(a, side); if (n) { this.focus(n); this.hand(); } return true; }
    if (digit) { if (a.tabs[digit - 1]) { this.choose(a.tabs[digit - 1]); this.hand(); } return true; }
    const act = { KeyF: () => this.seek(), KeyD: () => this.split('right'), KeyE: () => this.split('down'), KeyB: () => this.page.list(!this.page.listed()), KeyT: () => this.page.add(), KeyW: () => a.on && this.drop(a.on) }[e.code];
    if (act && !e.repeat) act();
    return !!act;
  }
  // The nearest on that side, across from the middle of this one.
  beside(a, side) {
    const { x, y, w, h } = a.box, row = side === 'left' || side === 'right', at = row ? y + h / 2 : x + w / 2;
    const far = ({ box: b }) => ({ left: x - b.x - b.w, right: b.x - x - w, up: y - b.y - b.h, down: b.y - y - h })[side];
    const off = ({ box: b }) => { const [from, size] = row ? [b.y, b.h] : [b.x, b.w]; return Math.max(0, from - at, at - from - size); };
    return this.areas.filter(o => o !== a && far(o) >= 0).sort((p, q) => off(p) + far(p) - off(q) - far(q))[0];
  }

  // MARK: How it looks

  draw() {
    if (this.pulling) return;
    const all = this.areas, W = this.page.words(), { tabs } = this.page.state, end = this.host.clientWidth - 1;
    this.host.classList.toggle('several', all.length > 1);
    for (const c of [this.corner, this.shut]) c.title = c.ariaLabel = W.list + ' (Ctrl+Shift+B)';
    this.gear.title = this.gear.ariaLabel = W.sheet.settings;
    this.scripts.title = this.scripts.ariaLabel = W.agent.scripts;
    const runs = this.page.scripts.any();
    // Somebody waits for an answer in a tab that is not on the screen.
    this.corner.classList.toggle('waits', tabs.some(t => t.state === 'blocked' && !all.some(a => a.on === t.id)));
    for (const a of all) {
      a.el.classList.toggle('now', a === this.now);
      const t = a.pane.tab;
      a.foot.hidden = !t?.over;
      a.said.textContent = t?.broken ?? ''; a.again.textContent = W.again; a.again.hidden = !!t?.readOnly;
      const left = !a.box.x && !a.box.y && !this.page.listed(), right = !a.box.y && a.box.x + a.box.w >= end, l = a.tabs.map(id => this.page.tab(id)).filter(Boolean);
      // One that is the same stays the same element: it may be under the mouse just now.
      const known = a.leaves, was = known.get(a.on)?.classList.contains('on');
      a.leaves = new Map(l.map(t => { const s = JSON.stringify([t, W.close]), e = known.get(t.id); if (e?.sign === s) return [t.id, e]; const n = this.leaf(a, t); n.sign = s; return [t.id, n]; }));
      for (const [id, e] of a.leaves) e.classList.toggle('on', id === a.on);
      const sign = [...a.leaves.keys(), left, right, runs, W.add].join();
      if (sign !== a.sign) {
        a.sign = sign;
        const plus = el('button', 'plus', this.page.icons.plus());
        a.row = el('div', 'leaves');
        plus.title = plus.ariaLabel = W.add; plus.onclick = () => { this.focus(a); this.page.add(); };
        a.strip.replaceChildren(...(left ? [this.corner] : []), a.row, plus, el('div', 'free'), ...(right ? [this.status, ...(runs ? [this.scripts] : []), this.gear] : []));
      }
      const now = [...a.leaves.values()];
      if (now.length !== a.row.children.length || now.some((e, i) => a.row.children[i] !== e)) a.row.replaceChildren(...now);
      if (!was || a.wide !== a.box.w) a.leaves.get(a.on)?.scrollIntoView({ block: 'nearest', inline: 'nearest' });
      a.wide = a.box.w;
    }
  }
  leaf(a, t) {
    const W = this.page.words(), shut = el('button', 'x', this.page.icons.shut()), end = el('span', 'end', ...this.page.end(t)), sign = el('span', 'sign', this.page.sign(t));
    const e = el('div', 'leaf' + (end.childNodes.length ? ' busy' : '') + (t.away ? ' away' : ''), sign, el('span', 'name', t.title));
    if (t.readOnly || !t.loose) e.append(el('span', 'where', t.readOnly ? W.readOnly : 'Mac'));
    e.append(end, shut);
    e.dataset.id = t.id;
    e.title = [t.title, t.place, t.broken ?? t.words].filter(Boolean).join('\n');
    shut.title = shut.ariaLabel = t.file ? W.closeIt : t.loose && !t.away ? W.close : W.takeOut;
    shut.onclick = () => this.drop(t.id);
    e.addEventListener('pointerdown', p => { if (p.button || shut.contains(p.target)) return; p.preventDefault(); this.choose(t.id); this.hand(); this.pull(p, a, t.id); });
    e.addEventListener('contextmenu', m => { m.preventDefault(); this.page.menu(t, m.clientX, m.clientY); });
    return e;
  }

  // MARK: Pulling a tab

  pull(e, a, id) {
    const host = this.host, all = [...a.strip.querySelectorAll('.leaf')], from = all.findIndex(l => l.dataset.id === id), leaf = all[from];
    if (!leaf) return;
    const wide = leaf.offsetWidth, box = leaf.getBoundingClientRect();
    let to = from, target = null, ghost = null;
    const still = () => all.forEach(l => { l.style.transform = ''; });
    const move = m => {
      if (m.pointerId !== e.pointerId) return;
      const x = m.clientX - e.clientX, y = m.clientY - e.clientY;
      if (!this.pulling) {
        if (Math.hypot(x, y) < 5) return;
        this.pulling = true;
        host.setPointerCapture(e.pointerId); host.classList.add('pulling'); leaf.classList.add('pulled');
      }
      const s = a.strip.getBoundingClientRect(), stays = m.clientY > s.top - 12 && m.clientY < s.bottom + 12 && m.clientX > s.left && m.clientX < s.right;
      host.classList.toggle('away', !stays);
      if (stays) {
        target = null; ghost?.remove(); ghost = null;
        const by = within(x, -from * wide, (all.length - 1 - from) * wide);
        to = within(from + Math.round(by / wide), 0, all.length - 1);
        all.forEach((l, i) => { l.style.transform = l === leaf ? `translateX(${by}px)` : i > from && i <= to ? `translateX(${-wide}px)` : i < from && i >= to ? `translateX(${wide}px)` : ''; });
      } else {
        still(); to = from;
        if (!ghost) { ghost = leaf.cloneNode(true); ghost.classList.add('ghost'); ghost.style.width = wide + 'px'; document.body.append(ghost); }
        ghost.style.left = m.clientX - Math.min(e.clientX - box.left, wide - 10) + 'px'; ghost.style.top = m.clientY - box.height / 2 + 'px';
        target = this.target(m.clientX, m.clientY, a);
      }
      this.point(target);
    };
    const end = u => {
      if (u.type === 'keydown' ? u.key !== 'Escape' : u.pointerId !== e.pointerId) return;
      if (u.type === 'keydown') { u.preventDefault(); u.stopImmediatePropagation(); }
      for (const n of ['pointerup', 'pointercancel']) host.removeEventListener(n, end);
      host.removeEventListener('pointermove', move); document.removeEventListener('keydown', end, true);
      if (!this.pulling) return;
      this.pulling = false;
      ghost?.remove(); still(); leaf.classList.remove('pulled'); host.classList.remove('pulling', 'away'); this.point(null);
      if (host.hasPointerCapture(e.pointerId)) host.releasePointerCapture(e.pointerId);
      if (u.type !== 'pointerup') return this.draw();
      if (!target) return this.move(id, a, to);
      if (target.side) this.divide(target.area, target.side, id); else this.move(id, target.area, target.at);
    };
    host.addEventListener('pointermove', move); document.addEventListener('keydown', end, true);
    for (const n of ['pointerup', 'pointercancel']) host.addEventListener(n, end);
  }
  // What is under the pointer: another row of tabs, the middle of another terminal, or one of the
  // sides of any. null: nothing would change.
  target(x, y, source) {
    const all = this.host.getBoundingClientRect();
    const area = this.areas.find(({ box: b }) => x >= all.left + b.x && x < all.left + b.x + b.w && y >= all.top + b.y && y < all.top + b.y + b.h);
    if (!area) return null;
    const s = area.strip.getBoundingClientRect();
    if (y < s.bottom) {
      if (area === source) return null;
      const at = [...area.strip.querySelectorAll('.leaf')].filter(l => { const r = l.getBoundingClientRect(); return x > r.left + r.width / 2; }).length;
      return { area, at };
    }
    const left = (x - s.left) / s.width, up = (y - s.bottom) / (area.box.h - s.height), near = Math.min(left, 1 - left, up, 1 - up);
    if (near >= .25) return area === source ? null : { area };
    if (area === source && area.tabs.length === 1) return null;
    return { area, side: near === left ? 'left' : near === 1 - left ? 'right' : near === up ? 'up' : 'down' };
  }
  // Lights where it would go.
  point(t) {
    this.zone.hidden = !t;
    if (!t) return;
    const { x, y, w, h } = t.area.box, bar = t.area.strip.offsetHeight, strip = t.at !== undefined;
    let r = strip ? [x, y, w, bar] : [x, y + bar, w, h - bar];
    if (t.side === 'left' || t.side === 'right') r = [t.side === 'right' ? r[0] + r[2] / 2 : r[0], r[1], r[2] / 2, r[3]];
    if (t.side === 'up' || t.side === 'down') r = [r[0], t.side === 'down' ? r[1] + r[3] / 2 : r[1], r[2], r[3] / 2];
    ['left', 'top', 'width', 'height'].forEach((k, i) => { this.zone.style[k] = r[i] + (i < 2 ? 2 : -4) + 'px'; });
  }
}
