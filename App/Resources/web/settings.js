// The settings (technical-design.md §16.1, §23.15): a page for each kind, called and ordered as
// on the Mac, with a search above. On a phone the list of them comes first, and each is a page of
// its own; on what is wider the list stays at the left.
import { Sheet, el, more } from './sheet.js';

const older = (a, b) => { const [x, y] = [a, b].map(v => v.split('.').map(Number)); for (let i = 0; i < 3; i++) if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) < (y[i] || 0); return false; };

const alike = body => body.map(e => e.outerHTML).join();

export class Settings extends Sheet {
  // page: as for a Sheet, and what this device has chosen (size, view, numbers, hidden, remotes:
  // each says what it is, and sets it), machines(), and the services (§23.14): services(), and of
  // one of them called, markOf, how, version, deeds.
  constructor(page, dialog) {
    super(page, dialog);
    this.nav = el('nav'); this.find = el('input', 'seek'); this.list = el('div', 'pages');
    Object.assign(this.find, { type: 'search', enterKeyHint: 'go', autocapitalize: 'off', autocomplete: 'off', spellcheck: false });
    this.find.oninput = () => this.index();
    this.find.onkeydown = e => { if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); this.list.querySelector('button')?.click(); } };
    this.nav.append(this.find, this.list);
    page.wide.addEventListener('change', () => { if (!this.paged) return; if (page.wide.matches && this.stack.length < 2) this.stack.push(this.its(this.at ?? 'look')); this.index(); this.draw(); });
  }
  get ids() { return ['general', 'look', 'terminal', 'files', ...(this.page.computer ? ['keys'] : []), 'machines', 'services', 'web']; }

  settings(at) {
    if (this.view) return;
    this.said = null; this.find.value = '';
    this.stack = [{ title: this.W.sheet.settings, body: [this.nav], paged: true }];
    const first = at ?? (this.page.wide.matches ? this.at ?? 'look' : null);
    this.show(first ? this.its(first) : this.stack.pop());
    this.index();
    this.load();
  }
  // What only the service that this page is from can say: who may come in, and its version.
  async load() { const s = await this.page.ask({ t: 'settings' }); if (!this.paged) return; this.said = s; this.again(); }

  its(id) { const body = this.parts(id); this.at = id; return { id, root: true, title: this.W.sheet.sections[id], body, like: alike(body) }; }
  again() {
    const v = this.stack[1];
    if (this.paged) this.stack[0].title = this.W.sheet.settings;
    // Drawn anew only when something is another: a click may be on its way.
    const body = v?.root ? this.parts(v.id) : [], like = alike(body);
    if (v?.root && like !== v.like) { Object.assign(v, { title: this.W.sheet.sections[v.id], body, like }); if (this.view === v) this.draw(); }
    this.index();
  }
  // The machines or the services are others now. Not while something is being written.
  changed() { if (this.paged) this.again(); }
  async open(id, lit) {
    if (this.stack.length > 2 && this.view.dirty?.() && !await this.page.sure({ title: this.page.words().discard(this.view.title), ok: this.W.throwAway })) return;
    while (this.stack.length > 1) this.stack.pop().end?.();
    this.show(this.its(id));
    this.index();
    const e = lit == null ? null : this.body.querySelectorAll('[data-find]')[lit];
    if (!e) return;
    e.scrollIntoView({ block: 'center' });
    e.classList.add('lit'); e.addEventListener('animationend', () => e.classList.remove('lit'), { once: true });
  }

  // The names of the pages, each with how it stands; or what was found.
  index() {
    const { W, page } = this, S = W.sheet, q = this.find.value.trim().toLowerCase(), now = this.stack[1]?.id;
    this.find.placeholder = this.find.ariaLabel = W.find;
    if (!q) {
      this.names ??= this.ids.map(id => {
        const b = el('button', id === 'machines' ? 'gap' : '');
        b.type = 'button'; b.onclick = () => { if (id !== this.stack[1]?.id || this.stack.length > 2) this.open(id); };
        b.append(el('span'), el('i'), more());
        return [id, b];
      });
      for (const [id, b] of this.names) {
        const [says, kind] = [this.state(id)].flat(), [name, i] = b.children;
        b.classList.toggle('on', id === now && page.wide.matches);
        name.textContent = S.sections[id]; i.textContent = says; i.className = kind ?? '';
      }
      if (this.list.firstChild !== this.names[0][1]) this.list.replaceChildren(...this.names.map(n => n[1]));
      return;
    }
    const words = q.split(/\s+/), has = s => words.every(w => s.toLowerCase().includes(w));
    const found = this.ids.flatMap(id => {
      const box = el('div'); box.append(...this.parts(id));
      return [...(has(S.sections[id]) ? [[id, null, S.sections[id]]] : []), ...[...box.querySelectorAll('[data-find]')].flatMap((e, i) => (has(e.dataset.find) ? [[id, i, e.dataset.find]] : []))];
    });
    // The pages themselves first.
    found.sort((a, b) => (a[1] === null ? 0 : 1) - (b[1] === null ? 0 : 1));
    this.list.replaceChildren(...found.slice(0, 40).map(([id, i, s]) => {
      const b = el('button', 'found'), t = el('span', '', s);
      b.type = 'button'; b.onclick = () => this.open(id, i);
      if (i !== null) t.append(el('small', '', S.sections[id]));
      b.append(t);
      return b;
    }), ...(found.length ? [] : [this.note(W.nothing)]));
  }
  state(id) {
    const { W, page, said } = this, S = W.sheet, off = page.services().filter(l => page.how(l).off).length;
    return {
      general: () => this.langs().find(l => l[0] === page.lang())[1],
      look: () => `${this.called(page.theme())} · ${page.size()}`,
      terminal: () => (page.view() === 'fold' ? W.fold : W.likeMac),
      machines: () => S.count(page.machines().length),
      services: () => (off ? [W.awayFew(off), 'bad'] : S.count(page.services().length)),
      web: () => (said?.devices ? S.devicesOf(said.devices.length) : ''),
    }[id]?.() ?? '';
  }
  langs() { return [['', this.W.sheet.asDevice], ['zh', '中文'], ['en', 'English']]; }
  called(theme) { const t = this.page.themes().find(t => t.id === theme); return t?.name || this.W.sheet.themes[theme] || theme; }

  // MARK: Parts that are used on several pages

  // One of a few: [[value, words]].
  oneOf(title, all, on, act) { return [this.head(title), ...all.map(([v, s]) => this.row('', s, v === on ? el('i', 'tick') : null, () => { act(v); this.again(); }))]; }
  toggle(label, on, act) {
    const box = el('input'), r = this.row('', label, box);
    Object.assign(box, { type: 'checkbox', checked: on, ariaLabel: label });
    r.classList.add('may'); r.onclick = e => { if (e.target !== box) box.checked = !box.checked; act(box.checked); };
    return r;
  }
  add(text, act) { return this.row('', el('span', 'do', text), null, act); }
  signed(mark, value, end, act) { const r = this.row('', value, end, act), s = el('span', 'sign'); s.append(mark); r.prepend(s); return r; }

  // MARK: The pages

  parts(id) {
    const { W, page } = this, S = W.sheet, s = this.said;
    switch (id) {
      case 'general': return this.oneOf(S.language, this.langs(), page.lang(), l => page.speak(l));
      case 'look': {
        const n = el('b', '', page.size()), step = d => { const b = el('button', '', d < 0 ? '−' : '+'); b.type = 'button'; b.ariaLabel = `${W.size} ${d < 0 ? '−' : '+'}`; b.onclick = () => { page.size(page.size() + d); n.textContent = page.size(); this.index(); }; return b; };
        const size = el('div', 'size'); size.append(step(-1), n, step(1));
        const own = page.machines().filter(h => !h.here && page.theme(h.name));
        return [
          this.head(S.theme), this.themes(page.themes(), page.theme(), null, t => { page.paint(t); this.again(); }), this.row(W.size, '', size),
          this.head(S.someOwn), ...own.map(h => this.signed(page.sign(h), h.name, [this.called(page.theme(h.name)), more()], () => this.look(h))), this.add(S.addOne, () => this.looks()),
        ];
      }
      case 'terminal': return [...this.oneOf(W.width, [['fold', W.fold], ['mac', W.likeMac]], page.view(), v => page.view(v)), ...(page.computer ? [this.head(''), this.toggle(W.numbers, page.numbers(), v => page.numbers(v))] : [])];
      case 'files': return [this.head(''), this.toggle(W.hidden, page.hidden(), v => page.hidden(v)), this.toggle(W.git.showRemotes, page.remotes(), v => page.remotes(v))];
      case 'keys': {
        const C = 'Ctrl+', CS = 'Ctrl+Shift+';
        return [this.head(''), ...[[W.add, CS + 'T'], [W.takeOut, CS + 'W'], [S.nextTab, C + 'Tab'], [S.lastTab, CS + 'Tab'], [S.nthTab, CS + '1…9'], [W.list, CS + 'B'], [W.find, CS + 'F'], [W.right, CS + 'D'], [W.down, CS + 'E'], [S.otherPart, CS + '← → ↑ ↓'], [S.copyIt, page.apple ? '⌘C' : CS + 'C']].map(([t, k]) => this.row('', t, el('kbd', '', k)))];
      }
      case 'machines': return [this.head(''), ...page.machines().map(h => this.signed(page.sign(h), h.name, h.here ? '' : h.readOnly ? W.readOnly : page.whereIs(h), () => this.machine(h.name))), this.add(S.addMachine + '…', () => this.machine(''))];
      case 'services': {
        const all = page.services(), newest = all.map(l => this.version(l)).filter(Boolean).reduce((a, b) => (older(a, b) ? b : a), '0');
        return [this.head(''), ...all.map(l => {
          const how = page.how(l), v = this.version(l), name = el('span', 'two', page.called(l)), is = el('span', v && older(v, newest) ? 'bad' : '', v);
          name.append(el('small', how.off ? 'bad' : '', how.says));
          return this.signed(page.sign({ ...page.markOf(l), hollow: how.off }), name, [is, more()], () => this.service(l));
        }), this.add(W.addService, () => page.addService())];
      }
      default: {
        if (!s) return [];
        if (s.why) return [this.head(''), this.note(this.why(s.why))];
        const device = d => this.row('', d.name, [d.me ? S.thisOne : d.here ? S.connected : page.when(d.seen), this.act(S.part, () => this.part(d), true)]);
        return [this.head(S.devices), ...[...s.devices].sort((a, b) => b.me - a.me || b.here - a.here || b.seen - a.seen).map(device), ...(s.macs ?? []).map(m => this.row('', m.name, page.when(m.seen))), this.add(S.pairNew, () => this.pair(s.devices.length))];
      }
    }
  }
  version(l) { return (l.home ? this.said?.version : null) ?? this.page.version(l) ?? ''; }

  // Which machine is to look otherwise; then how.
  looks() {
    const { page } = this, S = this.W.sheet;
    this.show({ title: S.someOwn, body: [this.head(''), ...page.machines().filter(h => !h.here && !page.theme(h.name)).map(h => this.signed(page.sign(h), h.name, more(), () => this.look(h)))] });
  }
  look(h) {
    const { page } = this, S = this.W.sheet;
    this.show({ title: h.name, sign: page.sign(h), body: [this.head(''), this.themes(page.themes().slice(1), page.theme(h.name), { ...page.themes().find(t => t.id === page.theme()), id: null, name: S.asPage }, t => { page.paint(t, h.name); this.done(); })] });
  }

  // One of the services: how it is, its version, and what can be done with it.
  async service(l) {
    const { page } = this, view = { title: page.called(l), sign: page.sign({ ...page.markOf(l), hollow: page.how(l).off }) };
    let s = l.home ? this.said : null;
    const draw = () => {
      const S = this.W.sheet, how = page.how(l), v = s?.version ?? this.version(l), deeds = page.deeds(l), leaves = deeds.find(d => d[0] === this.W.remove);
      view.body = [
        this.head(''), this.row(S.status, how.says), ...(v ? [this.release(l, { ...s, version: v }, async () => { s = await ask({ t: 'settings' }); draw(); })] : []),
        this.head(''), ...deeds.filter(d => d !== leaves).map(([text, act]) => this.add(text, act)),
      ];
      view.bad = leaves ? { text: leaves[0], act: leaves[1] } : l.home && s?.server ? { text: S.stopIt, act: () => this.stop(s) } : null;
      if (this.view === view) this.draw();
    };
    const ask = (m, patience) => l.question(m, patience);
    draw();
    this.show(view);
    if (!s && l.online) { const r = await ask({ t: 'settings' }); if (!r.why) { s = r; draw(); } }
  }
  // Its version, and a newer one. A Mac's comes with its carTerm.
  release(l, s, again) {
    const S = this.W.sheet, row = this.row(S.version, s.version), end = el('div', 'end'), value = this.page.zh() ? 'zh' : 'en';
    row.append(end);
    if (!s.server || !l.online) return row;
    const put = (...what) => end.replaceChildren(...what);
    const fetch = async v => {
      this.says(''); put(S.updating(v));
      if (l.home) this.page.updating(true);
      const r = await l.question({ t: 'set', what: 'update', value }, 600000);
      // Of the one that this page is from mostly nobody answers: the page begins anew once the
      // new one is there. Another one is asked again when it is back, and has nothing to do then.
      if (!r.why) return l.home ? this.page.renewed() : again();
      if (l.home) this.page.updating(false);
      put(this.act(S.update, () => fetch(v))); this.says(this.why(r.why));
    };
    const check = async () => {
      this.says(''); put(S.checking);
      const r = await l.question({ t: 'set', what: 'check', value }, 60000);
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

  // MARK: Who may come in

  async part(d) {
    const S = this.W.sheet;
    if (!await this.page.sure({ title: S.partTitle(d.name), text: d.me ? S.partMe : S.partText, ok: S.part, bad: true })) return;
    const r = await this.page.ask({ t: 'set', what: 'part', value: d.id });
    if (d.me) return this.close();
    if (r.why) this.says(this.why(r.why)); else this.load();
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
      this.said = s; this.done();
    }, 2000);
  }
}
