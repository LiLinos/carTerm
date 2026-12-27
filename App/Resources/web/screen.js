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

import { links, open as openable, disguise } from './links.js';

export class Screen {
  // full: as high as the terminal is without a keyboard.
  constructor(scroll, sheet, full) {
    this.scroll = scroll; this.sheet = sheet; this.full = full; sheet.screen = this;
    this.rows = new Map();
    this.term = null; this.version = 0; this.trimmed = 0;
    this.columns = 80; this.lines = 24;
    this.fontSize = 12; this.cw = 7.2; this.ch = 15;
    this.colors = null; this.head = 0; this.stick = true;
    this.probe = document.createElement('span');
    this.probe.className = 'row'; this.probe.style.visibility = 'hidden';
    this.probe.textContent = 'M'.repeat(100);
    this.earlier = document.createElement('button');
    this.earlier.className = 'earlier';
    this.earlier.onclick = () => this.onEarlier?.();
    scroll.addEventListener('scroll', () => {
      if (this.settling) return;
      // Not a finger, when the view has just become lower: the keyboard has come.
      if (this.scroll.clientHeight === this.tall) this.stick = this.atEnd();
      this.later();
    }, { passive: true });
    this.pulled();
  }

  // A full-screen program has no lines above: pulling at it turns the wheel for it, once there is
  // nothing more to see here.
  pulled() {
    const s = this.scroll;
    let at = null, rest = 0;
    const by = d => {
      const room = d > 0 ? s.scrollTop > 0 : s.scrollHeight - s.scrollTop - s.clientHeight > 1;
      if (this.term?.buffer.active.type !== 'alternate' || room) { rest = 0; return; }
      rest += d;
      const n = Math.trunc(rest / this.ch);
      if (n) { rest -= n * this.ch; this.onWheel?.(n); }
    };
    s.addEventListener('touchstart', e => { at = e.touches.length === 1 ? e.touches[0].clientY : null; rest = 0; }, { passive: true });
    s.addEventListener('touchmove', e => { if (at === null) return; const y = e.touches[0].clientY; by(y - at); at = y; }, { passive: true });
    s.addEventListener('wheel', e => by(-e.deltaY), { passive: true });
  }

  // Back to where the program is.
  follow() { this.stick = true; this.later(); }

  // Cells of a font size, in CSS pixels.
  measure(size) {
    this.sheet.style.fontSize = size + 'px';
    this.sheet.append(this.probe);
    const w = this.probe.getBoundingClientRect().width / 100;
    this.probe.remove();
    return { w, h: Math.max(8, Math.floor(size * 1.3)) };
  }
  // What fits at a font size.
  grid(size) {
    const c = this.measure(size);
    return {
      cols: Math.floor((this.scroll.clientWidth - 2 * Screen.margin) / c.w),
      // Without what the keyboard covers: that comes and goes, and the program would have to draw
      // everything twice each time (§21.9).
      rows: Math.floor((this.full.clientHeight - 4) / c.h),
    };
  }
  static margin = 5;

  setSize(size) {
    const c = this.measure(size);
    this.fontSize = size; this.cw = c.w; this.ch = c.h;
    this.sheet.style.lineHeight = c.h + 'px';
    this.version++;
    this.later();
  }

  setColors(c) {
    this.colors = c;
    const s = document.documentElement.style;
    s.setProperty('--bg', c.background);
    s.setProperty('--marked', c.selection);
    this.sheet.style.color = c.text;
    this.version++;
    this.later();
  }

  // A new picture: a new terminal, shown once it has read all of it. The view stays as far from
  // the end as it was.
  show(data, columns, lines, history, done) {
    const t = new Terminal({ cols: columns, rows: lines, scrollback: history + 3000, allowProposedApi: true });
    t.loadAddon(new Unicode11Addon());
    t.unicode.activeVersion = '11';
    t.hidden = false;
    t.parser.registerCsiHandler({ prefix: '?', final: 'h' }, p => { if (p.includes(25)) t.hidden = false; return false; });
    t.parser.registerCsiHandler({ prefix: '?', final: 'l' }, p => { if (p.includes(25)) t.hidden = true; return false; });
    this.coming = t;
    t.write(data, () => {
      if (this.coming !== t) { t.dispose(); return; }
      const fromEnd = this.scroll.scrollHeight - this.scroll.scrollTop;
      this.term?.dispose();
      this.term = t; this.coming = null; this.trimmed = 0; this.columns = columns; this.lines = lines;
      this.clearRows();
      this.version++;
      this.draw();
      if (!this.stick) { this.scrollTo(this.scroll.scrollHeight - fromEnd); this.draw(); }
      done();
    });
  }

  write(data, done) {
    const t = this.coming ?? this.term;
    if (!t) return done();
    // Lines that fall off the top move all others up.
    const b = t.buffer.active, full = b.type === 'normal' && b.length >= t.options.scrollback + t.rows;
    const m = full ? t.registerMarker(0) : null, at = m?.line;
    t.write(data, () => {
      if (m) {
        const gone = m.line >= 0 ? at - m.line : b.length;
        m.dispose();
        if (gone > 0 && t === this.term) {
          this.trimmed += gone;
          if (!this.stick) this.scrollTo(this.scroll.scrollTop - gone * this.ch);
        }
      }
      if (t === this.term) { this.version++; this.later(); }
      done();
    });
  }

  clear() {
    this.term?.dispose(); this.term = null; this.coming = null; this.stick = true;
    this.clearRows();
    this.sheet.style.height = '0';
  }
  clearRows() { for (const r of this.rows.values()) r.remove(); this.rows.clear(); }

  later() {
    if (this.frame) return;
    this.frame = requestAnimationFrame(() => { this.frame = 0; this.draw(); });
  }

  atEnd() { return this.scroll.scrollHeight - this.scroll.scrollTop - this.scroll.clientHeight < this.ch; }
  scrollTo(y) {
    this.settling = true;
    this.scroll.scrollTop = y;
    requestAnimationFrame(() => { this.settling = false; });
  }

  // Down to the last line with something on it, or the cursor.
  used(b) {
    let n = b.length;
    const cursor = b.baseY + b.cursorY + 1;
    while (n > cursor && !b.getLine(n - 1)?.translateToString(true)) n--;
    return n;
  }

  draw() {
    const t = this.term;
    if (!t) return;
    const b = t.buffer.active, n = this.used(b), over = 24;
    this.head = this.more && b.type === 'normal' ? 40 : 0;
    if (this.head) { if (!this.earlier.isConnected) this.sheet.append(this.earlier); } else this.earlier.remove();
    this.sheet.style.height = this.head + n * this.ch + 4 + 'px';
    this.sheet.style.width = this.columns * this.cw + 2 * Screen.margin + 'px';
    this.tall = this.scroll.clientHeight;
    if (this.stick) {
      // To the end; with a keyboard over a full-screen program, to where its cursor is.
      const end = this.scroll.scrollHeight - this.scroll.clientHeight, cursorTop = b.cursorY * this.ch - 2 * this.ch;
      const y = Math.max(0, b.type === 'alternate' && !t.hidden ? Math.min(end, cursorTop) : end);
      if (Math.abs(this.scroll.scrollTop - y) >= 1) this.scrollTo(y);
    }
    const top = this.scroll.scrollTop - this.head;
    const first = Math.max(0, Math.floor(top / this.ch) - over), last = Math.min(n, Math.ceil((top + this.scroll.clientHeight) / this.ch) + over);
    for (const [k, r] of this.rows) if (k - this.trimmed < first || k - this.trimmed >= last) { r.remove(); this.rows.delete(k); }
    const cursor = t.hidden ? -1 : b.baseY + b.cursorY;
    // Looked for a little beyond the rows drawn: a long address may begin above them.
    let found;
    const from = Math.max(0, first - 12);
    const linksOf = i => (found ??= this.addresses(b, from, Math.min(n, last + 12)))[i - from];
    for (let i = first; i < last; i++) {
      const k = i + this.trimmed;
      let r = this.rows.get(k);
      if (!r) {
        r = document.createElement('div');
        r.className = 'row';
        this.rows.set(k, r);
        this.sheet.append(r);
      }
      const y = this.head + i * this.ch + 2;
      if (r.y !== y) { r.y = y; r.style.transform = `translate(${Screen.margin}px,${y}px)`; }
      if (r.version !== this.version) { r.version = this.version; this.paint(r, b.getLine(i), i === cursor ? b.cursorX : -1, linksOf(i)); }
    }
  }

  // For each row its web addresses.
  addresses(b, from, to) {
    const rows = [];
    for (let i = from; i < to; i++) {
      const line = b.getLine(i), goesOn = i + 1 < to && !!b.getLine(i + 1)?.isWrapped;
      rows.push({ line, goesOn, text: line?.translateToString(!goesOn) ?? '' });
    }
    if (!rows.map(r => r.text).join('').includes('://')) return [];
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
    return links(rows, this.columns);
  }
  // Where a link the program made itself leads (OSC 8).
  target(cell) {
    const id = cell.hasExtendedAttrs?.() ? cell.extended?.urlId : 0;
    if (!id) return '';
    const known = this.targets ??= new Map();
    const said = this.term._core?._oscLinkService?.getLinkData(id)?.uri ?? '';
    if (!known.has(said)) { if (known.size > 500) known.clear(); known.set(said, openable(said)); }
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

  paint(row, line, cursor, found = []) {
    const runs = [], cell = this.cell ??= this.term.buffer.active.getNullCell();
    let run = null, f0 = -1, b0 = -1, a0 = -1, k0 = -1, l0 = '';
    for (let x = 0; line && x < line.length; x++) {
      line.getCell(x, cell);
      const w = cell.getWidth();
      if (w === 0) continue;
      let s = cell.getChars() || ' ';
      const c = s.codePointAt(0), one = s.length === (c > 0xFFFF ? 2 : 1);
      const kind = w === 2 ? (one && even(c) ? 1 : 2) : one && plain(c) ? 0 : 3;
      if (kind === 3 && one && picture.test(s) && !always.test(s)) s += '\uFE0E';
      const f = cell.getFgColorMode() + cell.getFgColor(), g = cell.getBgColorMode() + cell.getBgColor();
      const a = (cell.isBold() ? 1 : 0) | (cell.isDim() ? 2 : 0) | (cell.isItalic() ? 4 : 0) | (cell.isUnderline() ? 8 : 0) | (cell.isInverse() ? 16 : 0)
        | (cell.isInvisible() ? 32 : 0) | (cell.isStrikethrough() ? 64 : 0) | (x === cursor ? 128 : 0);
      const own = this.target(cell), l = own || (found.length && found.find(l => x >= l.from && x < l.to)?.url) || '';
      if (run && kind < 2 && kind === k0 && f === f0 && g === b0 && a === a0 && l === l0) { run.s += s; continue; }
      run = { s, kind, a, l, own: !!own, fg: this.color(cell, true), bg: this.color(cell, false) };
      runs.push(run);
      f0 = f; b0 = g; a0 = a; k0 = kind; l0 = l;
    }
    if (cursor >= 0 && (!line || cursor >= line.length)) runs.push({ s: ' ', kind: 0, a: 128, fg: '', bg: '' });
    // Blank to the end.
    while (runs.length) {
      const r = runs[runs.length - 1];
      if (r.bg || r.a & ~7 || r.kind) break;
      r.s = r.s.trimEnd();
      if (r.s) break;
      runs.pop();
    }
    const sign = runs.map(r => `${r.kind}${r.a},${r.fg},${r.bg},${r.l ?? ''},${r.s}`).join('\n');
    if (row.sign === sign && row.size === this.fontSize && row.colors === this.colors) return;
    row.sign = sign; row.size = this.fontSize; row.colors = this.colors;
    const parts = [];
    let link = null, text = '';
    for (const r of runs) {
      if (!r.l) { link = null; parts.push(this.element(r)); continue; }
      if (link?.to !== r.l) {
        link = document.createElement('a');
        link.to = link.href = r.l; link.target = '_blank'; link.rel = 'noopener noreferrer';
        text = '';
        parts.push(link);
      }
      link.append(this.element(r));
      text += r.s;
      // It says one site and leads to another: asked first.
      if (r.own) link.said = disguise(text, r.l, r === runs[runs.length - 1]);
    }
    row.replaceChildren(...parts);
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
    const names = (r.a & 1 ? ' b' : '') + (r.a & 4 ? ' t' : '') + (r.a & 8 ? ' u' : '') + (r.a & 64 ? ' s' : '');
    if (names) e.className = names.trim();
    if (r.kind === 1) e.style.letterSpacing = 2 * this.cw - this.fontSize + 'px';
    if (r.kind > 1) { e.style.width = (r.kind === 2 ? 2 : 1) * this.cw + 'px'; e.style.height = this.ch + 'px'; }
    return e;
  }
}
