// One service of the network (technical-design.md §23.14), and this page's line to it. The one
// that the page is from (`home`) says which others there are; to those the page connects by
// itself, with a pass that each gives it for its key (`keys.js`). Every line has its own limits
// and its own retries: a service that does not answer holds up nothing of the others.
import { sign, signed } from './keys.js';

const hex = n => [...crypto.getRandomValues(new Uint8Array(n))].map(b => b.toString(16).padStart(2, '0')).join('');
// Of all of them: an answer is found by its number alone.
let asked = 0;

export class Link {
  // its: another service, as the list of members has it: { id, name, url, key, mark }.
  // on: what the page does with what happens here: heard(l, m, life), bytes(l, b, life), hello(l, m),
  // changed(l), lost(l), stranger(l, session), secret(), own(), records().
  constructor(on, its) {
    this.on = on;
    Object.assign(this, { id: '', name: '', url: '', key: '', mark: null, system: '' }, its, { home: !its });
    // What it keeps and what it says of itself.
    this.tabs = []; this.hosts = []; this.mac = this.name; this.server = false; this.doors = null;
    // lost: it has not answered for a while. since: when its line was cut. why: it does not let this device in.
    this.online = false; this.lost = false; this.latency = null; this.since = 0; this.why = '';
    // peer: what the service knows this page by, also after its line was cut: it goes on from the
    // `got`th message then (§23.8). life: another one, and nothing of the one before counts.
    this.peer = ''; this.got = 0; this.life = 0;
    this.ws = null; this.last = null; this.silent = 0; this.tries = 0; this.retry = 0; this.pinger = 0; this.order = Promise.resolve();
    this.sent = 0; this.number = 0; this.lastHeard = 0; this.settled = 0;
    this.questions = new Map();
    this.pass = ''; this.entering = false;
  }
  get base() { return this.url || location.origin; }
  // What a page gives a service along to be known: at home the cookie does it, but for a page at
  // `localhost` (§23.12); elsewhere the pass.
  get secret() { return this.home ? this.on.secret() : this.pass; }
  get auth() { const s = this.secret; return s ? { headers: { Authorization: 'Bearer ' + s } } : {}; }
  say(m) { if (this.ws?.readyState !== 1) return false; this.ws.send(JSON.stringify(m)); return true; }

  connect() {
    clearTimeout(this.retry);
    // One without an address is reached by nobody.
    if (document.hidden || this.gone || (this.ws && this.ws.readyState < 2) || !(this.home || this.url)) return;
    if (!this.home && !this.pass) return void this.enter();
    // A computer that is off refuses nothing, it only never answers.
    this.silent ||= setTimeout(() => { this.lost = true; this.on.changed(this); }, 8000);
    // A page can say nothing else to a server when it opens a line.
    const s = this.ws = new WebSocket(this.base.replace(/^http/, 'ws') + '/ws' + (this.peer && `?peer=${this.peer}&got=${this.got}`), this.secret ? ['carterm', this.secret] : []);
    this.last = s;
    s.binaryType = 'arraybuffer';
    // A phone that has just woken may wait long for an old network.
    const patience = setTimeout(() => s.readyState === 0 && s.close(), 6000);
    s.onopen = () => {
      clearTimeout(patience); this.answered();
      Object.assign(this, { tries: 0, online: true, lost: false, since: 0, why: '', lastHeard: performance.now() });
      this.ping(); clearInterval(this.pinger); this.pinger = setInterval(() => this.ping(), 5000);
      this.on.changed(this);
    };
    s.onmessage = m => {
      if (s !== this.ws) return;
      this.lastHeard = performance.now();
      const said = typeof m.data === 'string' && JSON.parse(m.data), life = this.life;
      if (said.t === 'hello') return this.on.hello(this, said);
      this.got++;
      if (said) return this.on.heard(this, said, life);
      const b = new Uint8Array(m.data);
      this.order = this.order.then(() => { if (life === this.life) return this.on.bytes(this, b, () => life === this.life); }).catch(e => console.error(e));
    };
    s.onclose = async () => {
      clearTimeout(patience);
      if (s !== this.ws) return;
      this.ws = null; this.online = false; this.latency = null; clearInterval(this.pinger);
      this.since ||= Date.now();
      this.on.lost(this);
      if (document.hidden || this.gone) return;
      // Not let in any more? Refused and unreachable look the same from here.
      const known = await this.session();
      if (s !== this.last) return;
      if (known && !known.paired) {
        if (this.home) return this.on.stranger(this, known);
        // Its passes are gone with the service that gave them: another one.
        this.pass = '';
      }
      this.again();
      this.on.changed(this);
    };
  }
  // Later, and later each time: the one it is from at most every 8 s, another one every 30 s.
  again() {
    clearTimeout(this.retry);
    this.retry = setTimeout(() => this.connect(), Math.min(this.home ? 8000 : 30000, 300 * 2 ** this.tries++));
  }
  answered() { clearTimeout(this.silent); this.silent = 0; }
  // A browser waits long for the other end to agree that the line is closed.
  cut() { const s = this.ws; s?.close(); s?.onclose?.(); }
  // Closed on purpose: it does not come back by itself.
  part() {
    clearInterval(this.pinger); clearTimeout(this.retry); this.answered();
    const s = this.ws; this.ws = null; this.online = false; s?.close();
    this.on.lost(this);
  }
  ping() {
    // Nothing heard since the last but one: this connection is dead, whatever the browser thinks.
    if (this.sent && performance.now() - this.lastHeard > 11000) return this.cut();
    this.sent = performance.now(); this.say({ t: 'ping', n: ++this.number, got: this.got });
  }
  async session() {
    try {
      const a = await fetch(this.base + '/api/session', { ...this.auth, cache: 'no-store', signal: AbortSignal.timeout?.(6000) });
      return a.ok ? await a.json() : null;
    } catch { return null; }
  }

  // Both show who they are (`link.rs` in the service): each signs what the other asks, with the
  // other's key in it. Then the service gives a pass that is good there until it ends.
  async enter() {
    if (this.entering) return;
    this.entering = true;
    this.silent ||= setTimeout(() => { this.lost = true; this.on.changed(this); }, 8000);
    this.since ||= Date.now();
    const post = async (what, body) => { const a = await fetch(this.base + what, { method: 'POST', body: JSON.stringify(body), cache: 'no-store', signal: AbortSignal.timeout?.(8000) }); return { ...await a.json().catch(() => ({})), status: a.status }; };
    try {
      const mine = await this.on.own(), nonce = hex(16);
      if (!mine) throw new Error('nokey');
      const g = await post('/api/greet', { key: mine.line, nonce });
      // Somebody else answers at its address.
      if (g.key !== this.key || !await signed(g.key, `carterm-link greet\n${nonce}\n${mine.line}\n${g.key}\n`, g.sig)) throw new Error(g.status === 200 ? 'other' : 'closed');
      const p = await post('/api/pass', { key: mine.line, nonce: g.nonce, sig: await sign(mine, `carterm-link pass\n${g.nonce}\n${g.key}\n${mine.line}\n`), records: this.on.records() });
      if (!p.pass) throw new Error(p.error ?? 'closed');
      this.pass = p.pass; this.why = '';
    } catch (e) {
      // away: nobody answers there; closed: it answers, and not us (it has not heard of this
      // device yet, or is in no network any more); removed, nokey: nothing more to try.
      this.why = e instanceof TypeError || e?.name === 'TimeoutError' || e?.name === 'AbortError' ? 'away' : e.message;
    }
    this.entering = false;
    if (this.gone) return;
    if (this.pass) return this.connect();
    if (!['removed', 'nokey'].includes(this.why)) this.again();
    this.on.changed(this);
  }

  // What a service is asked. Not answered when the line is cut, it is asked again: each may be
  // asked twice. once: it changes something, and is not asked twice; whether it was done, who
  // asked has to see.
  question(m, patience = 40000, once = false) {
    return new Promise(done => {
      const n = ++asked, q = { m: { ...m, n }, once, wait: 0, end: r => { clearTimeout(q.wait); this.questions.delete(n); done(r); } };
      q.wait = setTimeout(() => q.end({ why: this.online ? 'none' : 'away' }), patience);
      this.questions.set(n, q);
      if (!this.say(q.m) && once) q.end({ why: 'away' });
    });
  }
  answer(m) { this.questions.get(m.n)?.end(m); }
  askAgain() {
    // What was answered meanwhile comes now.
    for (const q of this.questions.values()) if (q.once) { clearTimeout(q.wait); q.wait = setTimeout(() => q.end({ why: 'none' }), 3000); } else this.say(q.m);
  }
  // It is no service of the network any more.
  end() {
    this.gone = true; this.part();
    for (const q of [...this.questions.values()]) q.end({ why: 'away' });
  }
}
