// One terminal of the page, and the tab that it shows (technical-design.md §22.3). A phone and a
// tablet have one; on a computer there are as many as the window is divided into.
import { Screen } from './screen.js';
import { Talk } from './talk.js';
import { Hand, Pinch } from './hand.js';
import { Marks, Column } from './lines.js';

export const HISTORY = 2000, MOST = 50000;
let streams = 0;

export class Pane {
  // page: { computer, state, say(message), words(), colors(tab), tab(id), room(pane), drawn(pane) }.
  // host: what has the terminal's own colours.
  constructor(stage, page, host) {
    const part = c => stage.querySelector('.' + c);
    Object.assign(this, { stage, page, none: part('none'), id: null, stream: null });
    this.clean();
    const s = this.screen = new Screen(part('scroll'), part('sheet'), host);
    if (page.computer) this.column = new Column(s, page.words);
    this.talk = new Talk(s, m => !!this.id && page.say({ tab: this.id, ...m }), page.words, () => !!this.tab?.shape);
    this.hand = new Hand(s, { on: () => !!this.tab?.loose && !this.tab.readOnly, turns: () => this.talk.box.hidden && !this.talk.rows.past.length, wheel: (n, c) => page.say({ t: 'wheel', stream: this.stream, lines: n, col: c.column, row: c.row }) });
    new Pinch(s, {
      range: () => this.grid && !s.wide ? [Math.max(4, Math.min(this.fitting(), this.across())), 28] : null,
      done: size => { const fit = this.fitting(), zooms = page.state.zooms; if (Math.abs(size - fit) < .3) { zooms.delete(this.id); if (size !== fit) this.place(); } else zooms.set(this.id, size); },
    });
    s.onRest = () => this.talk.look();
    s.onDraw = () => { page.drawn(this); this.lay(); };
    s.onPaint = (first, last) => { this.column?.draw(first, last); this.find?.paint(); };
    s.onEarlier = () => { this.lines = Math.min(MOST, this.lines * 5); this.open(); };
    // Turned, or a keyboard has come, or the window is another size.
    let turning = 0;
    this.size = new ResizeObserver(() => {
      clearTimeout(turning);
      turning = setTimeout(() => { if (this.id && this.grid) { this.place(); this.tell(); } }, page.computer ? 80 : 200);
    });
    this.size.observe(s.scroll);
  }
  // own: the tab has colours of its own. told: how large the Mac was told that this is.
  clean() { this.picture = null; this.lines = HISTORY; this.grid = null; this.told = ''; }
  get tab() { return this.page.tab(this.id); }

  // MARK: The tab

  look(id) {
    this.leave();
    this.id = id;
    this.none.textContent = this.page.words().loading;
    this.open();
  }
  // Nothing is looked at any more.
  leave(why = '') {
    if (this.stream !== null) this.page.say({ t: 'close', stream: this.stream });
    this.stream = this.id = null;
    this.clean();
    this.find?.end();
    this.screen.clear(); this.talk.clear();
    this.none.textContent = why;
  }

  end() { this.leave(); this.size.disconnect(); }

  open() {
    if (!this.id) return;
    const { say, computer } = this.page, before = this.stream;
    if (computer && before !== null) say({ t: 'close', stream: before });
    this.stream = streams = (streams + 1) & 255; this.picture = null;
    this.gutter();
    const r = this.page.room(this);
    this.told = JSON.stringify(r);
    say({ t: 'open', stream: this.stream, tab: this.id, lines: this.lines, ...r, ...(computer && { beside: true, marks: true }) });
  }
  // The line is there again, and the Mac knows of these streams.
  resume(streams) {
    this.stage.classList.remove('old');
    if (!this.id) return;
    if (!streams.includes(this.stream)) return this.open();
    this.told = ''; this.tell();
  }
  // The Mac knows nothing of what was on this page.
  again() { if (this.screen.stick) this.lines = HISTORY; this.stream = null; this.open(); }

  // All the lines there are.
  all() {
    const s = this.screen;
    if (!s.term?.more || s.asked || this.lines >= MOST) return;
    s.asked = true; this.lines = MOST; this.open();
  }

  // MARK: What the Mac sends

  // b: a message for this stream; there(): the connection is still the same.
  async bytes(b, there) {
    const stream = b[1], screen = this.screen, done = () => { if (there()) this.page.say({ t: 'ack', stream, bytes: b.length - 2 }); };
    let data = b.subarray(2);
    if (b[0] === 0) return screen.write(data, done);
    if (b[0] === 2) data = new Uint8Array(await new Response(new Blob([data]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).arrayBuffer());
    const p = this.picture;
    if (!p || !there() || stream !== this.stream) return;
    // In the colours of this device, whatever those of the machine that keeps it (§23.14).
    screen.setColors(this.page.colors(this.tab));
    this.grid = { cols: p.cols, rows: p.rows };
    this.place();
    screen.earlier.textContent = this.page.words().fetching;
    screen.show(data, p.cols, p.rows, p.more, this.lines, () => { this.none.textContent = ''; this.stage.classList.remove('old'); done(); },
      this.column && (t => { t.marks = new Marks(t, p.marks ?? { commands: [] }); t.marks.onChange = () => { if (t === screen.term) screen.later(); }; }));
  }
  // Commands typed or ended since.
  commands(m) { const s = this.screen; (s.coming ?? s.term)?.marks?.tell(m); }

  // MARK: How it is laid out

  // The tab is as large as there is room for, if it goes by that (§22.5).
  tell() {
    if (!this.tab?.loose) return;
    const r = this.page.room(this), s = JSON.stringify(r);
    if (s !== this.told && this.page.say({ t: 'size', stream: this.stream, ...r })) this.told = s;
  }

  // Whether long lines are folded in the tab. One that sets its screen by rows and columns is
  // shown as on the Mac unless something else was chosen for it; the choice for all others holds
  // for all of them.
  get single() { return !!this.tab?.whole && this.screen.full; }
  get folds() {
    const t = this.tab, { views, view } = this.page.state;
    return !t || !!t.loose || (this.single ? views.get(t.id) ?? 'mac' : view) === 'fold';
  }
  // The column at the left: not beside a screen as on the Mac, nor a conversation set for this one.
  get lined() { return this.page.state.numbers && !(this.screen.full && (!this.folds || !this.talk.box.hidden)); }
  gutter() {
    if (!this.column) return;
    const on = this.column.on = this.lined, s = this.screen;
    s.left = on ? Column.width : 12;
    this.stage.style.setProperty('--in', s.left + 'px');
    this.stage.classList.toggle('lined', on);
  }
  place() {
    const f = this.folds, s = this.screen, size = this.page.state.size;
    this.gutter();
    s.wide = f ? s.columnsAt(size) : 0;
    s.fromTop = !!this.tab?.whole;
    s.setSize(f ? size : this.page.state.zooms.get(this.id) ?? this.fitting());
    this.talk.size(size);
  }
  // The program is another one now.
  lay() {
    if (!this.id || !this.grid || !this.screen.term || this.folds === this.screen.wide > 0 && (!this.column || this.column.on === this.lined)) return;
    this.place();
    if (this.column) this.tell();
  }

  // The Mac's lines, in letters small enough for this width; what is too small to read is scrolled
  // sideways instead.
  across() { const s = this.screen, room = s.scroll.clientWidth - s.left - Screen.margin, w = s.measure(20).w / 20; s.measure(s.fontSize); return Math.floor(room / this.grid.cols / w * 4) / 4; }
  fitting() { const { computer, phone, state } = this.page; return Math.max(phone ? 7 : 11, Math.min(computer ? state.size : 16, this.across())); }
}
