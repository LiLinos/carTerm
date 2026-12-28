// Two fingers on a screen that is as on the Mac (technical-design.md §21.4): larger and smaller,
// about the point between them. Meanwhile it is only stretched; its letters are drawn in the new
// size when the fingers are gone.
export class Pinch {
  // range(): the smallest and the largest text there may be, null: nothing to be done here.
  // done(size): it has that size now.
  constructor(screen, { range, done }) {
    const s = screen.scroll, sheet = screen.sheet;
    let from = null, size = 0, x = 0, y = 0;
    const between = t => { x = (t[0].clientX + t[1].clientX) / 2; y = (t[0].clientY + t[1].clientY) / 2; return Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY); };
    const within = (n, [least, most]) => Math.max(least, Math.min(most, n));
    const end = e => {
      if (!from || e.touches.length > 1) return;
      const f = from;
      from = null;
      sheet.style.transform = '';
      if (Math.abs(size - f.size) >= .25 || Math.hypot(x - f.at.x, y - f.at.y) > 8) { screen.zoom(size, f.x, f.y, x, y); done(size); }
    };
    s.addEventListener('touchstart', e => {
      const r = e.touches.length === 2 && range();
      if (!r) return;
      const apart = between(e.touches), box = sheet.getBoundingClientRect();
      size = screen.fontSize;
      from = { apart, size, range: r, x: x - box.left, y: y - box.top, wide: box.width, high: box.height, at: { x, y } };
      sheet.style.transformOrigin = '0 0';
    }, { passive: true });
    s.addEventListener('touchmove', e => {
      if (!from || e.touches.length !== 2) return;
      if (e.cancelable) e.preventDefault();
      size = within(from.size * between(e.touches) / from.apart, from.range);
      // No further than it can be scrolled to afterwards.
      const box = s.getBoundingClientRect(), k = size / from.size, above = sheet.offsetTop;
      const left = within(from.x * k - x + box.left, [0, Math.max(0, from.wide * k - s.clientWidth)]), top = within(above + from.y * k - y + box.top, [0, Math.max(0, above + from.high * k - s.clientHeight)]);
      sheet.style.transform = `translate(${s.scrollLeft - left}px, ${s.scrollTop - top}px) scale(${k})`;
    }, { passive: false });
    s.addEventListener('touchend', end, { passive: true });
    s.addEventListener('touchcancel', end, { passive: true });
    // A trackpad does the same with ⌃ and the wheel.
    s.addEventListener('wheel', e => {
      const r = e.ctrlKey && range();
      if (!r) return;
      e.preventDefault();
      const box = sheet.getBoundingClientRect(), n = within(screen.fontSize * Math.exp(-e.deltaY / 100), r);
      if (n !== screen.fontSize) { screen.zoom(n, e.clientX - box.left, e.clientY - box.top, e.clientX, e.clientY); done(n); }
    }, { passive: false });
  }
}

// Fingers and a mouse in a full-screen program (technical-design.md §22.5): pulling at it turns
// the wheel there, a tap is a click. For tabs opened on a device; those of the Mac's windows
// have the Mac's mouse.
export class Hand {
  // on(): the tab takes this. turns(): the page has nothing of its own to scroll through.
  // wheel(lines, cell): up when positive.
  constructor(screen, { on, turns, wheel }) {
    Object.assign(this, { screen, on, turns, wheel, rest: 0, at: null, speed: 0, lines: 0 });
    const s = screen.scroll;
    s.addEventListener('touchstart', e => {
      this.stop();
      const t = e.touches[0];
      this.at = e.touches.length === 1 && this.may() ? { y: t.clientY, time: e.timeStamp, cell: screen.cellAt(t.clientX, t.clientY) ?? { row: 0, column: 0 } } : null;
    }, { passive: true });
    s.addEventListener('touchmove', e => {
      const a = this.at;
      // A selection is being pulled, or the page itself has somewhere to go.
      if (!a || !getSelection().isCollapsed) return;
      const y = e.touches[0].clientY, by = y - a.y, time = Math.max(1, e.timeStamp - a.time);
      if (!by) return;
      a.y = y; a.time = e.timeStamp;
      if (this.room(by)) { this.speed = 0; return; }
      this.speed = this.speed * .6 + by / time * .4;
      this.turn(by, a.cell);
    }, { passive: true });
    const end = e => {
      const a = this.at;
      this.at = null;
      if (!a || e.type === 'touchcancel' || e.timeStamp - a.time > 60 || Math.abs(this.speed) < .25) { this.speed = 0; return; }
      let last = performance.now();
      const swing = now => {
        const ms = Math.min(50, now - last);
        last = now;
        this.turn(this.speed * ms, a.cell);
        // As iOS slows down.
        this.speed *= .998 ** ms;
        this.swinging = Math.abs(this.speed) > .05 && this.may() ? requestAnimationFrame(swing) : 0;
      };
      this.swinging = requestAnimationFrame(swing);
    };
    s.addEventListener('touchend', end, { passive: true });
    s.addEventListener('touchcancel', end, { passive: true });
    s.addEventListener('wheel', e => {
      if (e.ctrlKey || e.metaKey || !this.may()) return;
      const by = -e.deltaY * (e.deltaMode === 1 ? screen.ch : e.deltaMode === 2 ? s.clientHeight : 1);
      if (!by || this.room(by)) return;
      this.turn(by, screen.cellAt(e.clientX, e.clientY) ?? { row: 0, column: 0 });
    }, { passive: true });
  }
  may() { return this.screen.full && this.on() && this.turns(); }
  // With a keyboard on the screen not all of the program is to be seen: to the rest of it first.
  room(by) { const s = this.screen.scroll; return by > 0 ? s.scrollTop > 1 : s.scrollHeight - s.scrollTop - s.clientHeight > 1; }
  stop() { cancelAnimationFrame(this.swinging); this.swinging = 0; this.speed = 0; this.rest = 0; }

  // So many pixels: in whole lines, once per frame.
  turn(by, cell) {
    this.rest += by / this.screen.ch;
    const n = Math.trunc(this.rest);
    if (!n) return;
    this.rest -= n;
    this.lines += n;
    this.sending ??= requestAnimationFrame(() => {
      const lines = this.lines;
      this.sending = null; this.lines = 0;
      if (lines) this.wheel(lines, cell);
    });
  }

  // The program asked for the mouse.
  get clicks() { const m = this.screen.term?.modes.mouseTrackingMode; return this.on() && !!m && m !== 'none'; }
}
