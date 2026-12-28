// What was said before what the screen shows (technical-design.md §21.13): Claude Code's
// full-screen display leaves no history in the terminal, but the Mac has a record of it.
import { open as openable, disguise } from './links.js';

const EVERY = 2500, AHEAD = 4;
const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };

export class Talk {
  // ask(m): to the Mac; false: cut off. words(): the page's.
  constructor(screen, ask, words) {
    Object.assign(this, { screen, ask, words });
    this.first = el('p', 'first'); this.list = el('div', ''); this.said = el('div', 'said', this.first, this.list);
    this.now = el('p', 'now'); this.box = el('div', '', this.said, this.now);
    this.box.id = 'past'; this.box.hidden = true;
    screen.sheet.before(this.box);
    this.number = 0;
    this.clear();
  }

  clear() {
    this.id = null; this.from = this.to = 0; this.waits = null; this.come = []; this.seen = -1; this.at = -EVERY;
    this.list.replaceChildren(); this.index = null; this.box.hidden = true;
  }

  // Now and then, and whenever scrolling has ended: is there more to be had?
  look() {
    const s = this.screen, now = performance.now();
    if (!s.term) return;
    this.settle();
    const on = s.term.buffer.active.type === 'alternate' && !!this.list.firstChild;
    if (this.box.hidden === on) this.change(() => { this.box.hidden = !on; });
    if (this.come.length || this.waits && now - this.waits.at < 8000 || s.term.buffer.active.type !== 'alternate') return;
    if (this.seen !== s.version && now - this.at > EVERY) {
      this.seen = s.version; this.at = now;
      this.send('after', this.id ? this.to : undefined);
    } else if (on && this.from > 0 && s.scroll.scrollTop < AHEAD * s.scroll.clientHeight) this.send('before', this.from);
  }
  send(way, place) { if (this.ask({ t: 'past', n: ++this.number, [way]: place })) this.waits = { n: this.number, way, at: performance.now() }; }

  heard(m) {
    if (m.n !== this.waits?.n) return;
    this.come.push([this.waits.way, m]);
    this.waits = null;
    this.look();
  }

  // Put in while nobody scrolls: iOS ends a scroll whose place is changed.
  settle() {
    const s = this.screen;
    if (!s.still) return;
    if (this.come.length) this.change(() => { for (const [way, m] of this.come.splice(0)) this.take(way, m); this.cut(); });
    else if (this.list.firstChild && !this.box.hidden && this.cutAt !== s.version) this.change(() => this.cut());
  }
  take(way, m) {
    if (!m.id) { this.id = null; this.list.replaceChildren(); this.box.hidden = true; this.index = null; return; }
    const parts = m.items.map(i => this.item(i)), W = this.words();
    if (m.id === this.id && way === 'before') { if (m.to === this.from) { this.list.prepend(...parts); this.from = m.from; } }
    else if (m.id === this.id && m.from === this.to) { this.list.append(...parts); this.to = m.to; if (parts.length) this.index = null; }
    else { this.list.replaceChildren(...parts); this.id = m.id; this.from = m.from; this.to = m.to; this.index = null; }
    this.first.textContent = this.from > 0 ? W.fetching : W.begins;
    this.now.textContent = W.screen;
    this.box.hidden = !this.list.firstChild;
  }

  // What is being read stays where it is.
  change(act) {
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

  size(points) { const row = this.screen.constructor.row(points); this.box.style.fontSize = points + 'px'; this.box.style.lineHeight = row + 'px'; this.box.style.setProperty('--row', row + 'px'); this.cutAt = -1; }

  // MARK: Where the screen goes on from it

  // Only letters and digits: on the screen it is set, with other marks around it.
  static bare(s) { return s.replace(/[^\p{L}\p{N}]/gu, ''); }
  // The end of what was said, and where each letter of it is.
  words_() {
    if (this.index) return this.index;
    const texts = [];
    let n = 0;
    for (let e = this.list.lastElementChild; e && n < 40000; e = e.previousElementSibling) {
      // Told in other words on the screen.
      if (e.matches('.tool, .cut')) continue;
      const own = [], walk = document.createTreeWalker(e, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) { own.push([walk.currentNode, e]); n += walk.currentNode.length; }
      texts.unshift(...own);
    }
    const starts = [];
    let all = '';
    for (const [node, item] of texts) { starts.push({ at: all.length, node, item }); all += Talk.bare(node.data); }
    return this.index = { all, starts };
  }
  letter(p) {
    const { starts } = this.words_();
    let a = 0, z = starts.length - 1;
    while (a < z) { const m = (a + z + 1) >> 1; if (starts[m].at <= p) a = m; else z = m - 1; }
    const { at, node, item } = starts[a];
    let left = p - at, i = 0;
    for (const c of node.data) { if (Talk.bare(c) && (left -= c.length) < 0) break; i += c.length; }
    return { node, i, item, isFirst: starts.find(s => s.item === item).at === p };
  }
  // The screen's first lines, looked for in what was said: from there on it is the screen's.
  cut() {
    const s = this.screen, b = s.term.buffer.active, { all } = this.words_(), found = [];
    let letters = 0;
    this.cutAt = s.version;
    this.said.style.height = '';
    if (b.type !== 'alternate') return;
    for (let y = 0; y < s.lines; y++) {
      const k = Talk.bare(b.getLine(b.baseY + y)?.translateToString(true) ?? '');
      let weight = 0;
      for (const c of k) weight += c > '\u2E80' ? 2 : 1;
      const p = weight < 12 ? -1 : all.lastIndexOf(k);
      if (p >= 0) { found.push({ p, end: p + k.length, over: letters }); letters = 0; } else letters += k.length;
    }
    // One that the next goes on from, but for the lines between them that are set otherwise: the
    // question Claude Code pins to the top was asked further up.
    const f = found.length === 1 ? found[0] : found.find((l, i) => { const n = found[i + 1]; return n && n.p >= l.end - 2 && n.p - l.end <= 10 + 1.5 * n.over; });
    if (!f) return;
    const top = this.said.getBoundingClientRect().top, l = this.letter(f.p), r = document.createRange();
    let y;
    if (l.isFirst) y = l.item.getBoundingClientRect().top;
    else {
      r.setStart(l.node, l.i); r.setEnd(l.node, l.i + 1);
      const here = r.getBoundingClientRect(), last = this.letter(f.p - 1);
      r.setStart(last.node, last.i); r.setEnd(last.node, last.i + 1);
      const before = r.getBoundingClientRect();
      y = Math.abs(before.top - here.top) < 3 ? here.bottom : here.top;
    }
    this.said.style.height = Math.max(0, y - top) + 'px';
  }

  // MARK: How it looks

  item(i) {
    switch (i.k) {
      case 'tool': return el('p', 'tool', el('b', '', i.name), i.s ? ' ' + i.s : '');
      case 'cut': return el('p', 'cut', this.words().compacted);
      case 'claude': return el('div', 'claude', ...blocks(i.s));
      default: return el('div', i.k === 'you' ? 'you' : 'note', i.s);
    }
  }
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
function cells(l) {
  const s = l.trim().replace(/^\|/, '').replace(/\|$/, ''), out = [''];
  let code = false;
  for (let i = 0; i < s.length; i++) {
    if (s[i] === '\\' && s[i + 1] === '|') { out[out.length - 1] += '|'; i++; continue; }
    if (s[i] === '`') code = !code;
    if (s[i] === '|' && !code) out.push(''); else out[out.length - 1] += s[i];
  }
  return out.map(c => c.trim());
}

const parts = /(`+)(.+?)\1(?!`)|\*\*(?=\S)(.+?)(?<=\S)\*\*|~~(?=\S)(.+?)(?<=\S)~~|(?<![\w*])\*(?=[^\s*])([^*]*?[^\s*])\*(?![\w*])|\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s"'<>`)\]，。；、）】》”’]+[^\s"'<>`)\].,;:!?，。；、）】》”’])/g;
export function inline(s) {
  const out = [];
  let last = 0;
  for (const m of s.matchAll(parts)) {
    if (m.index > last) out.push(s.slice(last, m.index));
    last = m.index + m[0].length;
    if (m[2]) out.push(el('code', '', m[2]));
    else if (m[3]) out.push(el('strong', '', ...inline(m[3])));
    else if (m[4]) out.push(el('s', '', ...inline(m[4])));
    else if (m[5]) out.push(el('em', '', ...inline(m[5])));
    else out.push(link(m[6] ?? m[8], m[7] ?? m[8]));
  }
  if (last < s.length) out.push(s.slice(last));
  return out;
}
function link(text, to) {
  const url = openable(to);
  if (!url) return text;
  const a = el('a', '', text);
  a.href = a.to = url; a.target = '_blank'; a.rel = 'noopener noreferrer';
  // It says one site and leads to another: asked first.
  a.said = disguise(text, url, true);
  return a;
}
