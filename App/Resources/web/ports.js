// What programs of a machine listen on, and a way to those that show something in a browser
// (technical-design.md §22.12): on another device the service leads to each by a door of its own.
// What the machine says is read in `listeners.js`.
import { places } from './listeners.js';
import { place } from './links.js';

const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };
const EVERY = 5000, number = to => to.slice(to.lastIndexOf(':') + 1);
// Safari, and every browser of a phone or a tablet of Apple's, opens a window in the tap itself or
// not at all, also from the home screen; the others also a few seconds later.
const now = 'GestureEvent' in window;

export class Ports {
  // page: as for Files, and { near(link): this browser is on the machine with the service, has(link): it has the cookie that goes to every port there, sure(q), toast(text, time) }.
  // files: whose machine it goes by.
  constructor(page, box) {
    // doors: those that are open; latest: at which numbers; waits: a window is, for its address.
    Object.assign(this, { page, box, files: null, waits: 0 });
    this.text = el('input'); this.form = el('form', 'p-in', this.text); this.rows = el('div', 'rows');
    Object.assign(this.text, { type: 'text', inputMode: 'url', autocapitalize: 'off', autocomplete: 'off', spellcheck: false, enterKeyHint: 'go' });
    box.append(this.form, this.rows);
    this.form.onsubmit = e => { e.preventDefault(); this.typed(); };
    this.rows.addEventListener('pointerdown', () => { this.held = true; });
    for (const n of ['pointerup', 'pointercancel']) addEventListener(n, () => { this.held = false; });
    this.clear();
  }
  get seen() { return this.page.state.side === 'ports' && !!this.files?.seen; }
  // Nothing is known of a machine.
  clear() {
    clearTimeout(this.next); this.next = 0; this.turn = (this.turn ?? 0) + 1; this.asks = this.held = false;
    this.host = undefined; this.doors = []; this.latest = this.served = []; this.forget();
  }
  forget() { this.out = this.list = this.why = this.tag = null; this.draw(); }

  // Whenever anything may have changed: another machine, the view shown again.
  look() {
    if (!this.seen) { clearTimeout(this.next); this.next = 0; return; }
    const { host, of } = this.files;
    if (of !== this.page.service()) return;
    if (host !== this.host) { this.host = host; this.forget(); this.load(); } else if (!this.next && !this.asks) this.load();
  }
  async load() {
    const turn = ++this.turn, slow = setTimeout(() => this.box.classList.add('slow'), this.list ? 3000 : 300), from = performance.now();
    clearTimeout(this.next); this.next = 0; this.asks = true;
    const r = await this.page.ask({ t: 'ports', host: this.host ?? undefined, tag: this.tag ?? undefined });
    clearTimeout(slow);
    if (turn !== this.turn) return;
    this.asks = false; this.box.classList.remove('slow');
    // A finger is on it; no answer this once.
    if (!r.same && !this.held && !(this.list && ['none', 'away'].includes(r.why))) {
      this.why = r.why ?? null; this.tag = r.tag ?? null; this.out = r.why ? null : r.out ?? ''; this.served = this.latest;
      this.draw();
    }
    this.next = this.seen ? setTimeout(() => this.load(), Math.max(EVERY, 20 * (performance.now() - from))) : 0;
  }
  // By the service, whenever one is opened or closed.
  // What the list was read with still counts until it is read again.
  told({ list, served = [] }) { this.doors = list; this.latest = served; this.served = [...this.served, ...served]; this.draw(); }

  // MARK: What is done

  door(host, to) { return this.doors.find(d => (d.host ?? null) === (host ?? null) && d.to === to); }
  // Where this browser finds it without asking anybody, or ''.
  at(host, to, l = this.page.service()) { return !host && this.page.near(l) ? 'http://' + to : (this.page.has(l) && l === this.page.service() && this.door(host, to)?.url) || ''; }
  // host: null: the service's own machine. In the tap itself.
  async visit(host, to, path = '/', l = this.page.service()) {
    const W = this.page.words(), P = W.ports, known = this.at(host, to, l);
    if (known) return void open(known + path, '_blank', 'noopener');
    if (this.page.closedAt(l, host)) return this.page.toast(W.why.red(), 2500);
    const w = now ? open('', '_blank') : null, late = w ? 0 : setTimeout(() => this.page.toast(W.opening), 300);
    if (w) { w.document.title = to; const b = w.document.body.style; b.font = '16px -apple-system, sans-serif'; b.margin = '40px 24px'; b.color = '#888'; w.document.body.textContent = W.opening; w.document.documentElement.style.colorScheme = 'light dark'; }
    this.waits++;
    const r = await l.question({ t: 'port', host: host ?? undefined, to, do: 'open', path }, 30000);
    this.waits--;
    clearTimeout(late); this.page.toast('');
    if (r.url) {
      const go = () => { const n = open(r.url, '_blank'); if (n) n.opener = null; return n; };
      if (w && !w.closed) { w.opener = null; w.location.replace(r.url); } else if (!navigator.userActivation?.isActive || !go()) this.page.sure({ title: P.ready(to), ok: P.open, act: go });
      return;
    }
    w?.close();
    const { mac } = l, said = { box: P.box, many: P.many, way: P.way(mac, r.way?.why) }[r.why];
    this.page.toast(said ?? this.page.troubleAt(l, r.why, host), 4000);
  }
  async stop(d) {
    const r = await this.page.ask({ t: 'port', host: d.host ?? undefined, to: d.to, do: 'stop' }, 10000);
    if (r.why) this.page.toast(this.page.trouble(r.why, d.host), 2500);
  }
  typed() {
    const s = this.text.value.trim(), P = this.page.words().ports, at = place(s);
    if (!s) return;
    if (!at) return this.page.toast(/^https:/i.test(s) ? P.secure : P.bad, 3000);
    this.text.value = ''; this.text.blur();
    this.visit(this.host ?? null, at.to, at.path);
  }

  // MARK: How it looks

  draw() {
    this.list = this.out === null ? null : places(this.out, this.host ? [] : this.served);
    const P = this.page.words().ports, { mac } = this.page.state, red = this.page.closed(this.host), rows = [], list = this.list ?? [], y = this.rows.scrollTop;
    this.text.placeholder = this.text.ariaLabel = P.address; this.form.hidden = red;
    const mine = d => (d.host ?? null) === (this.host ?? null);
    for (const d of [...this.doors].sort((a, b) => mine(b) - mine(a) || number(a.to) - number(b.to)))
      rows.push(this.row(d.host ?? null, { ...d, name: mine(d) && list.find(l => l.to === d.to)?.name, isPage: true }, mine(d) ? (this.page.near(this.page.service()) ? P.isNear : P.isOpen) : P.on(d.host ?? mac), d));
    if (this.why) rows.push(this.trouble());
    for (const l of list) if (!this.door(this.host, l.to)) rows.push(this.row(this.host ?? null, l, l.name && !l.to.startsWith('localhost:') ? l.to : ''));
    if (this.list && !rows.length) rows.push(el('p', 'empty', P.none));
    this.rows.replaceChildren(...rows);
    this.rows.scrollTop = y;
  }
  row(host, { to, name, isPage }, sub, door) {
    const P = this.page.words().ports, can = isPage && !this.page.closed(host), known = can && this.at(host, to);
    const a = el(can ? 'a' : 'div', 'n', el('span', 'num', number(to)), el('div', 'w', el('div', '', name || to), ...(sub ? [el('p', door ? 'on' : '', sub)] : []))), b = el('div', 'p' + (isPage ? '' : ' dimmed'), a);
    if (!can) return b;
    // As a link it can be copied, too.
    if (known) { a.href = known + '/'; a.target = '_blank'; a.rel = 'noopener'; } else { a.role = 'button'; a.tabIndex = 0; a.onclick = () => this.visit(host, to); }
    const act = el('button', 'act', door ? P.stop : P.open);
    act.onclick = door ? () => { act.disabled = true; this.stop(door); } : () => this.visit(host, to);
    b.append(act);
    return b;
  }
  trouble() {
    const W = this.page.words(), off = this.why === 'connect' && this.host, b = el('button', 'act', off ? W.connect(this.host) : W.retry);
    b.onclick = () => { if (off) this.page.connect(this.host); else this.load(); };
    return el('div', 'trouble', el('p', '', this.page.trouble(this.why, this.host)), ...(off && this.page.closed(this.host) ? [] : [b]));
  }
}
