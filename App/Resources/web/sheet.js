// What is set on the page (technical-design.md §23.12): a machine; the page itself, the services
// and who may come in are in `settings.js`. A whole page on a phone, a dialog on what is wider.
// The service keeps all of it: on a server its own files, on a Mac carTerm's settings; both
// answer the same questions.
export const el = (tag, name, text) => { const e = document.createElement(tag); if (name) e.className = name; if (text != null) e.textContent = text; return e; };
export const more = () => { const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), p = document.createElementNS('http://www.w3.org/2000/svg', 'path'); s.setAttribute('viewBox', '0 0 8 14'); p.setAttribute('d', 'm1.5 1.5 5 5.5-5 5.5'); s.append(p); return s; };
const cross = () => { const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), p = document.createElementNS('http://www.w3.org/2000/svg', 'path'); s.setAttribute('viewBox', '0 0 10 10'); p.setAttribute('d', 'M1 1l8 8M9 1 1 9'); s.append(p); return s; };
const COLORS = ['red', 'orange', 'yellow', 'green', 'blue', 'purple'], LANG = 'C.UTF-8';

// `user@host:port`, `ssh://…`, or a whole `ssh` command line; null: neither.
export function parse(said) {
  const words = said.trim().replace(/^ssh:\/\//, '').split(/\s+/).filter(Boolean), out = {};
  let at = '';
  if (words[0] === 'ssh') words.shift();
  for (let i = 0; i < words.length; i++) {
    const o = /^-([a-zA-Z])(.*)$/.exec(words[i]);
    if (!o) { at ||= words[i]; continue; }
    // Those that take a word after them; the others are of no use here.
    if (!'bcDEeFIiJLlmOopQRSWw'.includes(o[1])) continue;
    const v = o[2] || words[++i];
    if (o[1] === 'p') out.port = Number(v); else if (o[1] === 'l') out.user = v; else if (o[1] === 'J') out.proxyJump = v;
  }
  at = at.replace(/\/$/, '');
  const i = at.lastIndexOf('@');
  if (i >= 0) { out.user = at.slice(0, i); at = at.slice(i + 1); }
  const m = /^\[([^\]]+)\](?::(\d+))?$/.exec(at) ?? /^([^:]+):(\d+)$/.exec(at);
  if (m) { at = m[1]; if (m[2]) out.port = Number(m[2]); }
  return at && { hostName: at, ...out };
}
const full = h => (h.user ? h.user + '@' : '') + (h.hostName?.includes(':') ? `[${h.hostName}]` : h.hostName ?? '') + (h.port && h.port !== 22 ? ':' + h.port : '');

export class Sheet {
  // page: { ask: a question to the service, words, confirm, sure: one of the page's own dialogs, sign, room, open: a tab on a machine, wide, … }
  constructor(page, dialog) {
    Object.assign(this, { page, el: dialog, stack: [] });
    dialog.tabIndex = -1;
    const head = el('header'), foot = el('footer');
    this.left = el('button', 'l'); this.right = el('button', 'go');
    this.title = el('h2'); this.title.id = 'setting'; this.body = el('div', 'body'); this.wrong = el('p', 'wrong'); this.wrong.setAttribute('role', 'alert');
    this.shut = el('button', 'shut'); this.shut.append(cross()); this.shut.onclick = () => this.close();
    this.bad = el('button', 'bad'); this.no = el('button', '', ''); this.yes = el('button', 'yes');
    head.append(this.left, this.title, this.right, this.shut); foot.append(this.bad, this.no, this.yes);
    dialog.append(head, this.body, this.wrong, foot);
    // Drawn again, or come back to, it stays where it was.
    this.body.addEventListener('scroll', () => { if (this.view) this.view.y = this.body.scrollTop; });
    for (const b of dialog.querySelectorAll('button')) b.type = 'button';
    dialog.addEventListener('cancel', e => { e.preventDefault(); if (this.find?.value && document.activeElement === this.find) { this.find.value = ''; return this.index(); } this.back(); });
    // Return does what the yellow button does, but not while Chinese is being written.
    dialog.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.isComposing && e.target.matches('input') && e.target !== this.find) { e.preventDefault(); if (!this.view.off) this.view.ok?.act(); } });
    // Beside it: closed, where nothing can have been written.
    dialog.addEventListener('mousedown', e => { if (e.target === dialog && page.wide.matches && !this.view.ok) this.close(); });
    // The key for back of a phone: one page of it at a time.
    addEventListener('popstate', () => { if (!this.view || page.wide.matches || history.state?.sheet) return; if (!this.deep) return this.close(true); this.back(); history.pushState({ ...history.state, sheet: true }, ''); });
  }
  get view() { return this.stack.at(-1); }
  // The settings with their pages: first the list of them, which stands beside them where there is room.
  get paged() { return !!this.stack[0]?.paged; }
  get deep() { return this.stack.length > (this.paged && this.page.wide.matches ? 2 : 1); }
  get W() { return this.page.words(); }

  // view: { title, sign, body, ok: { text, act }, bad: { text, act }, dirty: whether something was
  // changed, end: when it is left }
  show(view, instead) {
    if (instead) this.stack.pop()?.end?.();
    this.stack.push(view);
    this.draw();
    if (this.el.open) return;
    // Not its first button: nothing has been chosen yet.
    this.el.showModal(); this.el.focus();
    if (!this.page.wide.matches) history.pushState({ ...history.state, sheet: true }, '');
  }
  draw() {
    const { title, sign, body, ok, bad, off, y } = this.view, { deep, paged, nav } = this, W = this.W;
    this.el.classList.toggle('deep', deep); this.el.classList.toggle('paged', paged);
    if (paged && this.page.wide.matches) { if (nav.parentNode !== this.el) this.el.prepend(nav); } else if (nav?.parentNode === this.el) nav.remove();
    this.shut.title = this.shut.ariaLabel = W.closeIt;
    this.title.replaceChildren(...(sign ? [sign] : []), el('span', '', title));
    this.left.textContent = deep ? (this.view.root ? '‹ ' + this.stack[0].title : W.back) : ok ? W.cancel : W.closeIt; this.left.onclick = () => this.back();
    for (const [b, a] of [[this.right, ok], [this.yes, ok], [this.bad, bad]]) { b.hidden = !a; b.disabled = !!off; if (a) { b.textContent = a.text; b.onclick = a.act; } }
    this.no.textContent = deep ? W.back : ok ? W.cancel : W.closeIt; this.no.onclick = () => this.back();
    this.body.replaceChildren(...body);
    if (bad) { const b = el('button', 'bad line', bad.text); b.onclick = bad.act; this.body.append(b); }
    this.says('');
    this.body.scrollTop = y ?? 0;
  }
  says(s) { this.wrong.textContent = s ?? ''; }
  // Nothing twice while the answer is on its way.
  busy(on) { this.view.off = on; for (const b of [this.right, this.yes, this.bad]) b.disabled = on; }
  back() {
    if (!this.deep) return this.close();
    this.stack.pop().end?.();
    this.draw();
  }
  // What it was opened for has been done: back to the page of the settings that it was opened from, or out.
  done() {
    const i = this.stack.findLastIndex(v => v.root);
    if (i < 0) return this.close();
    while (this.stack.length > i + 1) this.stack.pop().end?.();
    this.draw(); this.again();
  }
  close(gone) {
    if (!this.view) return;
    while (this.stack.length) this.stack.pop().end?.();
    this.el.close();
    if (!gone && !this.page.wide.matches && history.state?.sheet) history.back();
  }
  // In the words of whoever says it: in two languages, in one, or as the name of one of ours.
  why(w) { return Array.isArray(w) ? w[this.page.zh() ? 0 : 1] : this.W.sheet.why[w]?.(this.page.name()) ?? w; }

  // MARK: Its parts

  head(s) { const h = el('h3', '', s); if (s) h.dataset.find = s; return h; }
  note(s, kind) { return el('p', 'note' + (kind ? ' ' + kind : ''), s); }
  row(label, value, end, act) {
    const r = el(act ? 'button' : 'div', 'line'), v = el('div', 'v');
    if (act) { r.type = 'button'; r.onclick = act; }
    if (label) r.append(el('label', '', label));
    v.append(value ?? ''); r.append(v);
    // What the search of the settings finds it by.
    r.dataset.find = label || (v.querySelector('.two')?.firstChild ?? v).textContent;
    if (end) { const e = el('div', 'end'); e.append(...[end].flat()); r.append(e); }
    return r;
  }
  field(label, value, { hint = '', kind, end, id } = {}) {
    const i = el('input'), r = this.row(label, i, end);
    Object.assign(i, { value: value ?? '', placeholder: hint, autocapitalize: 'off', autocomplete: 'off', spellcheck: false, enterKeyHint: 'done' });
    i.setAttribute('autocorrect', 'off');
    if (kind) i.inputMode = kind;
    if (id) i.dataset.id = id;
    i.addEventListener('input', () => this.says(''));
    r.querySelector('label')?.addEventListener('click', () => i.focus());
    r.input = i;
    return r;
  }
  act(text, act, quiet) { const b = el('button', 'do' + (quiet ? ' quiet' : ''), text); b.type = 'button'; b.onclick = act; return b; }
  // One of the colours for the machine's sign, null: that of its name.
  dots(on, act) {
    const box = el('div', 'dots');
    const set = c => { [null, ...COLORS].forEach((k, i) => { const b = box.children[i], is = k === c; b.classList.toggle('on', is); b.ariaChecked = is; }); };
    for (const c of [null, ...COLORS]) {
      const b = el('button', c ?? 'auto'); b.type = 'button'; b.role = 'radio'; b.ariaLabel = this.W.sheet.colors[c ?? 'auto'];
      b.onclick = () => { set(c); act(c); };
      box.append(b);
    }
    set(on ?? null);
    return box;
  }
  // Each as a terminal of it would look. first: what there is instead of one.
  themes(all, on, first, act) {
    const box = el('div', 'themes'), W = this.W.sheet, night = !matchMedia('(prefers-color-scheme: light)').matches;
    const list = [...(first ? [first] : []), ...all];
    for (const t of list) {
      const [back, text, green, blue] = (!night && t.light) || t.colors, b = el('button', t.id === on ? 'on' : ''), l = el('code');
      b.type = 'button'; b.style.background = back; b.style.color = text;
      const g = el('b', '', 'lin@gpu'), d = el('b', '', '~'); g.style.color = green; d.style.color = blue;
      l.append(g, ':', d, '$ ls'); b.append(el('span', '', t.name || W.themes[t.id] || t.id), l); b.dataset.find = b.firstChild.textContent;
      b.onclick = () => { for (const o of box.children) o.classList.toggle('on', o === b); act(t.id); };
      box.append(b);
    }
    return box;
  }
  // A page to choose one from; what: [[value, words]].
  choose(title, what, on, act) {
    const rows = what.map(([v, s]) => { const r = this.row('', s, v === on ? el('i', 'tick') : null, () => { act(v); this.back(); }); return r; });
    this.show({ title, body: [this.head(''), ...rows] });
  }

  // MARK: A machine

  // '': a new one.
  async machine(name) {
    const W = this.W, S = W.sheet, m = await this.page.ask({ t: 'machine', name });
    if (m.why) return this.page.toast(this.why(m.why), 3000);
    const e = m.entry, kind = m.kind, is = {}, f = {};
    // What it is like now, as the fields have it.
    const was = { hostName: e.hostName ?? '', port: e.port ?? '', user: e.user ?? '', alternates: (e.alternates ?? []).join(' '), proxyJump: e.proxyJump ?? '', color: e.color ?? null,
      remoteCommand: e.remoteCommand ?? '', tmuxSession: e.tmuxSession ?? '', remoteLang: e.remoteLang ?? LANG };
    Object.assign(is, was);
    // Its colours are this device's own (§23.14): kept here, and no service hears of them.
    const paints = name ? this.page.theme(name) : null;
    let paint = paints;
    const field = (k, label, o = {}) => { const r = this.field(label, is[k], { id: k, ...o }); f[k] = r.input; r.input.addEventListener('input', () => { is[k] = r.input.value; o.also?.(); }); if (m.locked) r.input.disabled = true; return r; };
    // One that may be chosen from a list instead: [[value, words]].
    const listed = (k, label, all, o = {}) => field(k, label, { ...o, end: all.length > 1 && !m.locked ? this.act(S.pick, () => this.choose(label, all, is[k], v => { is[k] = f[k].value = v; })) : null });
    const jump = () => listed('proxyJump', S.through, [['', S.direct], ...m.others.map(o => [o, o])], { hint: S.direct });
    const start = () => {
      const both = () => { f.remoteCommand.disabled = !!m.locked || !!is.tmuxSession.trim(); };
      const all = m.shells ?? [], rows = [listed('remoteCommand', S.command, all, { hint: all[0]?.[1] ?? S.shell }), ...(all[0] ? [] : [field('tmuxSession', 'tmux', { hint: S.noTmux, also: both })])];
      both();
      return rows;
    };
    const color = () => { const d = this.dots(is.color, c => { is.color = c; red.hidden = c !== 'red'; }), r = this.row(S.color, d), red = this.note(m.locked ? S.locked : this.page.server() ? S.red : S.redMac); if (m.locked) for (const b of d.children) b.disabled = true; red.hidden = is.color !== 'red'; return [r, red]; };
    let called = name;
    const names = (label, hint) => { const r = this.field(label, called, { hint, id: 'name' }); f.name = r.input; r.input.addEventListener('input', () => { called = r.input.value; }); if (m.locked) r.input.disabled = true; return r; };

    const change = () => {
      const set = {};
      for (const k in was) if (is[k] !== was[k]) set[k] = k === 'alternates' ? is[k].split(/[\s,，]+/).filter(Boolean) : k === 'port' ? (is[k] === '' ? null : Number(is[k]) || 0) : typeof is[k] === 'string' ? is[k].trim() : is[k];
      // The address may be written with more than that.
      const a = 'hostName' in set && parse(set.hostName);
      if (a) Object.assign(set, a);
      return set;
    };
    const save = async then => {
      const set = change(), to = called.trim() || (name || full({ ...e, ...set }).replace(/[[\]]/g, ''));
      const painted = () => { if (paint !== paints || to !== name && paints) { this.page.paint(null, name); this.page.paint(paint, to); } };
      if (name && to === name && !Object.keys(set).length) { painted(); return this.done(); }
      if (was.color === 'red' && set.color !== undefined && kind !== 'here' && !await this.page.sure({ title: S.noRed(name), text: S.noRedText, ok: S.noRedDo })) return;
      this.busy(true); this.says('');
      const r = await this.page.ask({ t: 'keep', name: to, ...(name ? { was: name } : {}), set });
      if (this.view) this.busy(false);
      if (r.why) return this.says(this.why(r.why));
      if (name) painted();
      this.done(); then?.(to);
    };

    // A name of a machine that another name has been given to, or colours, count as well.
    const dirty = () => !!Object.keys(change()).length || paint !== paints || called !== name;
    if (!name) {
      // The name follows from the address, until there is one.
      const named = () => { f.name.placeholder = full(parse(is.hostName) ?? {}).replace(/[[\]]/g, '') || S.nameHint; };
      const body = [this.head(''), field('hostName', S.address, { hint: 'user@host:port', kind: 'url', also: named }), names(S.name, S.nameHint), ...color(), this.head(S.ifNeeded), field('alternates', S.others, { hint: S.othersHint }), jump(), ...start()];
      const view = { title: S.addMachine, body, dirty, ok: { text: this.paged ? S.add : S.connect, act: () => (is.hostName.trim() ? save(this.paged ? null : n => this.page.open(n)) : (this.says(S.noAddress), f.hostName.focus())) } };
      this.show(view);
      return f.hostName.focus();
    }

    // Where it is stands in this service's list; else in an ssh config, here or on another machine (§23.14).
    const ours = kind === 'own' && !e.from;
    // One that runs a service of the network leaves the list when that service is removed.
    const stays = this.page.member(e.serviceId);
    const pages = kind === 'here' ? (this.page.server() ? ['look', 'start'] : ['look']) : ['reach', 'look', 'start'];
    let at = pages[0];
    const parts = {
      reach: () => [
        ...(ours ? [
          field('hostName', S.address, { kind: 'url', end: [el('span', '', S.port), (() => { const p = field('port', '', { hint: '22', kind: 'numeric' }).input; p.className = 'port'; return p; })()] }),
          field('alternates', S.others, { hint: S.othersHint }), field('user', S.user, { hint: S.userHint }), jump(),
          ...(e.proxy ? [this.row(S.proxy, S.onMac)] : []), names(S.name),
        ] : [this.row(S.address, m.detail ?? ''), field('alternates', S.others, { hint: S.othersHint }), this.note(S.ofConfig(e.from ?? this.page.name()))]),
        ...(m.locked ? [this.note(S.locked)] : []),
      ],
      look: () => [
        ...(kind === 'here' && this.page.server() ? [names(S.name)] : []), ...color(),
        ...(kind === 'here' ? [] : [this.head(S.theme), this.themes(this.page.themes().slice(1), paint, { ...this.page.themes().find(t => t.id === this.page.theme()), id: null, name: S.asPage }, t => { paint = t; })]),
      ],
      start: () => [...start(), ...(kind === 'here' ? [] : [field('remoteLang', S.lang, { hint: S.noLang })])],
    };
    const seg = () => {
      const s = el('div', 'seg');
      for (const p of pages) { const b = el('button', p === at ? 'on' : '', S.pages[p]); b.type = 'button'; b.onclick = () => { at = p; draw(); }; s.append(b); }
      return s;
    };
    const view = { title: name, sign: this.page.signOf(name), ok: m.locked ? null : { text: W.save, act: () => save() }, dirty, bad: ours && !m.locked && !stays ? { text: S.dropIt, act: () => this.drop(name) } : null };
    const draw = () => { view.body = [...(pages.length > 1 ? [seg()] : [this.head('')]), ...parts[at]()]; if (this.view === view) this.draw(); };
    draw();
    this.show(view);
  }
  // From its settings, or from the menu of its row.
  async drop(name) {
    const S = this.W.sheet;
    if (!await this.page.sure({ title: S.drop(name), text: S.dropText, ok: S.dropDo, bad: true })) return;
    if (this.view) this.busy(true);
    const r = await this.page.ask({ t: 'drop', name });
    if (!this.view) { if (r.why) this.page.toast(this.why(r.why), 3000); return; }
    this.busy(false);
    if (r.why) return this.says(this.why(r.why));
    this.done();
  }
}
