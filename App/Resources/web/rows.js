// What has gone off the top of a tmux pane (technical-design.md §21.13). tmux has the whole screen:
// the terminal it is shown in keeps nothing. tmux is asked for its rows; those that go off while
// one looks are kept here at once, and tmux is asked now and then whether it has as many.
import { follows } from './talk.js';

export class Rows {
  constructor(screen) { this.screen = screen; this.clear(); }

  // pane: whose they are; null: nothing is known. to: how many tmux had when these ended.
  // from: the first one's number, as the screen counts rows; under: rows of tmux' status line.
  clear() { this.pane = null; this.columns = 0; this.past = []; this.from = 0; this.to = this.under = 0; this.end = true; this.lost = false; this.now = null; this.at = null; }
  get on() { return this.pane !== null; }
  get last() { return this.on ? this.from + this.past.length : this.screen.term?.cut ?? 0; }

  // What to ask for: what has come since; earlier: what was before.
  ask(earlier) {
    if (!this.on || this.lost) return {};
    return earlier ? { seen: this.to, have: this.past.length } : { seen: this.to };
  }

  // Text of tmux as rows of a terminal as wide as this one.
  async read(text) {
    const t = this.screen.blank(this.screen.columns, 2, 100000);
    // Links have numbers of their own in each terminal.
    await new Promise(done => t.write(text.replace(/\x1b\]8;[^\x07\x1b]*(?:\x07|\x1b\\)/g, '').replace(/\n/g, '\r\n'), done));
    const b = t.buffer.active, out = [];
    if (text) for (let i = 0; i <= b.baseY + b.cursorY; i++) { const line = b.getLine(i); out.push({ text: line.translateToString(true).trimEnd(), line }); }
    return out;
  }

  // Where the rows of an answer reach into what the screen here still shows: on a slow network the
  // answer is there first. Those are left to the screen. Not told from one place only: nowhere.
  ahead(rows) {
    const now = this.now ?? this.shown(this.screen.term.buffer.active);
    let at = -1;
    for (let i = 0; now.length && i < rows.length; i++) {
      let some = false, j = 0;
      for (; j < now.length && i + j < rows.length && rows[i + j].text === now[j].text; j++) some ||= !!now[j].text;
      if (!some || j < now.length && i + j < rows.length) continue;
      if (at >= 0) return rows.length;
      at = i;
    }
    return at < 0 ? rows.length : at;
  }

  // m: the answer, its text as rows; asked: { way, last } at the time.
  take(m, rows, asked) {
    const same = m.pane === this.pane && !m.fresh && !this.lost;
    this.under = m.under;
    if (!same) {
      // The end stays the end; nothing that was laid out counts any more.
      const n = this.ahead(rows), from = this.last - n;
      Object.assign(this, { pane: m.pane, columns: this.screen.columns, from, past: rows.slice(0, n), to: m.to - (rows.length - n), end: m.end, lost: false });
      this.screen.groups = []; this.screen.shown = null;
      return;
    }
    if (asked.way === 'earlier') {
      // One of those here comes along.
      if (rows.length && rows.at(-1).text !== this.past[0]?.text) return this.lose();
      this.past.splice(0, 1, ...rows);
      this.from -= Math.max(0, rows.length - 1);
      this.end = m.end;
      return;
    }
    // So many have gone off here in the meantime.
    const k = this.last - asked.last;
    if (rows.length && this.past.length > k && rows[0].text !== this.past.at(-1 - k).text) return this.lose();
    if (rows.length - 1 < k) return;
    const more = rows.slice(1 + k), n = this.ahead(more);
    this.past.push(...more.slice(0, n));
    this.to = m.to - (more.length - n);
  }
  // They are shown until tmux has said what is there.
  lose() { this.lost = true; }

  // What the terminal shows, without tmux' status line. A line is copied when it is new: the
  // terminal writes others in its place.
  shown(b) {
    const out = [];
    for (let y = 0; y < this.screen.lines - this.under; y++) {
      const line = b.getLine(y), text = line?.translateToString(true).trimEnd() ?? '', r = this.now?.[y];
      out.push(r?.text === text ? r : { text, line: line && new line.constructor(line._line.clone()) });
    }
    return out;
  }

  // For the screen: these, and below them the terminal's own.
  live(b) {
    const s = this.screen;
    // Another width: tmux has set them anew.
    if (this.columns !== s.columns) { this.clear(); return null; }
    if (this.at?.term !== s.term || this.at.version !== s.version) {
      const old = this.now, now = this.shown(b);
      const by = this.on && old && this.at?.term === s.term ? follows(old, now.map(r => r.text), 0) : 0;
      if (by > 0) { this.past.push(...old.slice(0, by)); this.to += by; }
      this.now = now; this.at = { term: s.term, version: s.version };
    }
    return { plain: true, from: this.from, past: this.past, rows: [], head: 0, skipped: 0, flow() {}, framed: () => false, told: () => null };
  }
}
