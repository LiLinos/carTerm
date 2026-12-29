// A text with the numbers of its lines, to be looked at or changed (technical-design.md §22.11).
// Changed, it is a plain text field right over the lines, which are laid out the same and show
// their numbers: what a browser does with a text field stays (input methods, undo, selection).
const BLOCK = 200, MANY = 3000;
const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };
const tall = s => { let n = 0; for (let i = 0; i < s.length; i++) n += s.charCodeAt(i) > 0x2E7F ? 2 : 1; return n; };
// Some versions of iOS keep 3 px free inside a text field, whatever its padding.
let inset = null;
function isInset() {
  const e = el('div'), a = el('textarea'), t = el('span', '', 'mmmm');
  e.style.cssText = 'position:absolute;visibility:hidden;font:20px/20px monospace;white-space:pre'; e.append(t, a); document.body.append(e);
  a.style.cssText = `box-sizing:content-box;font:inherit;height:0;width:${t.getBoundingClientRect().width + 2}px;padding:0;border:0;margin:0;resize:none;overflow:hidden;white-space:pre-wrap;overflow-wrap:anywhere;-webkit-appearance:none`;
  a.value = 'mmmm';
  const is = a.scrollHeight > 30;
  e.remove();
  return is;
}

export class Text {
  // changed(): something was typed. more(way): 'up' or 'down', close to an end that is not the file's.
  constructor({ changed, more }) {
    Object.assign(this, { changed, more });
    this.area = el('textarea');
    Object.assign(this.area, { spellcheck: false, autocapitalize: 'off', autocomplete: 'off', hidden: true, rows: 1 });
    this.area.setAttribute('autocorrect', 'off');
    if (inset ??= isInset()) this.area.classList.add('inset');
    this.sheet = el('div', 'written', this.area);
    this.el = el('div', 'text', this.sheet);
    this.lines = ['']; this.blocks = []; this.first = 1; this.value = '';
    this.area.addEventListener('input', () => this.typed());
    this.area.addEventListener('keydown', e => this.key(e));
    // The keyboard comes up where the cursor was put.
    let high = 0;
    new ResizeObserver(() => { const h = this.el.clientHeight; if (h < high && document.activeElement === this.area) this.reveal(); high = h; }).observe(this.el);
    let waits = 0;
    this.el.addEventListener('scroll', () => { waits ||= requestAnimationFrame(() => { waits = 0; this.near(); }); }, { passive: true });
  }

  // MARK: What is shown

  // first: the number of its first line; null: not known.
  set(text, first = 1) {
    this.value = text; this.lines = text.split('\n'); this.first = first;
    this.blocks.forEach(b => b.e.remove());
    this.blocks = this.cut(this.lines);
    this.sheet.prepend(...this.blocks.map(b => b.e));
    this.count();
    if (this.editing) this.area.value = text;
  }
  // The same text, a little different: what is on the screen stays where it is.
  turn(text) {
    const top = this.top(), y = top && top.getBoundingClientRect().top, a = this.area, at = [a.selectionStart, a.selectionEnd];
    this.follow(text);
    if (this.editing) { a.value = text; a.setSelectionRange(...at); }
    if (top?.isConnected) this.el.scrollTop += top.getBoundingClientRect().top - y;
  }
  // More of a large file, after or before what is there.
  append(text) {
    const l = text.split('\n');
    // It ended with a line end: the line after that begins here.
    this.splice(this.lines.length - 1, 1, [this.lines.at(-1) + l[0], ...l.slice(1)]);
    this.value += text;
  }
  prepend(text, first) {
    const l = text.split('\n'), top = this.top(), y = top?.getBoundingClientRect().top, n = l.length - 1;
    if (!l.at(-1)) l.pop();
    const b = this.cut(l);
    this.lines.unshift(...l); this.blocks.unshift(...b);
    this.sheet.prepend(...b.map(b => b.e));
    this.value = text + this.value;
    this.first = first ?? (this.first === null ? null : this.first - n);
    this.count();
    if (top) this.el.scrollTop += top.getBoundingClientRect().top - y;
  }

  cut(lines) {
    const out = [];
    for (let i = 0; i < lines.length; i += BLOCK) {
      const l = lines.slice(i, i + BLOCK);
      out.push(this.part(l.map(s => this.line(s))));
    }
    return out;
  }
  part(lines) { const e = el('div', 'part', ...lines); e.inert = !!this.editing; return { e, n: lines.length }; }
  line(s) {
    const e = el('div', 'ln');
    if (s) e.textContent = s; else e.append(el('br'));
    // Folded, it goes on a little further in than it begins.
    const lead = /^[ \t]*/.exec(s)[0];
    if (lead) e.style.setProperty('--in', Math.min(20, [...lead].reduce((n, c) => n + (c === '\t' ? 4 : 1), 0)) + 'ch');
    return e;
  }
  // The numbers of the blocks, and how wide they are.
  count() {
    let at = this.first ?? 1;
    for (const b of this.blocks) { if (b.at !== at) { b.at = at; b.e.style.setProperty('--from', at - 1); } at += b.n; }
    this.sheet.classList.toggle('blind', this.first === null);
    this.sheet.style.setProperty('--digits', Math.max(2, String(at - 1).length));
    this.many();
  }
  // Of a long text only what is seen is laid out; of the rest its height is guessed.
  many() {
    const on = !this.editing && this.lines.length > MANY;
    if (on || this.lazy) {
      const across = Math.max(10, this.columns());
      let i = 0;
      for (const b of this.blocks) {
        let rows = 0;
        for (const s of this.lines.slice(i, i + b.n)) rows += Math.max(1, Math.ceil(tall(s) / across));
        i += b.n;
        b.e.style.containIntrinsicBlockSize = on ? `auto calc(${rows} * var(--lh))` : '';
      }
    }
    this.lazy = on;
    this.sheet.classList.toggle('lazy', on);
  }
  columns() { const c = document.createElement('canvas').getContext('2d'); c.font = getComputedStyle(this.sheet).font; return Math.floor((this.el.clientWidth - 48) / (c.measureText('0').width || 8)); }

  // MARK: One line

  // i: from 0. The block it is in, and where there.
  find(i) { let k = 0; while (k < this.blocks.length - 1 && i >= this.blocks[k].n) i -= this.blocks[k++].n; return [k, i]; }
  at(i) { const [k, n] = this.find(i); return this.blocks[k]?.e.children[n]; }
  // The first that is seen.
  top() {
    const y = this.el.getBoundingClientRect().top + 1;
    const b = this.blocks.find(b => b.e.getBoundingClientRect().bottom > y);
    return b && [...b.e.children].find(l => l.getBoundingClientRect().bottom > y);
  }
  topLine() { const e = this.top(); if (!e) return 0; let n = 0; for (const b of this.blocks) { if (b.e === e.parentNode) return n + [...b.e.children].indexOf(e); n += b.n; } return 0; }
  // number: as the file counts. mark: it is what was looked for. off: how much of it is above the edge.
  go(number, mark, off = 0) {
    const e = this.at(Math.max(0, Math.min(this.lines.length - 1, number - (this.first ?? 1))));
    if (!e) return;
    this.sheet.querySelector('.at')?.classList.remove('at');
    if (mark) { e.classList.add('at'); if (this.editing) this.cursor(number - (this.first ?? 1)); }
    // Once more when what was guessed on the way is laid out.
    const put = () => { this.el.scrollTop += e.getBoundingClientRect().top - this.el.getBoundingClientRect().top + (mark ? this.el.clientHeight * -.33 : off); };
    put(); requestAnimationFrame(put);
  }
  cursor(i) { const at = this.lines.slice(0, Math.max(0, i)).reduce((n, l) => n + l.length + 1, 0); this.area.setSelectionRange(at, at); }
  end() { const put = () => { this.el.scrollTop = this.el.scrollHeight; }; put(); requestAnimationFrame(put); }
  get isAtEnd() { return this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 40; }
  near() {
    const { scrollTop: y, clientHeight: h, scrollHeight: all } = this.el;
    if (y < 2 * h) this.more('up');
    if (all - y - h < 2 * h) this.more('down');
  }

  // MARK: Changing it

  edit(on) {
    if (on === !!this.editing) return;
    const line = this.topLine(), off = this.el.getBoundingClientRect().top - (this.top()?.getBoundingClientRect().top ?? 0);
    this.editing = on;
    this.sheet.classList.toggle('edits', on);
    this.area.hidden = !on;
    // The lines under the text field are not found by a search in the page, nor read out.
    this.blocks.forEach(b => { b.e.inert = on; });
    if (on) {
      this.area.value = this.value;
      this.cursor(line);
    } else this.area.blur();
    this.many();
    this.go(line + (this.first ?? 1), false, off);
  }
  typed() { this.follow(this.area.value); this.changed(); this.reveal(); }
  // Only the lines that are others are made anew.
  follow(now) {
    const old = this.value, most = Math.min(now.length, old.length);
    let a = 0, z = 0;
    while (a < most && now.charCodeAt(a) === old.charCodeAt(a)) a++;
    if (a === most && now.length === old.length) return;
    while (z < most - a && now.charCodeAt(now.length - 1 - z) === old.charCodeAt(old.length - 1 - z)) z++;
    // The lines of the old text that `a` and `z` are in.
    let i = 0, from = 0;
    while (from + this.lines[i].length < a) from += this.lines[i++].length + 1;
    let j = i, to = from + this.lines[j].length;
    while (to < old.length - z) to += this.lines[++j].length + 1;
    this.value = now;
    this.splice(i, j - i + 1, now.slice(from, now.length - (old.length - to)).split('\n'));
  }
  splice(i, gone, lines) {
    this.lines.splice(i, gone, ...lines);
    let [k, at] = this.find(i);
    const b = this.blocks[k];
    for (let left = gone, n = k, p = at; left > 0; n++, p = 0) {
      const x = this.blocks[n];
      while (left > 0 && p < x.n) { x.e.children[p].remove(); x.n--; left--; }
    }
    const before = b.e.children[at] ?? null;
    for (const s of lines) b.e.insertBefore(this.line(s), before);
    b.n += lines.length;
    // Grown out of all proportion.
    if (b.n > 4 * BLOCK) {
      const all = [...b.e.children], more = [];
      for (let n = BLOCK; n < all.length; n += BLOCK) more.push(this.part(all.slice(n, n + BLOCK)));
      b.n = BLOCK;
      b.e.after(...more.map(m => m.e));
      this.blocks.splice(k + 1, 0, ...more);
    }
    this.blocks = this.blocks.filter(b => b.n || (b.e.remove(), false));
    this.count();
  }

  // As if typed: it can be undone.
  put(s) {
    this.area.focus({ preventScroll: true });
    if (!document.execCommand(s ? 'insertText' : 'delete', false, s)) { this.area.setRangeText(s, this.area.selectionStart, this.area.selectionEnd, 'end'); this.typed(); }
    this.reveal();
  }
  undo(again) { this.area.focus({ preventScroll: true }); document.execCommand(again ? 'redo' : 'undo'); this.reveal(); }
  // The line that a place in the text is in: which one, where it begins, what it is.
  lineOf(p) { let i = 0, from = 0; while (from + this.lines[i].length < p) from += this.lines[i++].length + 1; return [i, from, this.lines[i]]; }
  // What this file is indented by.
  get unit() {
    let least = 9;
    for (const s of this.lines.slice(0, 2000)) { if (s[0] === '\t') return '\t'; const n = /^ */.exec(s)[0].length; if (n > 1 && n < least) least = n; }
    return ' '.repeat(least > 8 ? 4 : least);
  }
  indent(out) {
    const a = this.area, { selectionStart: s, selectionEnd: e } = a, u = this.unit, [i, from, text] = this.lineOf(s);
    if (s === e && !out) return this.put(u === '\t' ? u : ' '.repeat(u.length - (tall(text.slice(0, s - from)) % u.length)));
    let to = e, j = i, end = from + text.length;
    while (end < e) end += this.lines[++j].length + 1;
    const old = this.lines.slice(i, j + 1), now = old.map(l => out ? (l.startsWith(u) ? l.slice(u.length) : l.replace(/^[ \t]/, '')) : l && u + l);
    if (now.join('\n') === old.join('\n')) return;
    a.setSelectionRange(from, end);
    this.put(now.join('\n'));
    const by = now[0].length - old[0].length;
    to = from + now.join('\n').length;
    if (s === e) a.setSelectionRange(Math.max(from, s + by), Math.max(from, s + by)); else a.setSelectionRange(from, to);
  }
  // A line begins where the one before it does.
  enter() { const s = this.area.selectionStart, [, from, text] = this.lineOf(s); this.put('\n' + /^[ \t]*/.exec(text.slice(0, s - from))[0]); }
  key(e) {
    if (e.isComposing || e.keyCode === 229 || e.ctrlKey || e.metaKey || e.altKey) return;
    if (e.key === 'Tab') { e.preventDefault(); this.indent(e.shiftKey); } else if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); this.enter(); }
  }
  // way: left, right, up, down.
  move(way) {
    const a = this.area, p = way === 'left' || way === 'up' ? a.selectionStart : a.selectionEnd, v = this.value, [i, from] = this.lineOf(p);
    let to = p;
    if (way === 'left') to = p - (v.codePointAt(p - 2) > 0xFFFF ? 2 : 1);
    else if (way === 'right') to = p + (v.codePointAt(p) > 0xFFFF ? 2 : 1);
    else {
      const n = i + (way === 'up' ? -1 : 1), next = this.lines[n];
      this.wish = this.moved === p && this.wish != null ? this.wish : p - from;
      to = next === undefined ? (way === 'up' ? 0 : v.length) : (way === 'up' ? from - next.length - 1 : from + this.lines[i].length + 1) + Math.min(this.wish, next.length);
    }
    to = Math.max(0, Math.min(v.length, to));
    if (way === 'left' || way === 'right') this.wish = null;
    this.moved = to;
    a.setSelectionRange(to, to);
    this.reveal();
  }
  // The cursor is seen: a browser sees to that itself only when a key was pressed, and not all of them do then.
  reveal() {
    if (!this.editing) return;
    const p = this.area.selectionEnd, [i, from] = this.lineOf(p), e = this.at(i);
    if (!e) return;
    const r = document.createRange(), t = e.firstChild;
    if (t?.nodeType === 3) { r.setStart(t, Math.min(p - from, t.length)); r.collapse(true); }
    const c = t?.nodeType === 3 && r.getClientRects()[0] || e.getBoundingClientRect(), box = this.el.getBoundingClientRect(), room = 24;
    if (c.top < box.top + room) this.el.scrollTop -= box.top + room - c.top; else if (c.bottom > box.bottom - room) this.el.scrollTop += c.bottom - box.bottom + room;
  }
}
