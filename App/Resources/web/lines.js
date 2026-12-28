// What stands beside the lines of a terminal on a computer (technical-design.md §22.10, after
// §4.9): when each was printed, its number, where commands were typed and how they went.
const seconds = () => Math.floor(Date.now() / 1000);
const read = line => line?.translateToString(true).trimEnd() ?? '';
const isBlank = line => !line?._line.getTrimmedLength();

// Of one terminal. Rows are counted from the first it ever had; `term.cut` of them are gone.
export class Marks {
  // Once a picture has been read. m: what the Mac knows of its rows, counted from the last one.
  constructor(term, m) {
    this.term = term;
    // texts: of the rows on the screen as they were last seen. full: those of a full-screen program.
    this.times = new Map(); this.texts = new Map(); this.full = [];
    // lost: commands whose line is not here yet.
    this.commands = new Map(); this.sorted = []; this.lost = []; this.waiting = 0;
    const end = this.end;
    this.first = this.from = term.cut; this.sums = [];
    for (const [back, n, time] of m.times ?? []) for (let i = 0; i < n; i++) this.times.set(end - back + i, time);
    this.last = m.last ? { row: end - m.last[0], number: m.last[1] } : { row: term.cut, number: 1 };
    const cleared = () => { this.cleared = true; return false; };
    term.parser.registerCsiHandler({ final: 'J' }, p => p[0] === 3 && cleared());
    term.parser.registerEscHandler({ final: 'c' }, cleared);
    this.look(true);
    this.tell(m);
  }
  get end() { return this.term.cut + this.term.buffer.normal.length; }
  get base() { return this.term.cut + this.term.buffer.normal.baseY; }
  line(r) { return this.term.buffer.normal.getLine(r - this.term.cut); }

  // Ten times a second is enough; not by frames, of which a window that is covered has none.
  written() { if (!this.timer) this.timer = setTimeout(() => this.look(), Math.max(0, 100 - (performance.now() - this.at))); }

  // What is another text than it was has been printed just now.
  look(first) {
    clearTimeout(this.timer); this.timer = 0; this.at = performance.now();
    const t = this.term, now = seconds();
    if (t._core._isDisposed) return;
    if (t.buffer.active.type === 'alternate') {
      this.full = Array.from({ length: t.rows }, (_, y) => {
        const text = read(t.buffer.active.getLine(y)), was = this.full[y];
        return was?.text === text ? was : { text, time: text && !first ? now : 0 };
      });
      if (!first) return this.onChange?.();
    } else this.full = [];
    if (this.cleared) { this.cleared = false; this.last = { row: t.cut, number: 1 }; }
    const base = this.base, end = this.end;
    for (let r = Math.max(this.from, t.cut); r < end; r++) {
      const line = this.line(r), was = this.texts.get(r);
      // It rushed by.
      if (r < base && was === undefined) { if (!first && !isBlank(line)) this.print(r, now); continue; }
      const text = read(line);
      if (r < base) this.texts.delete(r); else this.texts.set(r, text);
      if (first || text === was) continue;
      if (text) this.print(r, now); else this.times.delete(r);
    }
    this.from = base;
    this.joined(base - 1);
    if (this.times.size > 120000) for (const r of this.times.keys()) if (r < t.cut) this.times.delete(r);
    if (this.lost.length) { const l = this.lost; this.lost = []; l.forEach(c => c.until > this.at && this.put(c)); this.sort(); }
    this.onChange?.();
  }
  // Blank rows right above were printed with it.
  print(r, now) {
    this.times.set(r, now);
    for (let u = r - 1; u >= Math.max(this.term.cut, r - 50) && !this.times.has(u) && isBlank(this.line(u)); u--) this.times.set(u, now);
  }

  // Of the rows up to this one, how many only go on with the one above.
  joined(r) {
    const base = this.base, s = this.sums;
    for (let k = this.first + s.length; k < base; k++) s.push((s[s.length - 1] ?? 0) + (this.line(k)?.isWrapped ? 1 : 0));
    let n = s[Math.min(r - this.first, s.length - 1)] ?? 0;
    for (let k = Math.max(base, this.first); k <= r; k++) if (this.line(k)?.isWrapped) n++;
    return n;
  }
  number(r) { return this.last.number + r - this.last.row - this.joined(r) + this.joined(this.last.row); }

  // A line that rushed by, on the Mac too, is as old as the next one whose time is known.
  time(r) {
    if (this.times.has(r) || isBlank(this.line(r))) return this.times.get(r);
    let k = r + 1;
    const end = this.end;
    while (k < end && !this.times.has(k)) k++;
    const time = this.times.get(k);
    if (time) for (let u = r; u < k; u++) if (!isBlank(this.line(u))) this.times.set(u, time);
    return time;
  }

  // MARK: Commands

  tell(m) {
    const end = this.end;
    this.waiting = m.waiting ?? 0;
    for (const c of m.commands) this.put({ ...c, near: end - c.back, until: performance.now() + 5000 });
    this.sort();
    this.onChange?.();
  }
  sort() { this.sorted = [...this.commands.values()].sort((a, b) => a.row - b.row); }
  // The Mac may be ahead of what has been written here: the line tells which row it is.
  put(c) {
    const was = this.commands.get(c.id);
    let row = was && this.stands(c, was.row) ? was.row : null;
    if (row === null) {
      const taken = new Set();
      for (const o of this.commands.values()) if (o.id !== c.id) taken.add(o.row);
      const is = r => !taken.has(r) && this.stands(c, r);
      for (let d = 0; d < 400 && row === null; d++) row = is(c.near + d) ? c.near + d : is(c.near - d) ? c.near - d : null;
    }
    if (row === null) { this.commands.delete(c.id); this.lost.push(c); } else this.commands.set(c.id, { ...c, row });
  }
  // Cleared, or written over, it is no longer there.
  stands(c, r) {
    if (r < this.term.cut || r >= this.end) return false;
    const text = read(this.line(r));
    return !!text && !!c.text && (text.startsWith(c.text) || c.text.startsWith(text) && !!this.line(r + 1)?.isWrapped);
  }

  // Where the next command is typed.
  get current() {
    const b = this.term.buffer.normal, r = this.base + b.cursorY;
    return this.waiting && this.term.buffer.active.type === 'normal' && read(this.line(r)) ? r : -1;
  }

  // The commands that reach into rows a to z, each with the last row of what it printed.
  parts(a, z) {
    const out = [], all = this.sorted, end = this.end, prompt = this.current - this.waiting + 1;
    for (let i = Math.max(0, all.findLastIndex(c => c.row < a)); i < all.length && all[i].row < z; i++) {
      const c = all[i];
      if (!this.stands(c, c.row)) continue;
      const next = all.slice(i + 1, i + 20).find(n => this.stands(n, n.row));
      let to = next ? next.row - (next.above ?? 0) - 1 : prompt > c.row ? prompt - 1 : end - 1, lines = 1;
      while (to > c.row && to < z && isBlank(this.line(to))) to--;
      if (to < a) continue;
      while (this.line(c.row + lines)?.isWrapped) lines++;
      out.push({ ...c, lines, to: Math.max(to, c.row), failed: !!c.code && c.code !== 130 });
    }
    return out;
  }
}

const pad = n => String(n).padStart(2, '0');
const clock = s => { const d = new Date(s * 1000); return `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`; };

// Draws them, under the rows of a screen, and goes along with them. As contents of the style
// sheet: none of it is selected or copied.
export class Column {
  static width = 110;
  constructor(screen, words) {
    Object.assign(this, { screen, words, on: false });
    this.layer = document.createElement('div');
    this.layer.className = 'marks'; this.layer.ariaHidden = 'true';
    screen.sheet.append(this.layer);
    this.drawn = new Map();
  }

  put(key, name, y, h, data = {}) {
    this.seen.add(key);
    const sign = [name, y, h, data.time, data.number, data.note].join();
    let e = this.drawn.get(key);
    if (e?.sign === sign) return;
    if (!e) { e = document.createElement('div'); this.drawn.set(key, e); this.layer.append(e); }
    e.sign = sign; e.className = name;
    e.style.top = y + 'px'; e.style.height = h + 'px';
    for (const k of ['time', 'number', 'note']) if (data[k] == null || data[k] === '') delete e.dataset[k]; else e.dataset[k] = data[k];
  }

  // The rows drawn, from the first one on the page.
  draw(first, last) {
    const s = this.screen, t = s.term, m = t?.marks;
    this.seen = new Set();
    if (this.on && m && last > first) { if (s.full) this.program(m, first, last); else this.shell(m, first, last); }
    for (const [k, e] of this.drawn) if (!this.seen.has(k)) { e.remove(); this.drawn.delete(k); }
  }
  y(d) { const s = this.screen; return s.head + (d - s.base) * s.ch + 2; }
  // The first row in view says its time, whatever is above it.
  get top() { const s = this.screen; return Math.ceil((s.scroll.scrollTop - s.above - s.head - 2) / s.ch - .5) + s.base; }

  // A full-screen program has no numbers.
  program(m, first, last) {
    const s = this.screen, b = s.buffer(), top = this.top;
    let said = 0;
    for (let i = first; i < last; i++) {
      const d = i + s.base, g = s.groups[s.groupAt(d)], time = d === g.top ? m.full[g.at - s.trimmed - b.baseY]?.time : 0;
      if (!time || time === said && d !== top) continue;
      said = time;
      this.put('r' + d, 'label', this.y(d), s.ch, { time: clock(time) });
    }
  }

  shell(m, first, last) {
    const s = this.screen, cols = s.columns, a = s.groups[s.groupAt(first + s.base)], z = s.groups[s.groupAt(last - 1 + s.base)], from = a.at, to = z.at + z.rows;
    // The first and the last of the page's rows that show one of the terminal's.
    const head = r => s.placeOf(r, 0), foot = r => s.placeOf(r, cols - 1), low = last + s.base;
    const parts = m.parts(from, to), typed = new Map(parts.map(p => [p.row, p])), current = m.current, W = this.words();
    if (current >= from && current < to) this.put('now', 'now', this.y(head(current)), (foot(current) - head(current) + 1) * s.ch);
    for (const p of parts) {
      const name = p.failed ? ' failed' : '', above = p.row < from, open = p.to >= to, end = foot(p.row + p.lines - 1);
      if (!above) {
        const text = m.line(p.row)._line.getTrimmedLength() * s.cw, note = this.note(p, W), wide = [...note].reduce((n, c) => n + (c > '\u2E80' ? 11 : 6.6), 0);
        const room = s.scroll.clientWidth - s.left - text - 16 - wide - 14 > 0 && p.lines === 1;
        // A hair less than the rows: commands that print nothing stay apart.
        this.put('b' + p.id, 'band' + name, this.y(head(p.row)), (end - head(p.row) + 1) * s.ch - 1, { note: room ? note : '' });
      }
      const y = above ? this.y(first + s.base) : this.y(end + 1), bottom = open ? this.y(low) : this.y(foot(p.to)) + Math.round(s.ch / 2);
      if (above || open || p.to >= p.row + p.lines) this.put('h' + p.id, 'hook' + name + (open ? ' open' : ''), y, bottom - y);
    }
    const top = this.top;
    let said = 0, n = null;
    for (let r = from; r < to; r++) {
      if (m.line(r)?.isWrapped) continue;
      n = n === null ? m.number(r) : n + 1;
      const time = m.time(r), d = head(r), p = typed.get(r);
      if (!time) continue;
      const shown = time !== said || !!p || r === current || d === top;
      said = time;
      this.put('r' + d, 'label' + (r === current ? ' typing' : p?.failed ? ' failed' : ''), this.y(d), s.ch, { time: shown ? clock(time) : '', number: n > 0 ? n : '' });
    }
  }

  // How it went, as on the Mac.
  note(p, W) {
    const n = p.secs ?? 0, long = n < .001 ? '' : n < 1 ? Math.round(n * 1000) + ' ms' : n < 60 ? n.toFixed(1) + ' s' : W.minutes(Math.floor(n / 60), pad(Math.floor(n) % 60));
    return p.failed ? W.exit(p.code) + (long ? ' · ' + long : '') : long;
  }
}
