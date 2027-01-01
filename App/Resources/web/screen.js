// A terminal on the phone: xterm.js reads the bytes, this draws its lines as ordinary text.
// Scrolling and selecting are the browser's own (technical-design.md §21.2).
import { Terminal } from './lib/xterm-headless.js';
import { Unicode11Addon } from './lib/addon-unicode11.js';

// What JetBrains Mono has in one cell: Latin, Greek, Cyrillic, punctuation, lines and blocks.
// Anything else from another font gets its cells by force.
const plain = c => c < 0x530 || (c >= 0x2010 && c <= 0x2027) || (c >= 0x2500 && c <= 0x259F);
// One em wide in every Chinese font: a run of them needs one element.
const even = c => (c >= 0x3000 && c <= 0x30FF) || (c >= 0x3400 && c <= 0x9FFF) || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0xFF01 && c <= 0xFF60);
// iOS draws these as pictures unless told that they are text.
const picture = /^\p{Extended_Pictographic}$/u, always = /^\p{Emoji_Presentation}$/u;

const hex = n => '#' + (n & 0xFFFFFF).toString(16).padStart(6, '0');
const cube = [0, 95, 135, 175, 215, 255];

import { links, may, open as openable, disguise } from './links.js';
import { fold } from './fold.js';
import { shapes, draw } from './shapes.js';
import { isPlace, place, note, shrink, narrow, files, source } from './pictures.js';

export class Screen {
  // host: what of the page has this terminal's colours.
  constructor(scroll, sheet, host = document.documentElement) {
    this.scroll = scroll; this.sheet = sheet; this.host = host; sheet.screen = this;
    this.rows = new Map();
    this.term = null; this.version = 0;
    // Free left of the text; on a computer the times and the numbers stand there (§22.10).
    this.left = Screen.margin;
    this.columns = 80; this.lines = 24;
    // More than 0: lines longer than so many columns are folded here; the Mac's terminal keeps
    // its width (§21.4). groups: the terminal's lines as they are placed, each { at, rows, top,
    // size, pieces }: its first row, how many rows the terminal wrapped it into, where it is shown.
    this.wide = 0; this.groups = [];
    // tell(buffer): what of a full-screen program is not told above it already (§21.13), or null.
    // live: { from, past: the rows that went off its top, each with its line; head: how many rows
    // stay put above those; skipped: how many are told, of what comes next; flow(i): whether row
    // i goes on from the one above, though not for the terminal, true: with a blank between;
    // framed(i): part of a table, cut off here until it is told, and set for this screen;
    // told(row): where a row that was here is told now }.
    this.tell = null; this.live = null; this.skipped = 0;
    // The digit that a tap on a row of the program's stands for.
    this.answers = null;
    this.fontSize = 12; this.cw = 7.2; this.ch = 15;
    // above: what stands over the terminal's own lines (§21.13), in pixels; home: where the view
    // is by itself, the end unless a full-screen program has its cursor elsewhere. fromTop: one
    // without a cursor is looked at from its top. seeks: until when the cursor is kept in view.
    // low: the end was scrolled to, where that is not home. due: home is another place now, and
    // the view has not gone there yet. floor: the end, when it was last arrived at.
    this.colors = null; this.head = 0; this.above = 0; this.home = 0; this.stick = true; this.low = false; this.due = false; this.floor = 0; this.fromTop = false; this.seeks = 0;
    this.probe = document.createElement('span');
    this.probe.className = 'row'; this.probe.style.visibility = 'hidden';
    this.probe.textContent = 'M'.repeat(100);
    this.earlier = document.createElement('div');
    this.earlier.className = 'earlier';
    this.fingers = new Set(); this.scrolled = 0;
    scroll.addEventListener('touchstart', e => {
      if (e.touches.length === e.changedTouches.length) this.fingers.clear();
      const up = e => { for (const t of e.changedTouches) this.fingers.delete(t.identifier); this.rests(); };
      // Told to the row that was touched alone, when that has been scrolled away and is gone.
      for (const t of e.changedTouches) { this.fingers.add(t.identifier); t.target.addEventListener('touchend', up, { passive: true }); t.target.addEventListener('touchcancel', up, { passive: true }); }
    }, { passive: true });
    scroll.addEventListener('scroll', () => {
      // By the page itself; while something is written that is so for every row drawn.
      if (Math.abs(this.scroll.scrollTop - this.own) < 1) return;
      // Not a finger, when the view has just become lower: the keyboard has come.
      if (this.term && this.scroll.clientHeight !== this.tall) return this.later();
      this.scrolled = performance.now(); this.rests();
      // Not before there is anything to scroll: a browser puts back the place of the tab before.
      if (!this.term) return;
      // What is written meanwhile moves the end away from it, or from the spring back to it.
      if (this.atEnd()) { this.stick = true; this.low = !this.isHomeEnd; this.floor = this.scroll.scrollHeight - this.scroll.clientHeight; }
      else if (!this.isHomeEnd && !this.low || this.scroll.scrollTop < this.floor - this.ch) this.stick = false;
      this.catchUp();
      this.reach();
      this.later();
    }, { passive: true });
    sheet.addEventListener('copy', e => this.copy(e));
  }

  // Nobody scrolls, by hand or by the swing of it: only then may the place be changed (§21.13).
  // Against the very top there is no swing left to end.
  static rest = 150;
  get still() { return !this.fingers.size && (performance.now() - this.scrolled >= Screen.rest || this.scroll.scrollTop <= 0); }
  rests() {
    clearTimeout(this.resting);
    this.resting = setTimeout(() => {
      if (!this.still || !this.term) return;
      if (!this.stick && Math.abs(this.scroll.scrollTop - this.home) < this.ch) { this.stick = true; this.low = false; }
      this.catchUp();
      this.reach();
      this.later();
      this.onRest?.();
    }, Screen.rest + 10);
  }
  // Near the top of the lines that are here, with more of them on the Mac.
  reach() {
    if (this.stick || this.asked || !this.head || this.scroll.scrollTop > 12 * this.scroll.clientHeight) return;
    this.asked = true;
    this.onEarlier?.();
  }

  // Back to where the program is; sideways as well, where that is needed, until what was typed
  // has come back.
  follow() { this.stick = this.due = true; this.low = false; this.scrolled = 0; this.seeks = performance.now() + 1500; this.catchUp(); this.later(); }

  // Cells of a font size, in CSS pixels.
  measure(size) {
    this.sheet.style.fontSize = size + 'px';
    this.sheet.append(this.probe);
    const w = this.probe.getBoundingClientRect().width / 100;
    this.probe.remove();
    return { w, h: Screen.row(size) };
  }
  static high = 1.3;
  static row(size) { return Math.max(8, Math.floor(size * Screen.high)); }
  // What fits beside each other at a font size.
  columnsAt(size) { return Math.max(10, Math.floor((this.scroll.clientWidth - this.left - Screen.margin) / this.measure(size).w)); }
  static margin = 5;

  setSize(size) {
    const c = this.measure(size);
    this.fontSize = size; this.cw = c.w; this.ch = c.h;
    this.sheet.style.lineHeight = c.h + 'px';
    this.sheet.style.setProperty('--row', c.h + 'px');
    this.version++;
    this.later();
  }

  // Another size: what was at one point of the sheet is then at another of the page.
  zoom(size, sheetX, sheetY, x, y) {
    const column = (sheetX - this.left) / this.cw, row = (sheetY - this.head - 2) / this.ch, box = this.scroll.getBoundingClientRect();
    this.setSize(size);
    this.stick = false; this.seeks = 0;
    this.draw();
    this.scrollTo(this.sheet.offsetTop + this.head + 2 + row * this.ch - (y - box.top));
    this.scroll.scrollLeft = this.left + column * this.cw - (x - box.left);
    this.draw(); this.rests();
  }

  setColors(c) {
    // Said again with every change in the list of tabs.
    const all = JSON.stringify(c);
    if (all === this.said) return;
    this.colors = c; this.said = all;
    const s = this.host.style, light = [1, 3, 5].reduce((n, i, k) => n + parseInt(c.background.slice(i, i + 2), 16) * [.3, .59, .11][k], 0) > 128;
    s.setProperty('--bg', c.background);
    s.setProperty('--marked', c.selection);
    s.setProperty('--cursor', c.cursor);
    s.setProperty('--fore', c.text);
    s.setProperty('--code', c.ansi[12]);
    s.setProperty('--cyan', c.ansi[6]);
    // How strong the bands under the commands are (§4.9).
    s.setProperty('--band', light ? '6.5%' : '11.5%'); s.setProperty('--fails', light ? '13%' : '22%'); s.setProperty('--now', light ? '9%' : '12%');
    this.sheet.style.color = c.text;
    this.version++;
    this.later();
  }

  blank(cols, rows, scrollback) {
    const t = new Terminal({ cols, rows, scrollback, allowProposedApi: true });
    t.loadAddon(new Unicode11Addon());
    t.unicode.activeVersion = '11';
    // Decoded here: given the bytes, xterm loses “ 。 者 (every character whose second byte is
    // 0x80) when what comes in one piece ends just after that byte.
    const d = new TextDecoder('utf-8', { ignoreBOM: true });
    t.read = (data, then) => t.write(d.decode(data, { stream: true }), then);
    return t;
  }
  // A new picture: a new terminal, shown once it has read all of it. Not while somebody reads
  // further up: it waits, and goes on being written to, until they are back at the end. Unless
  // it is for earlier lines: the view then stays as far from the end as it was. A full-screen
  // program has nothing further up.
  // more: there is history before it, on the Mac. ready(term): it has been read.
  show(data, columns, lines, more, history, done, ready) {
    const t = this.blank(columns, lines, history + 3000);
    t.hidden = false;
    t.parser.registerCsiHandler({ prefix: '?', final: 'h' }, p => { if (p.includes(25)) t.hidden = false; return false; });
    t.parser.registerCsiHandler({ prefix: '?', final: 'l' }, p => { if (p.includes(25)) t.hidden = true; return false; });
    t.pictures = new Map();
    t.parser.registerOscHandler(7599, s => {
      const p = note(s);
      if (p) { t.pictures.delete(p.id); t.pictures.set(p.id, p); if (t.pictures.size > 500) t.pictures.delete(t.pictures.keys().next().value); }
      return true;
    });
    // Lines that fall off the top move all others up.
    t.cut = 0;
    t._core._bufferService.buffers.normal.lines.onTrim(n => { t.cut += n; });
    this.coming = t;
    t.read(data, () => {
      if (this.coming !== t) { t.dispose(); return; }
      t.size = [columns, lines]; t.more = more; t.isRead = true;
      ready?.(t);
      this.catchUp();
      done();
    });
  }
  catchUp() {
    const full = t => t?.buffer.active.type === 'alternate';
    if (this.coming?.isRead && (this.stick || !this.term || this.asked && this.still || full(this.coming) && full(this.term))) this.take();
  }
  take() {
    const t = this.coming, [columns, lines] = t.size;
    const fromEnd = this.scroll.scrollHeight - this.scroll.scrollTop, over = this.scroll.scrollTop < this.above;
    this.asked = false;
    this.term?.dispose();
    this.term = t; this.coming = null; this.live = null; this.columns = columns; this.lines = lines;
    this.groups = [];
    this.clearRows();
    this.version++;
    this.draw();
    if (!this.stick && !over) { this.scrollTo(this.scroll.scrollHeight - fromEnd); this.draw(); }
  }

  write(data, done) {
    const t = this.coming ?? this.term;
    if (!t) return done();
    t.read(data, () => {
      t.marks?.written();
      if (t === this.term) { this.version++; this.later(); }
      done();
    });
  }

  clear() {
    this.term?.dispose(); this.term = null; this.coming = null; this.stick = this.due = true; this.low = this.asked = false; this.groups = [];
    this.clearRows();
    this.sheet.style.height = '0';
    this.onPaint?.(0, 0);
  }
  clearRows() { for (const r of this.rows.values()) r.remove(); this.rows.clear(); }

  later() {
    if (this.frame) return;
    this.frame = requestAnimationFrame(() => { this.frame = 0; this.draw(); this.onDraw?.(); });
  }

  atEnd() { return this.scroll.scrollHeight - this.scroll.scrollTop - this.scroll.clientHeight < this.ch; }
  scrollTo(y) {
    this.scroll.scrollTop = y;
    this.own = this.scroll.scrollTop;
  }

  // Down to the last line with something on it, or the cursor.
  used(b) {
    let n = b.length;
    const cursor = b.baseY + b.cursorY + 1;
    while (n > cursor && !b.getLine(n - 1)?.translateToString(true)) n--;
    return n;
  }

  // MARK: Where each line goes

  // Whether something is told above the terminal's rows, and some of them are left out for it.
  get told() { return !!this.live && !this.live.plain; }
  // How many rows there were before the first of buffer().
  get trimmed() { return this.live ? this.live.from : this.term.cut; }
  // The terminal's lines; a full-screen program's with those before them that it has scrolled away.
  buffer() {
    const b = this.term.buffer.active, l = this.live;
    if (!l || b.type !== 'alternate') return b;
    const n = l.past.length, above = n - l.head;
    return { type: b.type, baseY: above, cursorX: b.cursorX, cursorY: b.cursorY, length: above + b.length, getNullCell: () => b.getNullCell(), getLine: i => i < n ? l.past[i]?.line : b.getLine(i - above) };
  }

  // The group a shown row belongs to; rows are counted from the first one ever placed.
  groupAt(d) {
    const g = this.groups;
    let a = 0, z = g.length - 1;
    while (a < z) { const m = (a + z + 1) >> 1; if (g[m].top <= d) a = m; else z = m - 1; }
    return a;
  }
  get base() { return this.groups[0]?.top ?? 0; }
  get count() { const l = this.groups[this.groups.length - 1]; return l ? l.top + l.size - this.base : 0; }
  // Where a cell of the terminal is shown. row: counted like groups' `at`.
  placeOf(row, x) {
    const g = this.groups;
    let a = 0, z = g.length - 1;
    while (a < z) { const m = (a + z + 1) >> 1; if (g[m].at <= row) a = m; else z = m - 1; }
    if (!g[a]) return 0;
    const o = (row - g[a].at) * this.columns + x;
    const p = g[a].pieces?.findLastIndex(p => p.spans.length && p.spans[0][0] <= o) ?? 0;
    return g[a].top + Math.max(0, p);
  }

  // Where the program's cursor is, shown or not.
  spot() {
    const b = this.term && this.buffer();
    if (!b || !this.groups.length) return null;
    const row = this.trimmed + b.baseY + b.cursorY, x = Math.min(b.cursorX, this.columns - 1), d = this.placeOf(row, x), g = this.groups[this.groupAt(d)], p = g.pieces?.[d - g.top];
    const o = (row - g.at) * this.columns + x, cells = p ? p.spans.reduce((n, [from, to]) => n + Math.max(0, Math.min(o, to) - from), p.indent) : x;
    return { x: this.left + cells * this.cw, y: this.above + this.head + (d - this.base) * this.ch + 2 };
  }
  // The terminal's cell at a point of the page; null: beside its text.
  cellAt(x, y) {
    if (!this.groups.length) return null;
    const r = this.sheet.getBoundingClientRect(), d = Math.floor((y - r.top - this.head - 2) / this.ch) + this.base, g = this.groups[this.groupAt(d)], spans = g.pieces?.[d - g.top]?.spans;
    if (d < g.top || d >= g.top + g.size) return null;
    let c = Math.floor((x - r.left - this.left) / this.cw) - (g.pieces?.[d - g.top]?.indent ?? 0), o = c;
    if (spans) { o = -1; for (const [from, to] of spans) { if (c >= 0 && c < to - from) { o = from + c; break; } c -= to - from; } }
    if (o < 0 || o >= g.rows * this.columns) return null;
    const row = g.at - this.trimmed + Math.floor(o / this.columns) - this.buffer().baseY;
    return row < 0 ? null : { row, column: o % this.columns };
  }
  get full() { return this.term?.buffer.active.type === 'alternate'; }
  page(way) { this.scroll.scrollBy(0, way * (this.scroll.clientHeight - 2 * this.ch)); }

  // Only lines on the terminal's screen change: those above keep their place.
  arrange(b, n) {
    if (this.arranged === this.version && this.groups.length) return;
    this.arranged = this.version;
    let g = this.groups;
    const abs = this.trimmed, low = abs + this.skipped, kind = b.type + this.told;
    if (this.kind !== kind || this.folded !== this.wide || g[0]?.at > low) g = [];
    this.kind = kind; this.folded = this.wide;
    let k = 0;
    while (k < g.length && g[k].at + g[k].rows <= low) k++;
    if (k) g = g.slice(k);
    while (g.length && g[g.length - 1].at + g[g.length - 1].rows > this.settled) g.pop();
    if (g.length && g[0].at < low) {
      const f = this.group(b, low - abs, g[0].at + g[0].rows - abs);
      f.top = g[0].top + g[0].size - f.size;
      g[0] = f;
    }
    const l = g[g.length - 1];
    let i = l ? l.at + l.rows - abs : this.skipped, top = l ? l.top + l.size : 0;
    while (i < n) { const x = this.group(b, i, n); x.top = top; top += x.size; i += x.rows; g.push(x); }
    this.groups = g;
    this.settled = abs + b.baseY;
  }
  // The line that begins in row i, with what the terminal wrapped of it.
  group(b, i, n) {
    const x = { at: i + this.trimmed, rows: 1, top: 0, size: 1, pieces: null }, wide = this.wide, columns = this.columns, flow = i => this.live?.flow(i);
    // As wide as here: the rows are the program's own.
    if (!wide || wide === columns || wide > columns && b.type === 'alternate' || this.live?.framed(i)) return x;
    while (x.rows < 40 && i + x.rows < n && (b.getLine(i + x.rows)?.isWrapped || flow(i + x.rows) !== undefined)) x.rows++;
    const cr = b.baseY + b.cursorY - i, cursor = !this.term.hidden && cr >= 0 && cr < x.rows ? cr * columns + Math.min(b.cursorX, columns - 1) : -1;
    if (x.rows === 1 && cursor < wide) {
      const s = b.getLine(i)?.translateToString(true).trimEnd() ?? '';
      if (s.length * 2 <= wide || s.length <= wide && /^[ -~]*$/.test(s)) return x;
    }
    const cells = [], cell = this.cell ??= b.getNullCell();
    for (let r = 0; r < x.rows; r++) {
      const line = b.getLine(i + r), first = cells.length;
      for (let c = 0; c < columns; c++) cells.push(line?.getCell(c, cell) && !cell.getWidth() ? '' : cell.getChars() || ' ');
      if (this.spare(b, i + r)) cells[cells.length - 1] = null;
      // Neither the indent nor what is free at the end is part of the line.
      if (r && flow(i + r) !== undefined) for (let c = first; cells[c] === ' '; c++) cells[c] = null;
      if (r + 1 < x.rows && flow(i + r + 1) !== undefined) for (let c = cells.length - 1; c > first && cells[c] === ' ' && !(flow(i + r + 1) && cells[c - 1] !== ' '); c--) cells[c] = null;
    }
    while (cells.length > cursor + 1 && cells[cells.length - 1] === ' ') cells.pop();
    x.by = shrink(cells, wide);
    if (x.by < 1) narrow(cells, x.by);
    if (cells.length > wide || x.rows > 1) { x.pieces = fold(cells, wide, cursor); x.size = x.pieces.length; }
    return x;
  }

  // Left free at the end of a row, because the wide character after it had no room there.
  spare(b, i) {
    const next = b.getLine(i + 1), cell = this.other ??= b.getNullCell();
    return !!next?.isWrapped && next.getCell(0, cell)?.getWidth() === 2 && !b.getLine(i)?.getCell(this.columns - 1, cell)?.getChars() && cell.getWidth() === 1;
  }

  draw() {
    const t = this.term;
    if (!t) return;
    const over = 24, full = this.full;
    // Scrolled up, the line at the top stays where it is, whatever happens above and below.
    let hold = null;
    if (!this.stick && this.groups.length) {
      const y = this.scroll.scrollTop - this.sheet.offsetTop - this.head, d = Math.max(0, Math.floor(y / this.placed)), g = this.groups[this.groupAt(d + this.base)];
      if (!full || y >= 0) hold = { row: g.at, offset: (g.pieces?.[d + this.base - g.top]?.spans[0]?.[0]) ?? 0, rest: y - d * this.placed };
    }
    const live = this.live = full ? this.tell?.(t.buffer.active) ?? null : null, b = this.buffer(), n = this.used(b), skip = Math.min(live?.skipped ?? 0, n);
    const sign = live ? [live.from, live.past.length, live.head, skip].join() : '';
    if (sign !== this.shown) { this.shown = sign; this.skipped = skip; this.version++; }
    if (this.kind !== b.type + this.told || this.arranged === this.version) hold = null;
    const above = this.above = this.sheet.offsetTop;
    this.arrange(b, n);
    this.placed = this.ch;
    this.head = t.more && b.type === 'normal' ? 40 : 0;
    const was = this.scroll.scrollTop;
    if (this.head) { if (!this.earlier.isConnected) this.sheet.append(this.earlier); } else this.earlier.remove();
    const base = this.base, count = this.count;
    this.sheet.style.height = this.head + count * this.ch + 4 + 'px';
    this.scroll.style.overflowX = this.wide ? 'hidden' : '';
    this.sheet.style.width = this.wide ? '100%' : this.columns * this.cw + this.left + Screen.margin + 'px';
    this.tall = this.scroll.clientHeight;
    // To the end; with a keyboard over a full-screen program, to where its cursor is. One that is
    // set by rows and columns and hides it is looked at from its top.
    const end = Math.max(0, this.scroll.scrollHeight - this.scroll.clientHeight), cursorTop = above + (this.placeOf(this.trimmed + b.baseY + b.cursorY, b.cursorX) - base - 2) * this.ch;
    let home = Math.max(0, b.type !== 'alternate' ? end : Math.min(end, !t.hidden ? cursorTop : this.fromTop && !above ? 0 : end));
    this.isHomeEnd = end - home < this.ch;
    if (this.isHomeEnd) this.low = false; else if (this.low) home = end;
    if (home !== this.home) { this.home = home; this.due = true; }
    this.floor = Math.min(this.floor, end);
    // Fewer lines than before: the browser has moved the view up to them, not a finger.
    if (this.scroll.scrollTop !== was) this.own = this.scroll.scrollTop;
    if (this.stick) {
      // Not under a finger, nor in the swing after it, nor while the page springs back from
      // beyond its end: a place set then ends that at once. What is off by less than a line
      // stays so until something is written: nobody asked for that little move.
      const off = Math.abs(this.scroll.scrollTop - home);
      if (this.still && off >= 1 && (this.due || off >= this.ch)) this.scrollTo(home);
      if (this.still) { this.due = false; this.floor = home; } else this.rests();
    } else if (hold) {
      const gone = hold.row < this.trimmed + skip, told = gone ? live?.told(hold.row + Math.floor(hold.offset / this.columns)) : null;
      const y = (told ?? above + this.head + (gone ? 0 : this.placeOf(hold.row, hold.offset) - base) * this.ch) + hold.rest;
      if (Math.abs(y - this.scroll.scrollTop) >= 1) this.scrollTo(Math.max(0, y));
    }
    if (!this.wide && !t.hidden && this.seeks > performance.now()) {
      const x = this.left + b.cursorX * this.cw, left = this.scroll.scrollLeft, room = this.scroll.clientWidth;
      if (x < left + 2 * this.cw || x > left + room - 4 * this.cw) this.scroll.scrollLeft = x - room / 2;
    }
    const top = this.scroll.scrollTop - above - this.head;
    const first = Math.max(0, Math.floor(top / this.ch) - over), last = Math.min(count, Math.ceil((top + this.scroll.clientHeight) / this.ch) + over);
    for (const [d, r] of this.rows) if (d - base < first || d - base >= last) { r.remove(); this.rows.delete(d); }
    // Lines under one another as in any text: iOS finds no way from one to the next in a selection
    // when each has a place of its own.
    this.sheet.style.paddingTop = this.head + first * this.ch + 2 + 'px';
    if (first >= last) return this.onPaint?.(0, 0);
    let k = this.groupAt(first + base);
    const cursor = t.hidden ? -1 : b.baseY + b.cursorY, z = this.groups[this.groupAt(last - 1 + base)];
    // Looked for a little beyond the rows drawn: a long address may begin above them.
    let found;
    const from = Math.max(0, this.groups[k].at - this.trimmed - 12);
    const linksOf = i => (found ??= this.linksIn(b, from, Math.min(n, z.at + z.rows - this.trimmed + 12)))[i - from] ?? [];
    let before = null;
    for (let i = first; i < last; i++) {
      const d = i + base;
      while (this.groups[k].top + this.groups[k].size <= d) k++;
      let r = this.rows.get(d);
      if (!r) {
        r = document.createElement('div');
        r.className = 'row';
        this.rows.set(d, r);
        // In their order: selecting goes by it.
        if (before) before.after(r); else this.sheet.prepend(r);
      }
      before = r;
      r.y = this.head + i * this.ch + 2;
      if (r.version === this.version) continue;
      const g = this.groups[k], y = g.at - this.trimmed - b.baseY, a = b.type === 'alternate' ? this.answers?.get(y) : undefined;
      r.version = this.version; r.answer = a;
      r.classList.toggle('choice', !!a); r.classList.toggle('begins', !!a && d === g.top && this.answers.get(y - 1) !== a);
      this.paint(r, b, g, d - g.top, cursor, linksOf);
    }
    // Those rows are there now.
    this.onPaint?.(first, last);
  }

  // A line that was folded or wrapped is copied as one line, without the indent it has here.
  copy(e) {
    const out = this.selected(true);
    if (!out) return;
    e.clipboardData.setData('text/plain', out);
    e.preventDefault();
  }
  // several: only where it is of more than one row, '' else.
  selected(several) {
    const s = getSelection();
    if (!s.rangeCount) return '';
    const all = s.getRangeAt(0), rows = [...this.sheet.querySelectorAll('.row')].filter(r => all.intersectsNode(r));
    if (rows.length < 2) return several ? '' : String(s);
    let out = '';
    rows.forEach((r, i) => {
      const part = document.createRange();
      part.selectNodeContents(r);
      if (r.contains(all.startContainer)) part.setStart(all.startContainer, all.startOffset);
      if (r.contains(all.endContainer)) part.setEnd(all.endContainer, all.endOffset);
      out += i && !r.goesOn ? '\n' + part : i ? String(part).slice(r.indent) : part;
    });
    return out.replaceAll('\uFE0E', '');
  }

  // For each row its web addresses, and the files it names.
  linksIn(b, from, to) {
    const rows = [];
    for (let i = from; i < to; i++) {
      const line = b.getLine(i), goesOn = i + 1 < to && !!b.getLine(i + 1)?.isWrapped;
      rows.push({ line, goesOn, text: line?.translateToString(!goesOn) ?? '' });
    }
    const named = rows.map(r => files(r.text)), all = may(rows.map(r => r.text).join(''));
    if (!all && !named.some(n => n.length)) return [];
    const cell = this.cell ??= b.getNullCell();
    for (const r of rows) {
      const length = r.text.length;
      r.text = ''; r.at = [];
      for (let x = 0; r.line && x < r.line.length && r.text.length < length; x++) {
        r.line.getCell(x, cell);
        const w = cell.getWidth(), s = cell.getChars() || ' ';
        if (!w) continue;
        r.text += s;
        for (let k = 0; k < s.length; k++) r.at.push([x, w]);
      }
    }
    const out = links(rows, this.columns);
    rows.forEach((r, i) => {
      for (const [a, z, k] of named[i]) {
        const from = r.at[a]?.[0], last = r.at[z - 1], to = last && last[0] + last[1];
        if (last && !out[i].some(l => l.from < to && l.to > from)) out[i].push({ from, to, url: k === 1 ? 'place:quiet' : 'place:' });
      }
    });
    return out;
  }
  // Claude Code draws a picture small, under a line that leads to its file.
  named(e) {
    let r = e.closest('.row');
    const part = r => [...r.querySelectorAll('.picture')].some(p => p.src === e.src);
    while (r.previousElementSibling && part(r.previousElementSibling)) r = r.previousElementSibling;
    for (let k = 0; k < 3 && (r = r.previousElementSibling); k++) {
      const a = [...r.querySelectorAll('a')].find(a => a.file?.link);
      if (a) return a;
    }
    return null;
  }
  // The text around a cell, for the Mac to find the file it means.
  around(row, x, link) {
    const b = this.buffer(), r = row - this.trimmed, first = Math.max(0, r - 3), rows = [];
    for (let i = first; i <= Math.min(b.length - 1, r + 3); i++) rows.push(b.getLine(i).translateToString(true).slice(0, 4000));
    return { rows, index: r - first, row: r - b.baseY, column: x, columns: this.columns, link };
  }
  // Where a link the program made itself leads (OSC 8); `place:` a file to be shown here.
  target(cell) {
    const id = cell.hasExtendedAttrs?.() ? cell.extended?.urlId : 0;
    if (!id) return '';
    const known = this.targets ??= new Map();
    const said = this.term._core?._oscLinkService?.getLinkData(id)?.uri ?? '';
    if (!known.has(said)) { if (known.size > 500) known.clear(); known.set(said, /^file:/i.test(said) ? 'place:' + said : openable(said)); }
    return known.get(said);
  }

  color(cell, fg) {
    if (fg ? cell.isFgRGB() : cell.isBgRGB()) return hex(fg ? cell.getFgColor() : cell.getBgColor());
    if (!(fg ? cell.isFgPalette() : cell.isBgPalette())) return '';
    const n = fg ? cell.getFgColor() : cell.getBgColor();
    if (n < 16) return this.colors.ansi[n];
    if (this.colors.others[n]) return this.colors.others[n];
    if (n < 232) { const c = n - 16; return hex(cube[Math.floor(c / 36)] << 16 | cube[Math.floor(c / 6) % 6] << 8 | cube[c % 6]); }
    const g = 8 + (n - 232) * 10;
    return hex(g << 16 | g << 8 | g);
  }

  // g, p: the line and which of its rows.
  paint(row, b, g, p, cursorRow, linksOf) {
    const start = g.at - this.trimmed, columns = this.columns, piece = g.pieces?.[p], end = !g.pieces || p === g.size - 1;
    row.at = g.at; row.spans = piece?.spans ?? [[0, columns]];
    const cursor = cursorRow >= start && cursorRow < start + g.rows ? (cursorRow - start) * columns + Math.min(b.cursorX, columns - 1) : -1;
    let spans = piece?.spans ?? [[0, this.wide ? Math.min(this.wide, columns) : columns]];
    if (piece && end && spans.length) {
      // What is coloured behind the text goes on to the edge.
      const [from, to] = spans[spans.length - 1], room = this.wide - piece.indent - spans.reduce((n, s) => n + s[1] - s[0], 0);
      spans = [...spans.slice(0, -1), [from, Math.min(to + Math.max(0, room), g.rows * columns)]];
    }
    row.goesOn = p > 0 || !!b.getLine(start)?.isWrapped; row.indent = piece?.indent ?? 0;
    // A blank at the end of a row counts when the line goes on.
    const whole = end && !b.getLine(start + g.rows)?.isWrapped;
    const runs = [], cell = this.cell ??= this.term.buffer.active.getNullCell();
    let run = null, f0 = -1, b0 = -1, a0 = -1, k0 = -1, l0 = '';
    if (row.indent) runs.push({ s: ' '.repeat(row.indent), kind: 0, a: 0, fg: '', bg: '' });
    let line = null, at = -1, found = [], shows = null, end0 = -1;
    for (const [from, to] of spans) for (let o = from; o < to; o++) {
      const x = o % columns, r = start + (o - x) / columns;
      if (r !== at) { at = r; line = b.getLine(r); found = linksOf(r); }
      if (!line?.getCell(x, cell)) continue;
      const w = cell.getWidth();
      if (w === 0 || x === columns - 1 && this.spare(b, r)) continue;
      let s = cell.getChars() || ' ';
      if (isPlace(s)) {
        // A piece of a picture for as many cells as go on from each other.
        // Its number is the colour; the Mac's copy may say it as one of the 256.
        let number = parseInt(this.color(cell, true).slice(1) || '0', 16);
        if (cell.isFgPalette() && !this.term.pictures.has(number)) number = cell.getFgColor();
        const q = shows = place(s, number, end0 === o ? shows : null);
        end0 = o + 1;
        if (run?.kind === 4 && run.q.id === q.id && run.q.row === q.row && run.q.column + run.n === q.column) { run.n++; continue; }
        const known = this.term.pictures.get(q.id);
        run = { s: `${known?.name} ${q.row} ${q.column}`, kind: 4, a: 0, fg: '', bg: '', q, n: 1, known };
        runs.push(run);
        k0 = 4;
        continue;
      }
      const c = s.codePointAt(0), one = s.length === (c > 0xFFFF ? 2 : 1);
      const drawn = one && shapes.get(c), kind = w === 2 ? (one && even(c) ? 1 : 2) : drawn ? 5 : one && plain(c) ? 0 : 3;
      if (kind === 3 && one && picture.test(s) && !always.test(s)) s += '\uFE0E';
      const f = cell.getFgColorMode() + cell.getFgColor(), g = cell.getBgColorMode() + cell.getBgColor();
      const a = (cell.isBold() ? 1 : 0) | (cell.isDim() ? 2 : 0) | (cell.isItalic() ? 4 : 0) | (cell.isUnderline() ? 8 : 0) | (cell.isInverse() ? 16 : 0)
        | (cell.isInvisible() ? 32 : 0) | (cell.isStrikethrough() ? 64 : 0) | (o === cursor ? 128 : 0);
      const own = this.target(cell), l = own || (found.length && found.find(l => x >= l.from && x < l.to)?.url) || '';
      if (run && (kind < 2 || drawn?.runs && drawn === run.drawn) && kind === k0 && f === f0 && g === b0 && a === a0 && l === l0) { run.s += s; continue; }
      run = { s, kind, drawn, a, l, own: !!own, at: l.startsWith('place:') ? [r + this.trimmed, x] : null, fg: this.color(cell, true), bg: this.color(cell, false) };
      runs.push(run);
      f0 = f; b0 = g; a0 = a; k0 = kind; l0 = l;
    }
    // Blank to the end.
    while (whole && runs.length) {
      const r = runs[runs.length - 1];
      if (r.bg || r.a & ~7 || r.kind) break;
      r.s = r.s.trimEnd();
      if (r.s) break;
      runs.pop();
    }
    const sign = runs.map(r => `${r.kind}${r.a},${r.fg},${r.bg},${r.l ?? ''},${r.s},${r.n ?? ''}`).join('\n') + (g.by ?? 1);
    if (row.sign === sign && row.size === this.fontSize && row.colors === this.colors) return;
    row.sign = sign; row.size = this.fontSize; row.colors = this.colors;
    const parts = [];
    let link = null, text = '';
    for (const r of runs) {
      if (!r.l) { link = null; parts.push(r.kind === 4 ? this.part(r, g.by ?? 1) : this.element(r)); continue; }
      if (link?.to !== r.l) {
        link = document.createElement('a');
        link.to = r.l;
        if (r.at) { link.role = 'link'; if (r.l === 'place:quiet') link.className = 'quiet'; link.file = { at: r.at, link: r.own ? r.l.slice(6) : undefined }; }
        else { link.href = r.l; link.target = '_blank'; link.rel = 'noopener noreferrer'; }
        text = '';
        parts.push(link);
      }
      link.append(this.element(r));
      text += r.s;
      // It says one site and leads to another: asked first.
      if (r.own && !r.at) link.said = disguise(text, r.l, r === runs[runs.length - 1]);
    }
    row.replaceChildren(...parts);
  }

  // One row of a picture, or of a part of it. Whole, and in the middle of its cells, as on the Mac.
  part(r, by) {
    const e = document.createElement('i'), p = r.known, cw = this.cw * by;
    e.className = 'picture';
    e.style.width = r.n * this.cw + 'px'; e.style.height = this.ch + 'px';
    if (!p) return e;
    const k = Math.min(p.columns * cw / p.width, p.rows * this.ch / p.height), w = p.width * k, h = p.height * k;
    source(p.name, s => { e.style.backgroundImage = `url(${s})`; e.src = s; });
    e.style.backgroundSize = `${w}px ${h}px`;
    e.style.backgroundPosition = `${(p.columns * cw - w) / 2 - r.q.column * cw}px ${(p.rows * this.ch - h) / 2 - r.q.row * this.ch}px`;
    return e;
  }

  element(r) {
    if (r.kind === 0 && !r.a && !r.fg && !r.bg) return document.createTextNode(r.s);
    const e = document.createElement(r.kind > 1 ? 'i' : 'span'), c = this.colors;
    e.textContent = r.s;
    let fg = r.fg || c.text, bg = r.bg;
    if (r.a & 16) [fg, bg] = [bg || c.background, fg];
    if (r.a & 2) fg = `color-mix(in srgb, ${fg} 58%, ${bg || c.background})`;
    if (r.a & 32) fg = 'transparent';
    if (r.a & 128) { fg = c.background; bg = c.cursor; }
    if (fg !== c.text) e.style.color = fg;
    if (bg) e.style.backgroundColor = bg;
    const names = (bg && r.kind < 2 ? 'filled' : '') + (r.a & 1 ? ' b' : '') + (r.a & 4 ? ' t' : '') + (r.a & 8 ? ' u' : '') + (r.a & 64 ? ' s' : '') + (r.a & 128 ? ' cursor' : '');
    if (names) e.className = names.trim();
    if (r.kind === 1) e.style.letterSpacing = 2 * this.cw - this.fontSize + 'px';
    if (r.kind > 1) { e.style.width = (r.kind === 2 ? 2 : r.drawn ? r.s.length : 1) * this.cw + 'px'; e.style.height = this.ch + 'px'; }
    if (r.drawn) draw(e, r.drawn);
    return e;
  }
}
