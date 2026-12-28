// Looking for a text in one terminal (technical-design.md §22.10): in the page, which has its lines;
// the Mac knows nothing of it.
const button = (name, path, act) => {
  const b = document.createElement('button'), s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  s.setAttribute('viewBox', '0 0 12 12'); p.setAttribute('d', path); s.append(p); b.append(s);
  b.ariaLabel = b.title = name; b.onclick = act;
  // The field keeps the keyboard.
  b.addEventListener('mousedown', e => e.preventDefault());
  return b;
};
// The same for all terminals; each puts its own places in.
const light = name => (globalThis.Highlight ? CSS.highlights.get(name) ?? CSS.highlights.set(name, new Highlight()).get(name) : null);
const lower = s => { const l = s.toLowerCase(); return l.length === s.length ? l : s; };

export class Find {
  // more(): get the lines that are not here yet. closed(): back to the terminal.
  constructor(pane, words, { more, closed }) {
    Object.assign(this, { pane, screen: pane.screen, talk: pane.talk, more, closed });
    this.kept = []; this.settled = 0; this.all = []; this.now = -1; this.ranges = [];
    const W = words();
    this.box = document.createElement('div'); this.box.className = 'find'; this.box.hidden = true;
    this.field = document.createElement('input'); this.count = document.createElement('span');
    Object.assign(this.field, { type: 'text', placeholder: W.find, spellcheck: false, autocomplete: 'off' });
    this.field.ariaLabel = W.find;
    this.words = words;
    this.box.append(this.field, this.count, button(W.previous, 'M2 8l4-4 4 4', () => this.go(-1)), button(W.next, 'M2 4l4 4 4-4', () => this.go(1)), button(W.endFind, 'M2 2l8 8M10 2l-8 8', () => this.close()));
    this.field.addEventListener('input', () => { this.now = -1; this.run(); this.show(); });
    this.field.addEventListener('keydown', e => {
      if (e.isComposing || e.keyCode === 229) return;
      if (e.key === 'Enter') { e.preventDefault(); this.go(e.shiftKey ? -1 : 1); }
      else if (e.key === 'Escape') { e.preventDefault(); this.close(); }
    });
    pane.stage.append(this.box);
  }

  get isOpen() { return !this.box.hidden; }
  open() {
    this.box.hidden = false;
    this.field.focus(); this.field.select();
    this.more();
    this.run(); this.show();
  }
  close() {
    this.box.hidden = true;
    this.kept = []; this.all = []; this.now = -1;
    this.light([], null);
    this.closed();
  }
  // Another tab is there.
  end() { if (this.isOpen) this.close(); }

  // MARK: Where it is

  // The terminal's lines, each as one, however it is cut; those above its screen do not change.
  lines() {
    const s = this.screen, b = s.buffer(), abs = s.trimmed, n = s.used(b), k = this.kept;
    if (this.term !== s.term || this.kind !== b.type) { this.term = s.term; this.kind = b.type; this.settled = 0; k.length = 0; }
    while (k.length && k[k.length - 1].at + k[k.length - 1].starts.length > this.settled) k.pop();
    const gone = k.findIndex(l => l.at >= abs);
    if (gone) k.splice(0, gone < 0 ? k.length : gone);
    const last = k[k.length - 1];
    for (let i = last ? last.at + last.starts.length - abs : s.skipped; i < n;) {
      const l = { at: abs + i, starts: [], text: '' };
      for (let on = true; on && i < n; i++) {
        on = !!b.getLine(i + 1)?.isWrapped;
        l.starts.push(l.text.length);
        const t = b.getLine(i)?.translateToString(!on) ?? '';
        l.text += on && s.spare(b, i) ? t.slice(0, -1) : t;
      }
      l.text = lower(l.text);
      k.push(l);
    }
    this.settled = b.type === 'normal' ? abs + b.baseY : 0;
    this.bottom = abs + b.length;
    return k;
  }

  // In the order of the page.
  run() {
    const what = lower(this.field.value), was = this.all[this.now], all = [], term = this.term, bottom = this.bottom;
    let by = 0;
    this.version = this.screen.version; this.at = performance.now();
    if (what && this.screen.term) {
      const every = (text, put) => { for (let i = text.indexOf(what); i >= 0; i = text.indexOf(what, i + what.length)) put(i); };
      if (!this.talk.box.hidden) for (const e of this.talk.list.children) if (!e.hidden) every(lower(e.textContent), i => all.push({ e, i }));
      const lines = this.lines();
      // Read anew, with more of its history: the end is the same.
      if (term !== this.term) by = this.bottom - bottom;
      for (const l of lines) every(l.text, i => all.push({ l, i }));
    }
    this.all = all; this.length = what.length;
    // Still the same one, though the lines were read again.
    if (was) this.now = all.findIndex(m => m.i === was.i && (was.e ? m.e === was.e : m.l?.at === was.l.at + by));
    if (this.now < 0 && all.length) this.now = this.nearest();
    this.tell();
  }
  tell() { this.count.textContent = !this.field.value ? '' : this.all.length ? `${this.now + 1}/${this.all.length}` : this.words().nothing; }

  // The first one in view, or else the last one above it.
  nearest() {
    const s = this.screen, top = s.scroll.scrollTop, end = top + s.scroll.clientHeight;
    let above = -1;
    for (let k = this.all.length - 1; k >= 0; k--) {
      const y = this.place(this.all[k]);
      if (y >= end - s.ch) { above = -1; continue; }
      if (y >= top) { above = k; continue; }
      return above >= 0 ? above : k;
    }
    return Math.max(0, above);
  }
  // Pixels from the top of what is scrolled.
  place(m) {
    const s = this.screen;
    if (m.e) return s.scroll.scrollTop + m.e.getBoundingClientRect().top - s.scroll.getBoundingClientRect().top;
    const r = m.l.starts.findLastIndex(n => n <= m.i), line = s.buffer().getLine(m.l.at - s.trimmed + r);
    let x = 0;
    for (let k = m.l.starts[r]; k < m.i && x < (line?.length ?? 0);) { const c = line.getCell(x); k += (c.getChars() || ' ').length; x += c.getWidth() || 1; }
    return s.above + s.head + (s.placeOf(m.l.at + r, x) - s.base) * s.ch;
  }

  go(by) {
    if (!this.field.value) return this.field.focus();
    if (!this.all.length) return;
    this.now = (this.now + by + this.all.length) % this.all.length;
    this.tell(); this.show();
  }
  // Scrolls only when it is not in view.
  show() {
    const s = this.screen, m = this.all[this.now], h = s.scroll.clientHeight;
    if (m) {
      const range = m.e && this.range(m), y = range ? s.scroll.scrollTop + range.getBoundingClientRect().top - s.scroll.getBoundingClientRect().top : this.place(m), top = s.scroll.scrollTop;
      // Not under the bar either.
      if (y < top + 44 && top > 0 || y > top + h - 2 * s.ch) { s.stick = false; s.scrollTo(Math.max(0, Math.round(y - h / 3))); s.stick = s.isHomeEnd && s.atEnd(); }
    }
    s.later();
  }

  // MARK: Lit

  // After every frame of the terminal: its rows may have been written anew.
  paint() {
    if (!this.isOpen) return;
    if (this.version !== this.screen.version) {
      clearTimeout(this.late);
      if (performance.now() - this.at > 250) this.run(); else this.late = setTimeout(() => { if (this.isOpen) { this.run(); this.paint(); } }, 260);
    }
    const s = this.screen, b = s.term && s.buffer(), out = [], found = new Map();
    let now = null;
    this.all.forEach((m, k) => {
      if (m.e) { const r = this.range(m); if (r) k === this.now ? now = [r] : out.push(r); return; }
      if (!found.has(m.l)) found.set(m.l, []);
      found.get(m.l).push(k);
    });
    if (found.size) {
      const lines = [...found.keys()], of = at => { const l = lines[lines.findLastIndex(l => l.at <= at)]; return l && at < l.at + l.starts.length ? l : null; };
      for (const row of s.rows.values()) {
        const l = of(row.at);
        if (!l) continue;
        const letters = this.letters(row), wide = s.columns, whole = o => Math.floor(o / wide);
        // What the terminal has from one cell to another of the same row; cells are counted from the row's group.
        const text = (o, a, z) => b.getLine(row.at - s.trimmed + whole(o))?.translateToString(false, a, z) ?? '';
        let n = 0;
        for (const [from, to] of row.spans) {
          const start = l.starts[row.at - l.at + whole(from)] + text(from, 0, from % wide).length;
          let size = 0;
          for (let o = from, next; o < to; o = next) { const row = whole(o) * wide; next = Math.min(to, row + wide); size += text(o, o - row, next - row).length; }
          for (const k of found.get(l)) {
            const i = this.all[k].i, p = Math.max(i, start), q = Math.min(i + this.length, start + size);
            const a = letters[n + p - start], z = letters[n + q - start - 1];
            if (p >= q || !a || !z) continue;
            const range = new Range();
            range.setStart(...a); range.setEnd(z[0], z[1] + 1);
            if (k === this.now) (now ??= []).push(range); else out.push(range);
          }
          n += size;
        }
      }
    }
    this.light(out, now);
  }
  // Each of the row's characters: its node, and its place in there.
  letters(row) {
    const out = [], w = document.createTreeWalker(row, NodeFilter.SHOW_TEXT);
    let skip = row.indent ?? 0;
    while (w.nextNode()) for (let i = 0; i < w.currentNode.data.length; i++) {
      if (w.currentNode.data[i] === '\uFE0E') continue;
      if (skip) { skip--; continue; }
      out.push([w.currentNode, i]);
    }
    return out;
  }
  // Of a place in what was said.
  range(m) {
    const w = document.createTreeWalker(m.e, NodeFilter.SHOW_TEXT), r = new Range();
    let n = 0, begun = false;
    while (w.nextNode()) {
      const size = w.currentNode.data.length;
      if (!begun && m.i < n + size) { r.setStart(w.currentNode, m.i - n); begun = true; }
      if (begun && m.i + this.length <= n + size) { r.setEnd(w.currentNode, m.i + this.length - n); return r; }
      n += size;
    }
    return null;
  }
  light(out, now) {
    for (const [h, r] of this.ranges) h.delete(r);
    this.ranges = [];
    const put = (name, l) => { const h = light(name); if (h) for (const r of l) { h.add(r); this.ranges.push([h, r]); } };
    put('hit', out); put('hit-now', now ?? []);
    const h = light('hit-now');
    if (h) h.priority = 1;
  }
}
