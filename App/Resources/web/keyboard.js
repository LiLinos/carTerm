// A real keyboard (technical-design.md §21.12): what is typed goes straight into the terminal.
// By way of a field at the cursor that nobody sees: input methods need one, and show their
// letters in it.
const names = { Enter: 'enter', Escape: 'escape', Tab: 'tab', Backspace: 'backspace', Delete: 'delete', Insert: 'insert', Home: 'home', End: 'end',
  PageUp: 'pageup', PageDown: 'pagedown', ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };

// The Mac's name for a key with its modifiers; '': text; null: not for the terminal.
// Copying and pasting are left to the browser: ⌘ on Apple's systems, elsewhere Ctrl V, and Ctrl C
// with something selected, as in the terminals there.
export function named(e, apple, selected) {
  const { key, ctrlKey: ctrl, altKey: alt, shiftKey: shift } = e, graph = e.getModifierState?.('AltGraph');
  if (e.metaKey) return null;
  const k = names[key] ?? (/^F([1-9]|10)$/.test(key) ? key.toLowerCase() : '');
  // The browser's tabs; the window.
  if (k && (ctrl && k === 'tab' || alt && k === 'f4')) return null;
  if (k) return (ctrl ? 'ctrl+' : '') + (alt ? 'alt+' : '') + (shift ? 'shift+' : '') + k;
  if (key.length !== 1) return null;
  if (ctrl && !graph && (!alt || apple)) {
    // By its place where the layout has no Latin letters.
    const c = /^[ -~]$/.test(key) ? key.toLowerCase() : /^Key[A-Z]$/.test(e.code) ? e.code[3].toLowerCase() : '';
    if (shift || !apple && (c === 'v' || c === 'c' && selected)) return null;
    // Many an iPad keyboard has no Escape: ^[ is the same.
    return c === ' ' ? 'ctrl+space' : c === '[' ? 'escape' : /^[a-z\]\\/]$/.test(c) ? 'ctrl+' + c : null;
  }
  return alt && !graph && !apple && /^[!-~]$/.test(key) ? 'alt+' + key : '';
}

// An iPhone or iPad, whatever it says it is.
export const touched = navigator.maxTouchPoints > 1 && /Mac|iPhone|iPad/.test(navigator.platform);
// It has a mouse, and is no iPad: that says so too once it has a trackpad.
export const computer = matchMedia('(hover: hover) and (pointer: fine)').matches && !touched;

export class Keyboard {
  // may(): there is a terminal to type in. key, text, paste: to it. kept: what this browser remembers.
  constructor({ screen, may, key, text, paste, kept }) {
    Object.assign(this, { screen, may, key, text, paste, kept });
    const f = this.field = document.getElementById('direct');
    this.app = document.getElementById('app');
    this.apple = /Mac|iPhone|iPad/.test(navigator.platform);
    // A computer has one; on a tablet it shows with the first key, and is expected from then on.
    this.computer = computer;
    this.found(this.computer || kept.get('hard', false));
    document.addEventListener('keydown', e => this.down(e));
    document.addEventListener('keyup', e => { this.held = e.ctrlKey; });
    document.addEventListener('click', e => { if (!e.target.closest('input, textarea, dialog, #under') && getSelection().isCollapsed) this.take(); });
    document.addEventListener('close', () => this.take(), true);
    f.addEventListener('input', e => (e.isComposing ? this.place() : this.flush()));
    f.addEventListener('compositionstart', () => { f.className = 'composing'; this.place(); });
    f.addEventListener('compositionend', () => { f.className = ''; setTimeout(() => this.flush()); });
    f.addEventListener('paste', e => { e.preventDefault(); const t = e.clipboardData.getData('text/plain'); if (t) this.paste(t); });
    f.addEventListener('focus', () => { this.app.classList.add('direct'); this.place(); });
    f.addEventListener('blur', () => { this.app.classList.remove('direct'); this.flush(); });
    // Copied, it is no longer selected: the next Ctrl C is for the program.
    document.addEventListener('copy', () => { if (this.is && !this.apple) setTimeout(() => getSelection().removeAllRanges()); });
    // Ctrl W deletes a word in a shell, and closes the page in a browser that keeps it to itself.
    addEventListener('beforeunload', e => { if (this.held && !this.apple && this.app.classList.contains('direct')) e.preventDefault(); });
  }

  // Another terminal of the page is typed in.
  to(screen) {
    if (screen === this.screen) return;
    const here = document.activeElement === this.field;
    this.screen = screen;
    screen.scroll.append(this.field);
    if (here) this.field.focus({ preventScroll: true });
  }
  found(is) { this.is = is; this.app.classList.toggle('hard', is); this.kept.set('hard', is); }
  // A keyboard came up on the screen: the real one, if there was any, has been taken away.
  gone() {
    if (this.computer) return;
    this.found(false);
    if (document.activeElement === this.field) this.field.blur();
  }
  take() { if (this.is && this.may() && document.activeElement !== this.field) this.field.focus({ preventScroll: true }); }

  down(e) {
    this.held = e.ctrlKey;
    const here = e.target === this.field;
    if (!here && (document.querySelector('dialog[open]') || e.target.closest?.('input, textarea'))) {
      // Keys that an iPad's keyboard on the screen does not have; its Shift comes here too.
      if (/^(Control|Alt|Meta|Arrow.*)$/.test(e.key)) this.found(true);
      return;
    }
    if (e.isComposing) return;
    // No keyboard on a screen types while nothing is being written in.
    if (!this.is) this.found(true);
    if (!this.may()) return;
    if (e.shiftKey && !e.ctrlKey && /^Page/.test(e.key)) { e.preventDefault(); this.screen.page(e.key === 'PageUp' ? -1 : 1); return; }
    if (!this.apple && e.ctrlKey && e.shiftKey && e.code === 'KeyC') { e.preventDefault(); document.execCommand('copy'); return; }
    const k = named(e, this.apple, !getSelection().isCollapsed);
    if (/^(Dead|Compose)$/.test(e.key)) this.accent = true;
    // Pasted, it comes to the field.
    if (k === null && e.code === 'KeyV') this.take();
    if (k === null) return;
    // Text comes by the field where an input method is at work, or an accent went before. The rest is
    // sent as it is: iOS loses letters right after the field was chosen, and neither it nor macOS
    // has any for a key held down.
    const accent = this.accent; this.accent = false;
    if (!k && here && !e.repeat && (accent || e.keyCode === 229 || !/^[ -~]$/.test(e.key))) return;
    e.preventDefault();
    this.take();
    if (k) this.key(k); else this.text(e.key);
  }

  flush() {
    const t = this.field.value;
    if (this.field.className || !t) return;
    this.field.value = '';
    this.text(t);
  }

  // At the cursor: where an input method shows its letters, and its list.
  place() {
    const f = this.field, at = document.activeElement === f && this.screen.spot();
    if (!at) return;
    const s = f.style, room = this.screen.scroll.clientWidth;
    s.fontSize = this.screen.fontSize + 'px'; s.lineHeight = s.height = this.screen.ch + 'px';
    s.width = '1px';
    const w = f.className ? Math.min(f.scrollWidth + 4, room) : 1;
    s.width = w + 'px'; s.top = at.y + 'px'; s.left = Math.max(0, Math.min(at.x, this.screen.scroll.scrollLeft + room - w)) + 'px';
  }
}
