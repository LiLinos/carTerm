// What is set on the page (technical-design.md §23.12): a machine, the page itself, and who may
// come in. A whole page on a phone, a dialog on what is wider. The service keeps all of it: on a
// server its own files, on a Mac carTerm's settings; both answer the same questions.
const el = (tag, name, text) => { const e = document.createElement(tag); if (name) e.className = name; if (text != null) e.textContent = text; return e; };
const more = () => { const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), p = document.createElementNS('http://www.w3.org/2000/svg', 'path'); s.setAttribute('viewBox', '0 0 8 14'); p.setAttribute('d', 'm1.5 1.5 5 5.5-5 5.5'); s.append(p); return s; };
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
    this.bad = el('button', 'bad'); this.no = el('button', '', ''); this.yes = el('button', 'yes');
    head.append(this.left, this.title, this.right); foot.append(this.bad, this.no, this.yes);
    dialog.append(head, this.body, this.wrong, foot);
    // Drawn again, or come back to, it stays where it was.
    this.body.addEventListener('scroll', () => { if (this.view) this.view.y = this.body.scrollTop; });
    for (const b of dialog.querySelectorAll('button')) b.type = 'button';
    dialog.addEventListener('cancel', e => { e.preventDefault(); this.back(); });
    // Return does what the yellow button does, but not while Chinese is being written.
    dialog.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.isComposing && e.target.matches('input')) { e.preventDefault(); if (!this.view.off) this.view.ok?.act(); } });
    // Beside it: closed, where nothing can have been written.
    dialog.addEventListener('mousedown', e => { if (e.target === dialog && page.wide.matches && !this.view.ok) this.close(); });
    addEventListener('popstate', () => { if (this.view && !page.wide.matches && !history.state?.sheet) this.close(true); });
  }
  get view() { return this.stack.at(-1); }
  get W() { return this.page.words(); }

  // view: { title, sign, body, ok: { text, act }, bad: { text, act }, end: when it is left }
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
    const { title, sign, body, ok, bad, off, y } = this.view, deep = this.stack.length > 1, W = this.W;
    this.el.classList.toggle('deep', deep);
    this.title.replaceChildren(...(sign ? [sign] : []), title);
    this.left.textContent = deep ? W.back : ok ? W.cancel : W.closeIt; this.left.onclick = () => this.back();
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
    if (this.stack.length < 2) return this.close();
    this.stack.pop().end?.();
    this.draw();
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

  head(s) { return el('h3', '', s); }
  note(s, kind) { return el('p', 'note' + (kind ? ' ' + kind : ''), s); }
  row(label, value, end, act) {
    const r = el(act ? 'button' : 'div', 'line'), v = el('div', 'v');
    if (act) { r.type = 'button'; r.onclick = act; }
    if (label) r.append(el('label', '', label));
    v.append(value ?? ''); r.append(v);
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
      l.append(g, ':', d, '$ ls'); b.append(el('span', '', t.name || W.themes[t.id] || t.id), l);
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
      if (name && to === name && !Object.keys(set).length) { painted(); return this.close(); }
      if (was.color === 'red' && set.color !== undefined && kind !== 'here' && !await this.page.sure({ title: S.noRed(name), text: S.noRedText, ok: S.noRedDo })) return;
      this.busy(true); this.says('');
      const r = await this.page.ask({ t: 'keep', name: to, ...(name ? { was: name } : {}), set });
      if (this.view) this.busy(false);
      if (r.why) return this.says(this.why(r.why));
      if (name) painted();
      this.close(); then?.(to);
    };

    if (!name) {
      // The name follows from the address, until there is one.
      const named = () => { f.name.placeholder = full(parse(is.hostName) ?? {}).replace(/[[\]]/g, '') || S.nameHint; };
      const body = [this.head(''), field('hostName', S.address, { hint: 'user@host:port', kind: 'url', also: named }), names(S.name, S.nameHint), ...color(), this.head(S.ifNeeded), field('alternates', S.others, { hint: S.othersHint }), jump(), ...start()];
      const view = { title: S.addMachine, body, ok: { text: S.connect, act: () => (is.hostName.trim() ? save(n => this.page.open(n)) : (this.says(S.noAddress), f.hostName.focus())) } };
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
    const drop = async () => {
      if (!await this.page.sure({ title: S.drop(name), text: S.dropText, ok: S.dropDo, bad: true })) return;
      this.busy(true);
      const r = await this.page.ask({ t: 'drop', name });
      if (this.view) this.busy(false);
      if (r.why) return this.says(this.why(r.why));
      this.close();
    };
    const view = { title: name, sign: this.page.signOf(name), ok: m.locked ? null : { text: W.save, act: () => save() }, bad: ours && !m.locked && !stays ? { text: S.dropIt, act: drop } : null };
    const draw = () => { view.body = [...(pages.length > 1 ? [seg()] : [this.head('')]), ...parts[at]()]; if (this.view === view) this.draw(); };
    draw();
    this.show(view);
  }

  // MARK: The page itself

  async settings() {
    const s = await this.page.ask({ t: 'settings' }), view = {};
    // That of this device alone, whatever the service says.
    const speech = () => {
      const S = this.W.sheet, lang = this.page.lang(), langs = [['', S.asDevice], ['zh', '中文'], ['en', 'English']];
      return this.row(S.language, langs.find(l => l[0] === lang)[1], more(), () => this.choose(S.language, langs, lang, l => { if (l !== lang) { this.page.speak(l); draw(s); } }));
    };
    const draw = s => {
      const S = this.W.sheet;
      view.title = S.settings;
      // The colours are this device's own (§23.14), whatever the service says.
      const themes = this.page.themes(), on = this.page.theme(), named = themes.find(t => t.id === on)?.name || S.themes[on] || '';
      const look = [this.head(S.look), this.row(S.theme, named, more(), () => this.show({ title: S.theme, body: [this.head(''), this.themes(themes, on, null, t => { this.page.paint(t); draw(s); })] })), speech()];
      if (s.why) { view.body = [...look, this.note(this.why(s.why))]; return; }
      const device = d => this.row('', d.name, [d.me ? S.thisOne : d.here ? S.connected : this.page.when(d.seen), this.act(S.part, () => this.part(d, again), true)]);
      view.body = [
        ...look,
        this.head(S.devices), ...s.devices.sort((a, b) => b.me - a.me || b.here - a.here || b.seen - a.seen).map(device), ...(s.macs ?? []).map(m => this.row('', m.name, this.page.when(m.seen))), this.row('', el('span', 'do', S.pairNew), null, () => this.pair(s.devices.length)),
        this.head(this.W.hub), this.row(S.runsOn, s.name, S.sessions(s.sessions)), this.version(s),
      ];
      view.bad = s.server ? { text: S.stopIt, act: () => this.stop(s) } : null;
      if (this.view === view) this.draw();
    };
    const again = async () => { const n = await this.page.ask({ t: 'settings' }); if (!n.why) draw(n); };
    view.again = again;
    draw(s);
    this.show(view);
  }
  async part(d, again) {
    const S = this.W.sheet;
    if (!await this.page.sure({ title: S.partTitle(d.name), text: d.me ? S.partMe : S.partText, ok: S.part, bad: true })) return;
    const r = await this.page.ask({ t: 'set', what: 'part', value: d.id });
    if (d.me) return this.close();
    if (r.why) this.says(this.why(r.why)); else again();
  }
  // Digits for another device, until it has used them.
  async pair(had) {
    const S = this.W.sheet, r = await this.page.ask({ t: 'set', what: 'code' });
    if (r.why || !r.digits) return this.says(this.why(r.why ?? 'none'));
    const digits = el('output', 'digits', r.digits.slice(0, 3) + ' ' + r.digits.slice(3)), where = r.url ? [this.note(S.openThere), el('p', 'where', r.url), this.note(S.enterThere)] : [this.note(S.noWay)];
    let timer = 0;
    const view = { title: S.pairNew.replace('…', ''), body: [...where, digits, this.note(S.fiveMinutes)], end: () => { clearInterval(timer); this.page.ask({ t: 'set', what: 'code', value: 'end' }); } };
    this.show(view);
    const began = Date.now();
    timer = setInterval(async () => {
      if (Date.now() - began > 300000 && this.view === view) return this.back();
      const s = await this.page.ask({ t: 'settings' });
      if (this.view !== view || !(s.devices?.length > had)) return;
      this.back(); this.view?.again?.();
    }, 2000);
  }
  version(s) {
    const S = this.W.sheet, row = this.row(S.version, s.version), end = el('div', 'end'), lang = this.page.zh() ? 'zh' : 'en';
    row.append(end);
    if (!s.server) return row;
    const put = (...what) => end.replaceChildren(...what);
    const fetch = async v => {
      put(S.updating(v));
      this.page.updating(true);
      const r = await this.page.ask({ t: 'set', what: 'update', value: lang }, 600000);
      // Mostly nobody answers: the page begins anew once the new one is there.
      if (!r.why) return this.page.renewed();
      this.page.updating(false); put(this.act(S.update, () => fetch(v))); this.says(this.why(r.why));
    };
    const check = async () => {
      this.says(''); put(S.checking);
      const r = await this.page.ask({ t: 'set', what: 'check', value: lang }, 60000);
      if (r.why) { put(this.act(S.check, check)); return this.says(this.why(r.why)); }
      put(...(r.new ? [S.isNew(r.new), this.act(S.update, () => fetch(r.new))] : [S.newest]));
    };
    put(this.act(S.check, check));
    return row;
  }
  async stop(s) {
    const S = this.W.sheet;
    if (!await this.page.sure({ title: S.stopTitle(s.name), text: S.stopText(s.sessions), ok: S.stopDo, bad: true })) return;
    this.busy(true);
    const r = await this.page.ask({ t: 'set', what: 'stop' });
    if (this.view) this.busy(false);
    if (r.why) return this.says(this.why(r.why));
    this.close(); this.page.stopped(s.name);
  }
}
