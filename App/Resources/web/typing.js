// What goes from the phone to the Mac (technical-design.md §21.9): a row of keys, and a box in
// which the phone's own keyboard writes.
const icon = (paths, box = 22) => {
  const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  s.setAttribute('viewBox', `0 0 ${box} ${box}`);
  s.append(...paths.map(d => { const p = document.createElementNS('http://www.w3.org/2000/svg', 'path'); p.setAttribute('d', d); return p; }));
  return s;
};
const icons = {
  escape: ['M10.4 3.7a7.6 7.6 0 1 1-6.9 6.9', 'M12 12 4.2 4.2M4 8.8V4h4.8'],
  tab: ['M3 11h13M11.4 6.2l4.8 4.8-4.8 4.8M19.4 5v12'],
  ctrl: ['M5 13.4 11 7l6 6.4'],
  shift: ['M11 3.4 3.4 11.2h4V17.6h7.2v-6.4h4z'],
  arrows: ['M11 1.6v5.2M8.9 3.7 11 1.6l2.1 2.1', 'M11 20.4v-5.2M8.9 18.3l2.1 2.1 2.1-2.1', 'M1.6 11h5.2M3.7 8.9 1.6 11l2.1 2.1', 'M20.4 11h-5.2M18.3 8.9l2.1 2.1-2.1 2.1'],
  enter: ['M18.4 5v5.4a2 2 0 0 1-2 2H4M8.2 8 3.8 12.4l4.4 4.4'],
  paste: ['M8 4.4H6.6a2.2 2.2 0 0 0-2.2 2.2v10.6a2.2 2.2 0 0 0 2.2 2.2h8.8a2.2 2.2 0 0 0 2.2-2.2V6.6a2.2 2.2 0 0 0-2.2-2.2H14', 'M9 2.6h4a1 1 0 0 1 1 1v1a1.4 1.4 0 0 1-1.4 1.4H9.4A1.4 1.4 0 0 1 8 4.6v-1a1 1 0 0 1 1-1z', 'M8 10.6h6M8 14.2h4'],
  // Out of the tmux session, which goes on.
  detach: ['M11 4.2 4.2 12.2h13.6z', 'M4.2 16.8h13.6'],
  keyboard: ['M4 4.6h14a2.2 2.2 0 0 1 2.2 2.2v8.4a2.2 2.2 0 0 1-2.2 2.2H4a2.2 2.2 0 0 1-2.2-2.2V6.8A2.2 2.2 0 0 1 4 4.6z', 'M5.4 8.4h.01M8.2 8.4h.01M11 8.4h.01M13.8 8.4h.01M16.6 8.4h.01M5.4 11.2h.01M8.2 11.2h.01M11 11.2h.01M13.8 11.2h.01M16.6 11.2h.01M7.6 14.2h6.8'],
  down: ['M4 2.6h14a2.2 2.2 0 0 1 2.2 2.2v7.6a2.2 2.2 0 0 1-2.2 2.2H4a2.2 2.2 0 0 1-2.2-2.2V4.8A2.2 2.2 0 0 1 4 2.6z', 'M5.4 6.2h.01M8.2 6.2h.01M11 6.2h.01M13.8 6.2h.01M16.6 6.2h.01M7.6 11h6.8M8.6 17.8l2.4 2 2.4-2'],
  left: ['M18 11H4.4M9.6 5.6 4.2 11l5.4 5.4'], right: ['M4 11h13.6M12.4 5.6l5.4 5.4-5.4 5.4'],
  up: ['M11 18V4.4M5.6 9.6 11 4.2l5.4 5.4'], downward: ['M11 4v13.6M5.6 12.4l5.4 5.4 5.4-5.4'],
  send: ['M11 18V4.4M5 10.2l6-6 6 6'],
  undo: ['M8 4.6 3.8 8.8 8 13', 'M4.2 8.8h8.6a4.6 4.6 0 0 1 0 9.2H9.4'], redo: ['M14 4.6l4.2 4.2L14 13', 'M17.8 8.8H9.2a4.6 4.6 0 0 0 0 9.2h3.4'],
  // The text cursor: put there, and no Return.
  only: ['M7.6 4.4c1.8 0 3.4.6 3.4 2v9.2c0 1.4-1.6 2-3.4 2M14.4 4.4c-1.8 0-3.4.6-3.4 2M14.4 17.6c-1.8 0-3.4-.6-3.4-2M8.8 11h4.4'],
};
// The usual ones first.
const letters = 'CDZRLAEUKWBXOGTNPFJQSVHIYM';
const arrows = ['left', 'down', 'up', 'right'];

// MARK: Keys (also of a file that is being changed)

export function keyOf(name, kind) {
  const b = document.createElement('button');
  if (kind) b.className = kind;
  b.dataset.key = name;
  b.append(icon(icons[name]));
  return b;
}

// At the touch, not when the finger is lifted; `again`: over and over while it stays.
export function press(b, act, again) {
  let timer = 0;
  const end = () => { clearTimeout(timer); b.classList.remove('down'); };
  b.addEventListener('touchstart', e => e.preventDefault(), { passive: false });
  b.addEventListener('pointerdown', e => {
    if (e.button) return;
    b.classList.add('down');
    act();
    if (again) { const more = () => { act(); timer = setTimeout(more, 65); }; timer = setTimeout(more, 380); }
  });
  for (const n of ['pointerup', 'pointercancel', 'pointerleave']) b.addEventListener(n, end);
}

// One key for the four arrows: pulled to a side it is that one, for as long as it is held.
export function drag(b, act, tapped) {
  let from = null, way = '', timer = 0;
  const end = up => {
    clearTimeout(timer);
    b.classList.remove('down');
    if (from && !way && up) tapped();
    from = null; way = '';
  };
  b.addEventListener('touchstart', e => e.preventDefault(), { passive: false });
  b.addEventListener('pointerdown', e => { if (e.button) return; from = { x: e.clientX, y: e.clientY }; way = ''; b.setPointerCapture(e.pointerId); b.classList.add('down'); });
  b.addEventListener('pointermove', e => {
    if (!from) return;
    const x = e.clientX - from.x, y = e.clientY - from.y;
    if (Math.hypot(x, y) < 12) return;
    const now = Math.abs(x) > Math.abs(y) ? (x > 0 ? 'right' : 'left') : (y > 0 ? 'down' : 'up');
    if (now === way) return;
    way = now;
    clearTimeout(timer);
    const more = wait => { act(way); timer = setTimeout(() => more(65), wait); };
    more(380);
  });
  b.addEventListener('pointerup', () => end(true));
  b.addEventListener('pointercancel', () => end(false));
}

export class Typing {
  // say(message): to the Mac, false when there is no line. words(): the page's texts.
  // lost(): the line is dead. moved(): the view has another height. risen(): a keyboard is on the screen.
  constructor({ say, words, wide, lost, moved, risen }) {
    Object.assign(this, { say, words, wide, lost, moved, risen });
    const $ = id => document.getElementById(id);
    this.app = $('app'); this.row = $('keys'); this.strip = $('strip'); this.compose = $('compose'); this.box = $('text'); this.under = $('under');
    this.tab = null; this.drafts = new Map(); this.waiting = new Map(); this.number = 0;
    this.ctrl = this.shift = false;
    this.keys = {};
    for (const k of ['escape', 'tab', 'ctrl', 'shift', 'arrows', 'enter']) this.row.append(this.keys[k] = keyOf(k));
    press(this.keys.escape, () => this.send('escape'));
    press(this.keys.tab, () => this.send('tab'));
    press(this.keys.enter, () => this.send('enter'));
    press(this.keys.ctrl, () => this.light('ctrl', !this.ctrl));
    press(this.keys.shift, () => this.light('shift', !this.shift));
    // Only tapped, it lays out the four.
    drag(this.keys.arrows, way => this.send(way, true), () => this.show(this.strip.dataset.of === 'arrows' ? '' : 'arrows'));
    const gap = document.createElement('span'), paste = keyOf('paste', 'plain'), out = this.keys.detach = keyOf('detach', 'plain'), board = this.keys.keyboard = keyOf('keyboard', 'plain');
    gap.className = 'gap';
    this.row.append(gap, paste, out, board);
    // A click, not the touch: only then does iOS show the keyboard, or hand over the clipboard.
    paste.onclick = () => this.paste();
    // When the finger is lifted: this one takes the program off the screen.
    out.onclick = () => this.detach();
    board.onclick = () => (document.activeElement === this.box ? this.box.blur() : this.write());
    $('send').append(icon(icons.send)); $('only').append(icon(icons.only));
    $('send').onclick = () => { this.put(true); this.stay(); };
    $('only').onclick = () => { this.put(false); this.stay(); };
    // Tapped, these do not take the keyboard away.
    for (const e of [this.under]) e.addEventListener('mousedown', m => { if (m.target !== this.box) m.preventDefault(); });
    this.listen();
    this.viewport();
  }

  light(which, on) {
    this[which] = on;
    this.keys[which].classList.toggle('lit', on);
    if (which === 'ctrl') this.show(on ? 'ctrl' : this.strip.dataset.of === 'ctrl' ? '' : this.strip.dataset.of);
  }

  // Above the keys: the letters that go with ⌃, or the four arrows.
  show(what) {
    const s = this.strip;
    clearTimeout(this.closing);
    if ((s.dataset.of ?? '') === what) return;
    s.dataset.of = what;
    if (what !== 'ctrl' && this.ctrl) { this.ctrl = false; this.keys.ctrl.classList.remove('lit'); }
    this.keys.arrows.classList.toggle('lit', what === 'arrows');
    s.hidden = !what;
    if (what === 'arrows') s.replaceChildren(...arrows.map(n => { const b = keyOf(n === 'down' ? 'downward' : n); press(b, () => this.send(n, true), true); return b; }));
    if (what === 'ctrl') {
      s.replaceChildren(...[...letters].map(c => {
        const b = document.createElement('button');
        b.textContent = c;
        // Not at the touch: that may be the row being pulled along.
        b.onclick = () => this.control(c);
        return b;
      }));
      s.scrollLeft = 0;
    }
    this.moved();
  }

  control(c) {
    this.say({ t: 'key', key: 'ctrl+' + c.toLowerCase() });
    // Often there is a second one: ⌃C ⌃C.
    clearTimeout(this.closing);
    this.closing = setTimeout(() => this.light('ctrl', false), 1600);
  }

  send(name, keeps) {
    const arrow = arrows.includes(name), text = this.box.value;
    let key = name;
    if (this.shift && name !== 'escape') key = 'shift+' + key;
    if (this.ctrl && arrow) key = 'ctrl+' + key;
    // What is written goes first: to be completed, or to be done.
    if (text && (name === 'enter' || key === 'tab')) {
      this.put(key === 'enter');
      if (this.box.value) return;
      if (key === 'enter') return;
    }
    this.say({ t: 'key', key });
    if (this.shift && !keeps) this.light('shift', false);
    if (this.ctrl && !arrow) this.light('ctrl', false);
  }

  detach() { this.say({ t: 'detach', tab: this.tab }); }

  // MARK: The box

  // Opens it with the keyboard; called from a tap.
  write() {
    this.unfold();
    this.box.focus({ preventScroll: true });
  }
  unfold() {
    this.compose.hidden = false;
    // Hidden, it has no height to measure.
    this.grow();
    this.moved();
  }
  stay() { if (!this.away && !this.box.value && document.activeElement !== this.box) this.fold(); }
  fold() {
    if (this.wide.matches || this.box.value || document.activeElement === this.box) return;
    this.compose.hidden = true;
    this.moved();
  }

  grow() {
    const b = this.box;
    b.style.height = 'auto';
    b.style.height = b.scrollHeight ? Math.min(b.scrollHeight, Math.max(21 * 5 + 16, this.app.clientHeight * .4)) + 'px' : '';
    this.compose.classList.toggle('full', !!b.value);
  }

  async paste() {
    let t = '';
    try { t = await navigator.clipboard.readText(); } catch { /* not allowed: by hand, then */ }
    if (!t) return this.write();
    this.settle();
    // Copied lines end with a line end; it would be a second Return.
    this.box.setRangeText(t.replace(/\r?\n$/, ''), this.box.selectionStart, this.box.selectionEnd, 'end');
    this.unfold();
  }

  put(enter) {
    this.settle();
    const text = this.box.value;
    if (!text || !this.post(text, enter, true)) return;
    this.box.value = '';
    this.grow();
    this.moved();
  }
  // keeps: it is not lost when the line is.
  post(text, enter, keeps) {
    const n = ++this.number;
    if (!this.say({ t: 'text', n, text, enter })) return false;
    this.waiting.set(n, keeps ? { text, tab: this.tab } : null);
    setTimeout(() => { if (this.waiting.has(n)) this.lost(); }, 5000);
    return true;
  }
  // Typed straight into the terminal (§21.12), also after the ⌃ on the screen.
  direct(text) { if (this.ctrl && /^[a-z]$/i.test(text)) { this.control(text); this.light('ctrl', false); } else this.post(text, false, false); }
  // An input method in the middle of a word keeps its letters when the box is emptied under it,
  // and what is typed next no longer shows. It starts afresh in another field; back in this
  // one at once, iOS does not notice.
  settle() {
    if (!this.composing) return;
    const other = document.getElementById('aside');
    this.away = true; this.composing = false;
    other.focus({ preventScroll: true });
    setTimeout(() => {
      // A letter typed in between.
      if (other.value) this.box.setRangeText(other.value, this.box.value.length, this.box.value.length, 'end');
      other.value = '';
      if (document.activeElement === other) this.box.focus({ preventScroll: true });
      this.away = false;
      this.grow();
    }, 60);
  }
  // Whether it has arrived.
  answered(n, ok) {
    const w = this.waiting.get(n);
    this.waiting.delete(n);
    if (w && !ok) this.back(w);
  }
  // The line is gone: what nobody has confirmed is in the box again.
  cut() {
    const all = [...this.waiting.values()].filter(Boolean);
    this.waiting.clear();
    all.reverse().forEach(w => this.back(w));
  }
  back({ text, tab }) {
    const join = old => (old ? text + '\n' + old : text);
    if (tab !== this.tab) { this.drafts.set(tab, join(this.drafts.get(tab))); return; }
    this.box.value = join(this.box.value);
    this.unfold();
  }

  listen() {
    const b = this.box;
    b.addEventListener('input', () => { this.grow(); this.moved(); });
    b.addEventListener('focus', () => this.board(true));
    b.addEventListener('blur', () => { if (this.away) return; this.board(false); setTimeout(() => this.fold(), 150); });
    b.addEventListener('compositionstart', () => { this.composing = true; });
    b.addEventListener('compositionend', () => { this.composing = false; });
    b.addEventListener('beforeinput', e => {
      if (!this.ctrl || e.inputType !== 'insertText' || !/^[a-z]$/i.test(e.data ?? '')) return;
      e.preventDefault();
      this.control(e.data);
    });
    b.addEventListener('keydown', e => {
      // 229: the input method is still at it, and takes this Return for itself.
      if (e.isComposing || e.keyCode === 229) return;
      // On the screen's keyboard Return begins a new line, and the button sends; a real one sends.
      if (e.key === 'Enter' && !e.shiftKey && (!b.value || this.app.classList.contains('hard'))) { e.preventDefault(); this.send('enter'); }
      // Nothing here to take away: from the terminal, then.
      else if (e.key === 'Backspace' && !b.value) { e.preventDefault(); this.say({ t: 'key', key: 'backspace' }); }
    });
  }
  board(open) {
    this.keys.keyboard.replaceChildren(icon(icons[open ? 'down' : 'keyboard']));
    this.keys.keyboard.ariaLabel = open ? this.words().hideKeyboard : this.words().keyboard;
  }

  // iOS lays its keyboard over the page: the page makes room itself.
  viewport() {
    const v = window.visualViewport, s = this.app.style;
    if (!v) return;
    const fit = () => {
      const all = document.documentElement.clientHeight, up = all - v.height > 100 && v.scale < 1.01;
      this.app.classList.toggle('up', up);
      s.height = up ? v.height + 'px' : '';
      s.top = up ? v.offsetTop + 'px' : '';
      if (up && v.offsetTop) scrollTo(0, 0);
      if (up) this.risen();
    };
    v.addEventListener('resize', fit);
    v.addEventListener('scroll', fit);
  }

  // MARK: The tab

  // t: as the Mac tells of it; null: none.
  look(t, online) {
    const id = t?.id ?? null;
    if (id !== this.tab) {
      if (this.tab && this.box.value) this.drafts.set(this.tab, this.box.value); else this.drafts.delete(this.tab);
      this.settle();
      this.tab = id;
      this.box.value = this.drafts.get(id) ?? '';
      this.show('');
      this.light('shift', false);
      this.compose.hidden = !this.wide.matches && !this.box.value;
      this.grow();
    }
    if (this.wide.matches && this.compose.hidden) this.unfold();
    const only = !t || !!t.readOnly;
    this.app.classList.toggle('only', only);
    this.app.classList.toggle('over', !only && !!t.over);
    this.app.classList.toggle('offline', !online);
    this.app.classList.toggle('tmux', !!t?.tmux);
    this.box.classList.toggle('secret', !!t?.secret);
    if (only && document.activeElement === this.box) this.box.blur();
  }

  name() {
    const w = this.words();
    for (const [k, b] of Object.entries(this.keys)) b.ariaLabel = w.keys[k] ?? w.keyboard;
    this.row.querySelector('[data-key=paste]').ariaLabel = w.paste;
    document.getElementById('send').ariaLabel = w.send;
    document.getElementById('only').ariaLabel = w.only;
    this.box.placeholder = w.write;
  }
}
