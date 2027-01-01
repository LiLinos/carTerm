// A conversation with Claude Code or Pi, set for this screen's width (technical-design.md §21.13):
// the Mac has a record of it. The terminal shows only what is not in there yet, right below.
import { open as openable, disguise } from './links.js';
import { Rows } from './rows.js';
import { link as named } from './pictures.js';

// A server is asked less often; least where neither was found. What was another's may be this
// one's a while later.
const EVERY = 1000, THERE = 2500, NONE = 5000, AGAIN = 10000, AHEAD = 4, ROWS = 12;
// A line across their screen: above and under what is typed, or over a question.
const line = /[─━]{8,}/;
const weigh = k => { let n = 0; for (const c of k) n += c > '\u2E80' ? 2 : 1; return n; };
const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };

export class Talk {
  // ask(m): to the Mac; false: cut off. words(): the page's. far(): the terminal is a server's.
  constructor(screen, ask, words, far) {
    Object.assign(this, { screen, ask, words, far });
    this.first = el('p', 'first'); this.list = el('div', ''); this.said = el('div', 'said', this.first, this.list);
    this.box = el('div', '', this.said);
    this.box.className = 'past'; this.box.hidden = true;
    screen.sheet.before(this.box);
    screen.tell = b => this.tell(b);
    // Of any other program in tmux: its rows.
    this.rows = new Rows(screen);
    this.clear();
  }

  clear() {
    this.id = null; this.from = this.to = 0; this.waits = null; this.come = []; this.seen = -1; this.at = -Infinity;
    this.where = null; this.known = new Map(); this.gone = []; this.live = null;
    // Sessions of Pi that are not what is on the screen, and when that was seen; `anew`: the end of
    // another one is wanted.
    this.not = new Map(); this.anew = false;
    this.list.replaceChildren(); this.index = null; this.box.hidden = true;
    this.rows.clear();
  }

  // Now and then, and whenever scrolling has ended: is there more to be had?
  look() {
    const s = this.screen, now = performance.now();
    if (!s.term) return;
    this.settle();
    const on = s.term.buffer.active.type === 'alternate' && !!this.list.firstChild;
    if (this.box.hidden === on) this.change(() => { this.box.hidden = !on; });
    if (this.come.length || this.waits && now - this.waits.at < 10000 || s.term.buffer.active.type !== 'alternate') return;
    if (this.anew || (this.seen !== s.version || this.rows.lost) && now - this.at > (!this.far() ? EVERY : this.id || this.rows.on ? THERE : NONE)) {
      if (this.pi && s.still && !this.fits(this.words_().all, false)) { this.other(this.id); this.change(() => this.none()); }
      this.seen = s.version; this.at = now;
      for (const [id, at] of this.not) if (now - at > AGAIN) this.not.delete(id);
      const not = this.not.size ? { not: [...this.not.keys()] } : {};
      this.send('after', this.anew ? not : { ...this.id ? { after: this.to } : this.rows.ask(false), ...not });
      this.anew = false;
    } else if (s.scroll.scrollTop < (on ? AHEAD : ROWS) * s.scroll.clientHeight) {
      if (on && this.from > 0) this.send('before', { before: this.from });
      else if (!on && !this.rows.end && !this.rows.lost) this.send('earlier', this.rows.ask(true));
    }
  }
  // Of all terminals on the page.
  static number = 0;
  send(way, place) { const n = ++Talk.number; if (this.ask({ t: 'past', n, ...place })) this.waits = { n, way, place, at: performance.now(), last: this.rows.last }; }

  async heard(m) {
    const asked = this.waits;
    if (m.n !== asked?.n) return;
    if (m.rows) { m.rows.read = await this.rows.read(m.rows.text); if (this.waits !== asked) return; }
    this.come.push([asked, m]);
    this.waits = null;
    this.look();
  }

  // Put in while nobody scrolls: iOS ends a scroll whose place is changed.
  settle() {
    const s = this.screen;
    if (!s.still) return;
    if (this.come.length) this.change(() => { for (const [asked, m] of this.come.splice(0)) this.take(asked, m); });
  }
  take(asked, m) {
    const way = asked.way;
    if (m.rows) this.rows.take(m.rows, m.rows.read, asked); else this.rows.clear();
    // A place in one session means nothing in another.
    if (m.id && m.id !== this.id && asked.place.after !== undefined) { this.anew = true; return; }
    if (m.id?.startsWith('pi:') && m.id !== this.id && !this.fits(Talk.bare(m.items.map(i => i.s).join('\n')), m.maybe)) return this.other(m.id);
    if (!m.id) return this.none();
    const parts = m.items.map(i => this.item(i)), W = this.words();
    if (m.id === this.id && way === 'before') { if (m.to === this.from) { this.list.prepend(...parts); this.from = m.from; } }
    else if (m.id === this.id && m.from === this.to) { this.list.append(...parts); this.to = m.to; if (parts.length) this.index = null; }
    else { this.list.replaceChildren(...parts); this.id = m.id; this.from = m.from; this.to = m.to; this.index = null; }
    this.first.textContent = this.from > 0 ? W.fetching : W.begins;
    this.box.hidden = !this.list.firstChild;
  }

  // Whether that is what Pi's screen shows. What may be another one's has to have a few words of
  // it. The only one there is may have none, but not on a screen that is not full, where all of a
  // conversation is: Pi has begun a new one, and writes no file before something is said.
  fits(all, maybe) {
    const s = this.screen, b = s.term.buffer.active, rows = [];
    for (let y = 0; y < s.lines; y++) rows.push(b.getLine(y)?.translateToString(true) ?? '');
    const above = rows.slice(0, box(rows, true)), same = above.map(Talk.bare).reduce((n, k) => n + (weigh(k) >= 12 && all.includes(k) ? weigh(k) : 0), 0);
    return maybe ? same >= 40 : same > 0 || above.slice(-4).some(r => r.trim());
  }
  // It is another's, or none is written yet: the next one, if there is.
  other(id) { this.not.set(id, performance.now()); this.anew = true; }

  get pi() { return !!this.id?.startsWith('pi:'); }

  none() { this.id = null; this.list.replaceChildren(); this.box.hidden = true; this.index = null; }

  set index(i) { this.index_ = i; this.again(); this.known?.clear(); }
  get index() { return this.index_; }

  // The same screen is to be looked at again.
  again() { if (this.where) this.where.version = -1; }

  // What is being read stays where it is.
  change(act) {
    this.again();
    const s = this.screen, top = s.scroll.getBoundingClientRect().top, y = e => e.getBoundingClientRect();
    let held = s.sheet;
    if (!this.box.hidden && y(held).top > top) {
      const all = this.list.children;
      let a = 0, z = all.length;
      while (a < z) { const m = (a + z) >> 1; if (y(all[m]).bottom > top) z = m; else a = m + 1; }
      held = all[a] ?? held;
    }
    const before = y(held).top;
    act();
    const by = held.isConnected ? y(held).top - before : 0;
    if (Math.abs(by) >= 1) s.scrollTo(s.scroll.scrollTop + by);
    s.draw();
  }

  size(points) { const row = this.screen.constructor.row(points); this.box.style.fontSize = points + 'px'; this.box.style.lineHeight = row + 'px'; this.box.style.setProperty('--row', row + 'px'); }

  // MARK: What of the screen is told already

  // Only letters and digits: on the screen it is set, with other marks around it.
  static bare(s) { return s.replace(/[^\p{L}\p{N}]/gu, ''); }
  // The end of what was said, and where the things said begin in it.
  words_() {
    if (this.index) return this.index;
    const items = [];
    let n = 0;
    for (let e = this.list.lastElementChild; e && n < 40000; e = e.previousElementSibling) {
      // Told in other words on the screen, but by Pi.
      if (e.matches(this.pi ? '.cut' : '.tool, .cut')) continue;
      const s = Talk.bare(e.textContent);
      n += s.length;
      items.unshift([e, s]);
    }
    const starts = [];
    let all = '';
    for (const [item, s] of items) { starts.push({ at: all.length, item }); all += s; }
    return this.index = { all, starts };
  }

  // What of the program's screen is not told yet, and what of that has gone off its top: a long
  // answer is in the record once it is complete.
  tell(b) {
    const s = this.screen;
    const plain = () => this.live ?? (this.rows.on ? this.rows.live(b) : null);
    if (this.where?.version === s.version && this.where.term === s.term) return plain();
    const texts = [], was = this.where?.term === s.term ? this.live : null, on = !this.box.hidden && !!this.list.firstChild;
    for (let y = 0; y < s.lines; y++) texts.push((b.getLine(y)?.translateToString(true) ?? '').trimEnd().replace(/\s+Jump to bottom .*/, ''));
    s.answers = answers(texts);
    if (!on) this.hide(null);
    this.live = on ? this.next(b, texts, was) : null;
    this.where = { version: s.version, term: s.term };
    return plain();
  }

  next(b, texts, was) {
    const s = this.screen, last = box(texts, this.pi), old = was ? [...was.past, ...was.rows] : [];
    // The question is held at the top while its answer goes by.
    const head = /^\s*❯/.test(texts[0]) && last > 1 ? 1 : 0, now = texts.slice(head, last);
    const by = was ? follows(old, now, was.past.length) : null, shown = by === null ? null : old.slice(by);
    let from = (was?.from ?? 0) + (by === null ? was?.past.length ?? 0 : Math.min(0, by));
    const past = by > 0 ? old.slice(0, by) : [];
    // A line is copied when it is new: the terminal writes others in its place.
    const rows = now.map((text, i) => {
      const r = by >= 0 ? shown?.[i] : null, line = b.getLine(i + head);
      return r?.text === text ? r : { text, bare: Talk.bare(text), line: line && new line.constructor(line._line.clone()) };
    });
    const before = past.at(-1), goes = flows([before?.text ?? '', ...now], s.columns, r => s.term._core.unicodeService.getStringCellWidth(r), this.pi);
    rows.forEach((r, i) => { r.flow = goes.get(i + 1); });
    const n = this.join([...past, ...rows]), drop = Math.min(past.length, Math.max(n.rows, past.length - 3000));
    this.hide(n.after);
    past.splice(0, drop);
    from += drop;
    const told = row => this.placeOf(old, row - (was?.from ?? 0));
    const at = i => i < past.length ? past[i] : rows[i - past.length];
    return { from, past, rows, head, skipped: Math.max(0, n.rows - drop), flow: i => at(i)?.flow, framed: i => framed.test(at(i)?.text ?? ''), told };
  }

  // Where one of these rows is told now, in the page; null: nowhere.
  placeOf(rows, i) {
    const { all, starts } = this.words_();
    for (let k = Math.max(0, i); k < Math.min(rows.length, i + 12); k++) {
      const p = this.find(rows[k].bare, all), s = p < 0 ? null : starts.findLast(s => s.at <= p);
      if (!s || s.item.hidden) continue;
      const w = document.createTreeWalker(s.item, NodeFilter.SHOW_TEXT), r = document.createRange();
      for (let left = p - s.at; w.nextNode();) {
        const t = w.currentNode.data, n = Talk.bare(t).length;
        if (n <= left) { left -= n; continue; }
        let c = 0;
        for (; c < t.length; c++) if (Talk.bare(t[c]) && !left--) break;
        r.setStart(w.currentNode, c); r.setEnd(w.currentNode, c + 1);
        const v = this.screen.scroll;
        return v.scrollTop + r.getBoundingClientRect().top - v.getBoundingClientRect().top - (k - i) * this.screen.ch;
      }
    }
    return null;
  }

  // How many of the rows, from the first, are in what was said.
  join(rows) {
    const { all, starts } = this.words_(), bare = rows.map(r => r.bare), last = rows.length, found = [];
    let letters = 0;
    for (let y = 0; y < last; y++) {
      const k = bare[y], o = found.at(-1), near = o && k.length > 5 ? all.slice(o.end - 2, o.end + 10 + Math.ceil(1.5 * letters) + k.length).indexOf(k) : -1, p = near < 0 ? this.find(k, all) : o.end - 2 + near;
      if (p >= 0) { found.push({ y, p, end: p + k.length, over: letters }); letters = 0; } else letters += k.length;
    }
    // The one furthest on in what was said. It is at the end of that, or goes on from the one
    // above it, but for the lines between them that are set otherwise: a line of something new
    // may have been said once before.
    let best = null;
    found.forEach((f, i) => {
      const o = found[i - 1], joined = !!o && f.p >= o.end - 2 && f.p - o.end <= 10 + 1.5 * f.over;
      if ((joined || all.length - f.end <= 40) && (!best || f.end >= best.end)) best = f;
    });
    if (!best) return { rows: 0, after: null };
    // Short lines that follow are not looked for by themselves.
    let { y, end } = best;
    for (let k = y + 1; k < last; k++) if (bare[k] && all.startsWith(bare[k], end) && (bare[k].length > 1 || !bare.slice(y + 1, k).some(Boolean))) { y = k; end += bare[k].length; }
    // Up to one blank row between them, and not the end of a frame that Pi has around a command.
    let from = y + 1;
    while (from + 1 < last && !rows[from].text.trim() && !rows[from + 1].text.trim() || this.pi && from < last && across.test(rows[from].text)) from++;
    // Whatever comes after it is on the screen, unless that was scrolled up.
    const item = starts.findLast(s => s.at < end)?.item ?? null;
    return { rows: from, after: all.length - end <= 40 ? item : null };
  }
  // -1: nowhere, or too short to say.
  find(k, all) {
    let p = this.known.get(k);
    if (p === undefined) {
      if (this.known.size > 2000) this.known.clear();
      this.known.set(k, p = weigh(k) < 12 ? -1 : all.lastIndexOf(k));
    }
    return p;
  }
  // What was said and done after `item` is left to the screen.
  hide(item) {
    const gone = [];
    if (item) for (let e = item.nextElementSibling; e; e = e.nextElementSibling) gone.push(e);
    for (const e of this.gone) if (!gone.includes(e)) e.hidden = false;
    for (const e of gone) if (!e.hidden) e.hidden = true;
    this.gone = gone;
  }

  // MARK: How it looks

  item(i) {
    switch (i.k) {
      case 'tool': return named(el('p', 'tool', el('b', '', i.name), i.s ? ' ' + i.s : ''));
      case 'cut': return el('p', 'cut', this.words().compacted);
      case 'claude': return named(el('div', 'claude', ...blocks(i.s)));
      default: return el('div', i.k === 'you' ? 'you' : 'note', i.s);
    }
  }
}

// How many of the rows `a` come before the first of `c`, which are the next look at the same
// text, `stay` of them if nothing moved: less than none if it begins further up. null: another text.
export function follows(a, c, stay) {
  let best = null, most = 11;
  for (let i = Math.max(1 - c.length, stay - 200); i < a.length; i++) {
    let sum = 0;
    for (let j = Math.max(0, -i); j < c.length && i + j < a.length; j++) if (c[j] && a[i + j].text === c[j]) sum += Math.min(40, c[j].length);
    if (sum > most || sum === most && best !== null && Math.abs(i - stay) < Math.abs(best - stay)) { most = sum; best = i; }
  }
  return best;
}

// Rows that go on with what the row above them says: these programs break their lines themselves, for
// the Mac's width; on this screen they are whole again. By row: whether a blank belongs between.
const lead = /^\s*(?:(?:[\p{S}\p{Pd}\p{Po}*]|\d+[.)])\s+)?/u, begins = /^\s*(?:[\p{S}\p{Pd}*]|\d+[.)])\s/u, drawn = /[\u2500-\u257F]/;
// A row of a table or a figure.
const framed = /[\u2502-\u254B].*[\u2502-\u254B]/;
export function flows(rows, columns, width, pi) {
  const of = new Map(), last = box(rows, pi);
  for (let y = 1; y < last; y++) {
    const a = rows[y - 1].trimEnd(), b = rows[y].trimEnd();
    if (!a || !b.trim() || drawn.test(a + b) || begins.test(b) || width(lead.exec(a)[0]) !== width(/^\s*/.exec(b)[0])) continue;
    const next = b.trimStart().split(' ', 1)[0], w = width(a);
    if (w + 1 + width(next) > columns - 2) of.set(y, w < columns && !(a.at(-1) > '\u2E80' && next[0] > '\u2E80'));
  }
  return of;
}
// The row at which the box begins that one types in; without one, the end. Pi has no sign in it:
// it is between the last two lines across, and the upper one may say that it is at work.
const across = /^─{2,}(?:─{18,}| .* ─+)$/;
function box(rows, pi) {
  if (pi) {
    const under = rows.findLastIndex(r => across.test(r.trimEnd())), over = rows.findLastIndex((r, y) => y < under && across.test(r.trimEnd()));
    return over < 0 ? rows.length : over;
  }
  for (let y = rows.length - 1; y > 0; y--) if (/^\s*[❯>!#]/.test(rows[y]) && line.test(rows[y - 1])) return y - 1;
  return rows.length;
}

// Where Claude Code asks: for each row of one of the answers its digit, which chooses it.
const answer = /^\s*([❯›]\s*)?(\d)\.\s+\S/;
export function answers(rows) {
  const of = new Map();
  let next = 1, now = '', pointed = false;
  for (let y = rows.findLastIndex(r => line.test(r)) + 1 || rows.length; y < rows.length; y++) {
    const m = answer.exec(rows[y]);
    if (m && +m[2] === next) { now = m[2]; next++; pointed ||= !!m[1]; } else if (!rows[y].trim()) now = '';
    if (now) of.set(y, now);
  }
  return pointed && next > 2 ? of : null;
}

// MARK: Markdown, as much of it as Claude Code shows

// Two cells wide in a terminal: what is drawn with lines around them fits only so.
const broad = /([\u3000-\u30FF\u3400-\u9FFF\uF900-\uFAFF\uFF01-\uFF60]+)/;
const fence = /^\s*(```+|~~~+)/, item = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/, rule = /^\s*([-*_])(\s*\1){2,}\s*$/, under = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;

export function blocks(text) {
  const out = [], lines = text.split('\n');
  // What goes on under an item of a list stands where its words do.
  const inset = (e, n) => { if (n) e.style.marginLeft = n + 'ch'; return e; };
  for (let i = 0; i < lines.length; i++) {
    const s = lines[i], lead = s.length - s.trimStart().length;
    let m;
    if ((m = fence.exec(s))) {
      const own = [], end = m[1];
      while (++i < lines.length && !lines[i].trimStart().startsWith(end)) own.push(lines[i].slice(0, lead).trim() ? lines[i] : lines[i].slice(lead));
      out.push(inset(el('div', 'code', ...own.join('\n').split(broad).map((s, i) => i % 2 ? el('span', 'broad', s) : s)), lead));
    } else if (!s.trim()) { if (out.length && !out[out.length - 1].matches?.('.gap')) out.push(el('div', 'gap')); }
    else if ((m = /^\s{0,3}#{1,6}\s+(.*?)\s*#*$/.exec(s))) out.push(el('div', 'head', ...inline(m[1])));
    else if (rule.test(s)) out.push(el('hr'));
    else if (s.includes('|') && i + 1 < lines.length && lines[i + 1].includes('-') && lines[i + 1].includes('|') && under.test(lines[i + 1])) {
      const t = el('table'), row = (l, tag) => t.append(el('tr', '', ...cells(l).map(c => el(tag, '', ...inline(c)))));
      row(s, 'th');
      for (i += 2; i < lines.length && lines[i].includes('|') && lines[i].trim(); i++) row(lines[i], 'td');
      i--;
      out.push(el('div', 'table', t));
    } else if ((m = item.exec(s))) {
      const mark = /\d/.test(m[2]) ? m[2] : '-', e = el('div', 'item', mark + ' ', ...inline(m[3]));
      e.style.setProperty('--in', m[1].length + 'ch'); e.style.setProperty('--mark-width', mark.length + 1 + 'ch');
      out.push(e);
    } else if ((m = /^\s*>\s?(.*)$/.exec(s))) out.push(el('div', 'quote', ...inline(m[1])));
    else out.push(inset(el('div', '', ...inline(s.trimStart())), lead));
  }
  while (out[out.length - 1]?.matches?.('.gap')) out.pop();
  return out;
}
export function cells(l) {
  const s = l.trim().replace(/^\|/, '').replace(/\|$/, ''), out = [''];
  let code = false;
  for (let i = 0; i < s.length; i++) {
    if (s[i] === '\\' && s[i + 1] === '|') { out[out.length - 1] += '|'; i++; continue; }
    if (s[i] === '`') code = !code;
    if (s[i] === '|' && !code) out.push(''); else out[out.length - 1] += s[i];
  }
  return out.map(c => c.trim());
}

const parts = /(`+)(.+?)\1(?!`)|\*\*(?=\S)(.+?)(?<=\S)\*\*|~~(?=\S)(.+?)(?<=\S)~~|(?<![\w*\\])\*(?=[^\s*])([^*]*?[^\s*])\*(?![\w*])|\[([^\]\n]+)\]\((https?:\/\/(?:[^\s()]|\([^\s()]*\))+)\)|((?:https?:\/\/|(?<![\w.:\/@-])localhost:\d)(?:[^\s"'<>`()\]，。；、）】》”’]|\([^\s"'<>`()]*\))*(?:[^\s"'<>`()\].,;:!?，。；、）】》”’]|\([^\s"'<>`()]*\)))/g;
export function inline(s) {
  const out = [];
  let last = 0;
  for (const m of s.matchAll(parts)) {
    if (m.index > last) out.push(s.slice(last, m.index));
    last = m.index + m[0].length;
    // An address of a program's own is often written like this.
    if (m[2]) out.push(/^(?:https?:\/\/|localhost:\d)\S+$/i.test(m[2]) ? link(m[2], m[2], 'code') : el('code', '', m[2]));
    else if (m[3]) out.push(el('strong', '', ...inline(m[3])));
    else if (m[4]) out.push(el('s', '', ...inline(m[4])));
    else if (m[5]) out.push(el('em', '', ...inline(m[5])));
    else out.push(link(m[6] ?? m[8], m[7] ?? m[8]));
  }
  if (last < s.length) out.push(s.slice(last));
  return out;
}
function link(text, to, tag) {
  const url = openable(to), said = tag ? el(tag, '', text) : text;
  if (!url) return said;
  const a = el('a', '', said);
  a.href = a.to = url; a.target = '_blank'; a.rel = 'noopener noreferrer';
  // It says one site and leads to another: asked first.
  a.said = disguise(text, url, true);
  return a;
}
