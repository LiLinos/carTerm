// One open file (technical-design.md §22.11): a page of its own on a phone, in the terminal's place
// on a tablet, a tab on a computer. It is the Mac's, or a host's: nothing of it stays on this device,
// and what is not saved yet is kept on the Mac.
import { blob, source } from './pictures.js';
import { touched } from './keyboard.js';
import { Text } from './text.js';
import { prose } from './prose.js';
import { keyOf, press, drag } from './typing.js';
import { icons, nameOf, folderOf, join, short, bytes, when } from './files.js';

const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };
const svg = (box, ...ds) => {
  const make = (tag, a) => { const e = document.createElementNS('http://www.w3.org/2000/svg', tag); for (const k in a) e.setAttribute(k, a[k]); return e; }, s = make('svg', { viewBox: box });
  s.append(...ds.map(d => make('path', { d })));
  return s;
};
const pictures = {
  back: () => svg('0 0 12 20', 'M10 2 2 10l8 8'), shut: () => svg('0 0 20 20', 'm4 4 12 12M16 4 4 16'),
  pencil: () => svg('0 0 22 22', 'm4 18 .9-4.2L14.6 4a1.9 1.9 0 0 1 2.7 0l.7.7a1.9 1.9 0 0 1 0 2.7L8.2 17.1z', 'm12.8 5.8 3.4 3.4'),
  side: () => svg('0 0 22 18', 'M4.4 1h13.2A3.4 3.4 0 0 1 21 4.4v9.2a3.4 3.4 0 0 1-3.4 3.4H4.4A3.4 3.4 0 0 1 1 13.6V4.4A3.4 3.4 0 0 1 4.4 1zM8 1v16'),
  dots: () => { const s = svg('0 0 22 6', 'M3 3h.01M11 3h.01M19 3h.01'); s.setAttribute('class', 'dots'); return s; },
};

export const idOf = (host, path) => `file:${encodeURIComponent(host ?? '')}:${path}`;
export function placeOf(id) { const m = /^file:([^:]*):(.*)$/s.exec(id); return m && { host: decodeURIComponent(m[1]) || null, path: m[2] }; }

export class Doc {
  // page: { computer, words(), state, ask(message), say(message), changed(doc), done(doc), open(file, doc),
  // list(host, path), view(file, name), choose(question), ask1(question), menu(items, under), item, sizes(), connect(host), trouble(why, host), side() }.
  // reply: what the Mac has said about it already.
  constructor(page, { host = null, path, line }, reply) {
    Object.assign(this, { page, host, path, id: idOf(host, path), title: nameOf(path), file: true, loose: true, kind: null, dirty: false, editing: false, mine: null });
    this.source = !/\.(md|markdown)$/i.test(path) || !!line;
    this.bar = el('header', 'bar'); this.body = el('div', 'body'); this.note = el('p', 'notice'); this.keys = el('div', 'keys'); this.keys.hidden = this.note.hidden = true;
    this.el = el('section', 'doc', ...(page.computer ? [] : [this.bar]), this.note, this.body, this.keys);
    if (!page.computer) this.board();
    this.draw();
    if (reply) this.heard(reply); else this.load(line);
    this.timer = setInterval(() => this.poll(), 1000); this.polled = performance.now(); this.took = 0;
  }
  toJSON() { return [this.title, this.dirty, this.path]; }
  get place() { return `${this.host ?? this.page.state.mac} · ${short(folderOf(this.path), this.home)}`; }
  get W() { return this.page.words(); }
  // It can be written to here.
  get free() { return this.kind === 'text' && !this.fixed; }
  ask(m) { return this.page.ask({ t: 'file', host: this.host ?? undefined, path: this.path, ...m }); }

  // MARK: What is in it

  async load(line) {
    const r = await this.ask({ line });
    if (!this.over) this.heard(r);
  }

  heard(r) {
    if (r.same) return;
    this.why = r.why;
    if (r.why) { this.kind = this.kind && this.kind !== 'trouble' ? this.kind : 'trouble'; return this.draw(); }
    const first = !this.kind || this.kind === 'trouble', was = this.size;
    Object.assign(this, { home: r.home, size: r.size, modified: r.modified, tag: r.tag, fixed: r.fixed, crlf: r.crlf });
    if (r.kind === 'folder') return this.page.list(this.host, this.path, this);
    if (r.kind === 'picture') { this.page.done(this); return this.page.view(this, r.name); }
    this.kind = r.kind;
    if (r.kind === 'text') this.text(r, first); else if (r.kind === 'pdf') this.pdf(r); else this.body.replaceChildren(el('div', 'none', this.W.unknown(bytes(this.size))));
    if (first || was !== this.size) this.draw();
    this.page.changed(this);
  }

  text(r, first) {
    const v = this.view ??= new Text({ changed: () => this.typed(), more: way => this.more(way) });
    if (first) { this.scale(); if (!this.view.el.isConnected) this.body.replaceChildren(this.view.el); }
    [this.from, this.to] = [r.from, r.to];
    if (this.dirty) { this.saved = r.text; if (this.mine !== null) v.turn(r.text); return; }
    this.saved = r.text; this.base = r.tag;
    if (first) {
      v.set(r.draft?.text ?? r.text, r.first ?? null);
      if (r.draft && r.draft.text !== r.text) { this.dirty = true; this.base = r.draft.tag; this.source = true; } else if (r.draft) this.keep();
      this.show();
      if (this.free && (this.page.computer ? this.source : this.dirty)) this.edit(true);
      if (this.wants) this.focus();
      if (r.line) v.go(r.line, true);
    } else {
      const end = v.isAtEnd && !this.editing && v.el.scrollTop > 0;
      v.turn(r.text);
      if (!this.source) this.show();
      if (end) v.end();
    }
    v.near();
  }
  // Another place in it, that was asked for.
  async go(line) {
    if (!line || this.kind !== 'text') return;
    this.source = true; this.show();
    const v = this.view;
    if (this.fixed === 'big' && (v.first === null || line < v.first || line >= v.first + v.lines.length - 1)) {
      const r = await this.ask({ line });
      if (r.why || this.over) return;
      v.set(r.text, r.first ?? null); [this.from, this.to] = [r.from, r.to];
    }
    v.go(line, true);
  }
  // The parts of a large one, as they are come to.
  async more(way) {
    if (this.fixed !== 'big' || this.getting || (way === 'up' ? this.from <= 0 : this.to >= this.size)) return;
    this.getting = true;
    const [from, to] = [this.from, this.to], r = await this.ask(way === 'up' ? { until: from } : { from: to });
    this.getting = false;
    if (r.why || r.kind !== 'text' || this.over || this.from !== from || this.to !== to) return;
    this.size = r.size;
    if (way === 'up') { if (r.to === from) { this.from = r.from; this.view.prepend(r.text, r.first ?? undefined); } } else if (r.from === to) { this.to = r.to; this.view.append(r.text); }
    requestAnimationFrame(() => this.view.near());
  }
  async jump(end, anew) {
    const v = this.view;
    if (anew || this.fixed === 'big' && (end ? this.to < this.size : this.from > 0)) {
      const r = await this.ask(end ? { until: -1 } : { from: 0 });
      if (r.why || r.kind !== 'text') return;
      Object.assign(this, { from: r.from, to: r.to, size: r.size, tag: r.tag });
      v.set(r.text, r.first ?? null);
    }
    if (end) v.end(); else v.el.scrollTop = 0;
  }

  // Page by page, as they are come to.
  pdf(r) {
    this.near?.disconnect(); this.near = null;
    if (r.pages) this.pages = r.pages; else if (r.page === 1) return this.whole(r.name, r.less);
    const box = el('div', 'pdf');
    const get = async (e, n) => {
      if (e.src || e.asks) return;
      e.asks = true;
      const p = n === r.page && r.name ? r : await this.ask({ page: n });
      e.asks = false;
      if (!p.name) return;
      const i = new Image();
      source(p.name, s => { i.src = e.src = s; });
      e.replaceChildren(i);
    };
    const near = new IntersectionObserver(l => { for (const x of l) if (x.isIntersecting) get(x.target, x.target.n); }, { root: this.body, rootMargin: '700px 0px' });
    this.pages.forEach(([w, h], i) => { const e = el('div', 'page'); e.n = i + 1; e.style.aspectRatio = `${w} / ${h}`; e.onclick = () => e.src && this.page.view(this, null, e.src); box.append(e); near.observe(e); });
    this.near = near;
    const y = this.body.scrollTop;
    this.body.replaceChildren(box); this.body.scrollTop = y;
  }

  // The computer cannot draw it: the browser, if it can. On an iPhone or iPad it draws the first page.
  // `less`: it could, with what draws them installed there.
  whole(name, less) {
    if (navigator.pdfViewerEnabled && !touched) {
      const f = el('iframe', 'whole');
      f.title = this.title;
      blob(name).then(u => { f.src = u; }, () => {});
      return this.body.replaceChildren(f);
    }
    const i = new Image(), e = el('div', 'page', i);
    e.onclick = () => i.naturalWidth && this.page.view(this, null, i.src);
    i.onload = () => { e.style.aspectRatio = `${i.naturalWidth} / ${i.naturalHeight}`; };
    i.onerror = () => e.remove();
    source(name, s => { i.src = s; });
    this.body.replaceChildren(el('div', 'pdf', less ? el('p', '', this.W.firstPage(this.page.state.mac)) : '', e));
  }

  // Now and then, whether it is another one now.
  async poll() {
    if (this.over || this.polling || document.hidden || !this.page.state.online || !this.el.isConnected || !this.kind || performance.now() - this.polled < Math.max(4000, 20 * this.took)) return;
    const big = this.fixed === 'big', from = this.polled = performance.now();
    if (big && this.to < this.size) return;
    this.polling = true;
    const r = this.kind === 'trouble' ? await this.ask({}) : await this.ask({ tag: this.tag, ...(big && { from: this.to }) });
    this.polling = false; this.took = performance.now() - from;
    if (this.over || r.why === 'none' || this.saving) return;
    const why = this.why;
    if (r.why) { this.why = r.why; if (why !== r.why) this.draw(); return; }
    this.why = undefined;
    if (why && this.kind !== 'trouble') this.draw();
    if (r.same) return;
    if (big && r.fixed === 'big' && r.size >= this.size && r.from === this.to) {
      const end = this.view.isAtEnd;
      Object.assign(this, { size: r.size, to: r.to, modified: r.modified, tag: r.tag });
      if (r.text) this.view.append(r.text);
      if (end) this.view.end();
      return this.draw();
    }
    // Shorter than it was: another one, from its end.
    if (big && r.fixed === 'big') return this.jump(true, true);
    this.heard(r);
  }

  // MARK: Changing it

  edit(on) {
    if (on && !this.source) { this.source = true; this.show(); }
    if (this.mine !== null) this.view.turn(this.mine);
    this.editing = on; this.mine = null;
    this.view.edit(on);
    this.keys.hidden = !on || this.page.computer;
    this.draw();
    if (on && !this.page.computer) this.view.area.focus({ preventScroll: true });
  }
  typed() {
    const was = this.dirty;
    this.dirty = this.view.value !== this.saved;
    clearTimeout(this.drafting);
    if (this.dirty) this.drafting = setTimeout(() => this.keep(), 1000); else if (was) { this.base = this.tag; this.keep(); }
    if (was !== this.dirty) { this.draw(); this.page.changed(this); }
  }
  // On the Mac, for when this page is gone; there no more once it is saved.
  keep() {
    clearTimeout(this.drafting); this.drafting = 0;
    if (this.fixed) return;
    this.page.say({ t: 'draft', host: this.host ?? undefined, path: this.path, tag: this.base, ...(this.dirty && { text: this.mine ?? this.view.value }) });
  }
  // The page is about to go, or its line is there again.
  flush(again) { if (this.dirty && (this.drafting || again)) this.keep(); }

  // true: it is on the Mac now.
  async save(over = false) {
    if (this.saving || !this.free) return false;
    if (this.mine !== null) this.back();
    if (!this.dirty) { if (!this.page.computer) this.edit(false); return true; }
    clearTimeout(this.drafting); this.drafting = 0;
    this.saving = true; this.draw(); this.page.changed(this);
    const text = this.view.value, r = await this.page.ask({ t: 'save', host: this.host ?? undefined, path: this.path, text, tag: this.base, crlf: this.crlf, over });
    this.saving = false;
    if (r.ok) {
      Object.assign(this, { base: r.tag, tag: r.tag, size: r.size, modified: r.modified, saved: text, why: undefined });
      this.dirty = this.view.value !== text;
      if (this.dirty) this.keep(); else if (!this.page.computer) this.edit(false);
    }
    this.draw(); this.page.changed(this);
    if (r.ok) return true;
    const W = this.W, gone = r.changed === -1;
    if (r.changed == null) { await this.page.choose({ title: W.notSaved, text: this.page.trouble(r.why, this.host), choices: [], cancel: W.closeIt }); return false; }
    const n = await this.page.choose(gone ? { title: W.goneTitle(this.title), text: W.goneText, choices: [W.makeAgain] }
      : { title: W.changedTitle(this.title), text: W.changedText(this.host ?? this.page.state.mac, when(r.changed, W)), choices: [W.lookNow, W.overwrite] });
    if (n === null) return false;
    if (gone || n === 1) return this.save(true);
    await this.look();
    return false;
  }
  // What is in it now; one's own text waits.
  async look() {
    const r = await this.ask({});
    if (r.why || r.kind !== 'text' || r.fixed || this.over) return;
    this.mine = this.view.value; this.editing = false;
    Object.assign(this, { size: r.size, modified: r.modified, tag: r.tag, saved: r.text });
    this.view.edit(false); this.view.turn(r.text); this.keys.hidden = true;
    this.draw(); this.page.changed(this);
  }
  back() { this.edit(true); }
  drop() { this.mine = null; this.view.turn(this.saved); this.dirty = false; this.base = this.tag; this.keep(); this.edit(this.page.computer); this.page.changed(this); }

  async cancel() {
    const W = this.W;
    if (!this.dirty) return this.edit(false);
    if (await this.page.choose({ title: W.discard(this.title), text: W.discardText, choices: [[W.throwAway, 'bad']], cancel: W.goOn }) !== null) this.drop();
  }
  // Whether it may be closed.
  async close() {
    if (!this.dirty) return true;
    const W = this.W, n = await this.page.choose({ title: W.saveFirst(this.title), text: '', choices: [W.save, [W.dontSave, 'bad']] });
    if (n === 0) return this.save();
    if (n === 1) { this.dirty = false; this.keep(); return true; }
    return false;
  }
  // The end of it here. What is not saved stays on the Mac.
  end() { this.flush(); this.over = true; clearInterval(this.timer); this.near?.disconnect(); this.el.remove(); }

  // MARK: How it looks

  // Set for reading, or as it is written.
  show() {
    if (this.source) { if (this.body.firstChild !== this.view.el) { this.body.replaceChildren(this.view.el); this.view.near(); } } else {
      const y = this.body.scrollTop, dir = folderOf(this.path);
      const e = prose(this.view.value, {
        go: p => this.page.open({ host: this.host, path: p[0] === '~' ? join(this.home, '.' + p.slice(1)) : join(dir, p) }, this),
        picture: (p, alt) => {
          const box = el('i', 'shot', alt || nameOf(p)), path = join(dir, p);
          this.page.ask({ t: 'file', host: this.host ?? undefined, path }).then(r => { if (!r.name) return; const i = new Image(); i.alt = alt; i.onload = () => box.replaceChildren(i); source(r.name, s => { i.src = s; }); box.onclick = () => this.page.view({ path }, r.name); });
          return box;
        },
      });
      this.body.replaceChildren(e); this.body.scrollTop = y;
    }
    this.body.classList.toggle('prose', !this.source);
    this.draw();
  }
  turn(source) { this.source = source; if (this.page.computer && source && this.free && this.mine === null) { this.show(); this.edit(true); this.focus(); } else { if (this.editing) { this.editing = false; this.view.edit(false); } this.show(); } }
  scale() { const n = this.page.state.size; for (const [k, v] of [['--fs', n], ['--lh', Math.round(n * 1.52 * 2) / 2]]) this.el.style.setProperty(k, v + 'px'); if (this.view) requestAnimationFrame(() => this.view.many()); }
  // In front now: where it was, and typed in.
  shown() { const e = this.source && this.view ? this.view.el : this.body; e.scrollTop = this.y ?? e.scrollTop; this.polled = 0; }
  hides() { this.wants = false; this.y = (this.source && this.view ? this.view.el : this.body).scrollTop; }
  focus() { const v = this.view; this.wants = this.kind === null; if (this.editing) v.area.focus({ preventScroll: true }); else { const e = this.source && v ? v.el : this.body; e.tabIndex = -1; e.focus({ preventScroll: true }); } }

  get reads() { return /\.(md|markdown)$/i.test(this.path) && this.kind === 'text' && this.fixed !== 'big'; }
  // What there is to say about it in a few words.
  get status() { const W = this.W; return this.saving ? W.saving : this.dirty ? W.unsaved : ''; }
  draw() {
    const W = this.W, { computer, wide } = this.page, button = (name, icon, act, title) => { const b = el('button', name, icon); b.onclick = act; if (title) b.title = b.ariaLabel = title; return b; };
    if (this.kind === null) this.body.replaceChildren(el('div', 'none late', W.opening));
    if (this.kind === 'trouble') {
      const b = button('act', this.why === 'connect' ? W.connect(this.host) : W.retry, () => (this.why === 'connect' ? this.page.connect(this.host) : this.load()));
      this.body.replaceChildren(el('div', 'none', el('div', 'trouble', el('p', '', this.page.trouble(this.why, this.host)), b)));
    }
    // A line above the text: why it is only to be looked at, or what is the matter.
    const says = [];
    if (this.mine !== null) says.push(W.theirs, button('act', W.toMine, () => this.back()));
    else if (this.page.state.lost && this.kind !== 'trouble') says.push(this.page.trouble('away'));
    else if (this.why && this.kind !== 'trouble') says.push(this.page.trouble(this.why, this.host), ...(this.why === 'connect' ? [button('act', W.connect(this.host), () => this.page.connect(this.host))] : []));
    else if (this.fixed) says.push(W.fixed[this.fixed](bytes(this.size)), ...(this.fixed === 'big' ? [button('act', W.toEnd, () => this.jump(true))] : []));
    this.note.replaceChildren(...says); this.note.hidden = !says.length;

    const seg = () => { const a = button(this.source ? '' : 'on', W.set, () => this.turn(false)), b = button(this.source ? 'on' : '', W.plain, () => this.turn(true)); return el('div', 'seg', a, b); };
    if (computer) {
      this.choice?.remove(); this.choice = null;
      if (this.reads) this.el.append(this.choice = seg());
      return;
    }
    const sub = this.status || `${this.fixed ? W.readOnly + ' · ' : ''}${wide.matches && this.modified ? `${bytes(this.size)} · ${when(this.modified, W)}` : this.place}`;
    const parts = this.editing ? [button('word', W.cancel, () => this.cancel())]
      : [...(wide.matches ? [button('side', pictures.side(), () => this.page.side(), W.list)] : [button('back', pictures.back(), () => this.page.leave(this), W.back)])];
    parts.push(el('div', 'called', el('h2', '', this.title), el('p', this.status ? 'now' : '', sub)));
    if (this.editing) { const b = button('save', W.save, () => this.save()); b.disabled = !this.dirty || !!this.saving; parts.push(b); } else {
      if (this.reads && wide.matches) parts.push(seg());
      if (this.free && this.mine === null) parts.push(button('', pictures.pencil(), () => this.edit(true), W.change));
      const more = button('', pictures.dots(), () => this.page.menu(this.menu(), more), W.more);
      if (this.kind && this.kind !== 'trouble') parts.push(more);
      if (wide.matches) parts.push(button('shut', pictures.shut(), () => this.page.leave(this), W.closeIt));
    }
    this.bar.replaceChildren(...parts);
  }

  menu() {
    const W = this.W, { item, computer, wide } = this.page, out = [];
    if (this.reads && !computer && !wide.matches) out.push(item(W.set, () => this.turn(false), !this.source), item(W.plain, () => this.turn(true), this.source), el('hr'));
    if (this.kind === 'text' && this.source) out.push(item(W.toStart, () => this.jump(false)), item(W.toEnd, () => this.jump(true)));
    out.push(item(W.copyPath, () => this.page.copy(this.path)), item(W.showInList, () => this.page.list(this.host, folderOf(this.path))));
    if (this.kind === 'text') out.push(this.page.sizes());
    return out;
  }

  // The keys that a keyboard on the screen does not have.
  board() {
    const v = () => this.view, W = this.W, add = (name, kind, act, again) => { const b = keyOf(name, kind); b.ariaLabel = W.keys[name] ?? W[name]; if (act) press(b, act, again); this.keys.append(b); return b; };
    add('tab', '', () => v().indent());
    drag(add('arrows'), way => v().move(way), () => {});
    add('undo', '', () => v().undo()); add('redo', '', () => v().undo(true));
    this.keys.append(el('span', 'gap'));
    // A click, not the touch: only then does iOS hand over the clipboard.
    add('paste', 'plain').onclick = async () => { let t = ''; try { t = await navigator.clipboard.readText(); } catch { /* not allowed */ } if (t) v().put(t.replace(/\r\n?/g, '\n')); };
    const down = add('down', 'plain');
    down.ariaLabel = W.lower; down.onclick = () => v().area.blur();
    // Tapped, they do not take the keyboard away.
    this.keys.addEventListener('mousedown', e => e.preventDefault());
  }
}
export { icons };
