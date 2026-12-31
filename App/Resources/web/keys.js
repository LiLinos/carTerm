// This device's own key (technical-design.md §23.14), and signatures as OpenSSH's `ssh-keygen -Y`
// makes and takes them (PROTOCOL.sshsig): the services of the network know a device by it, and
// the device knows them by theirs. ECDSA P-256: the one kind that browsers and OpenSSH both have.
const KIND = 'ecdsa-sha2-nistp256', CURVE = 'nistp256', SPACE = 'carterm-link', ALG = { name: 'ECDSA', namedCurve: 'P-256' }, SIGN = { name: 'ECDSA', hash: 'SHA-256' };
const text = s => new TextEncoder().encode(s);
const b64 = b => btoa(String.fromCharCode(...b)), un64 = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));
const cat = (...p) => { const o = new Uint8Array(p.reduce((n, x) => n + x.length, 0)); let at = 0; for (const x of p) { o.set(x, at); at += x.length; } return o; };
const u32 = n => new Uint8Array([n >>> 24, n >>> 16, n >>> 8, n]);
const str = b => cat(u32(b.length), typeof b === 'string' ? text(b) : b);
// A number as ssh writes it: no leading zeros, and one zero byte in front if its first bit is set.
const mpint = b => { let i = 0; while (i < b.length - 1 && b[i] === 0) i++; b = b.subarray(i); return str(b[0] & 0x80 ? cat([0], b) : b); };
const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);

class Reader {
  constructor(b) { this.b = b; this.at = 0; }
  take(n) { if (this.at + n > this.b.length) throw new Error('short'); return this.b.subarray(this.at, this.at += n); }
  u32() { const b = this.take(4); return (b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]) >>> 0; }
  str() { return this.take(this.u32()); }
  get done() { return this.at === this.b.length; }
}

// The pair stays in the browser's own store; the private half cannot be read out by any page.
const store = () => new Promise((ok, no) => { const r = indexedDB.open('carterm-key', 1); r.onupgradeneeded = () => r.result.createObjectStore('k'); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
const tx = async (mode, f) => { const db = await store(); try { return await new Promise((ok, no) => { const t = db.transaction('k', mode), q = f(t.objectStore('k')); t.oncomplete = () => ok(q.result); t.onabort = t.onerror = () => no(t.error); }); } finally { db.close(); } };

const blob = q => cat(str(KIND), str(CURVE), str(q));
// The pair of this device, made the first time; `line`: the public half as in authorized_keys.
// Throws where a browser has no such thing: a page that did not come over https.
export async function pair() {
  let p = await tx('readonly', s => s.get('pair'));
  if (!p) {
    p = await crypto.subtle.generateKey(ALG, false, ['sign', 'verify']);
    await tx('readwrite', s => s.put(p, 'pair'));
  }
  const its = blob(new Uint8Array(await crypto.subtle.exportKey('raw', p.publicKey)));
  return { privateKey: p.privateKey, blob: its, line: `${KIND} ${b64(its)}` };
}

const said = async (hash, message) => cat(text('SSHSIG'), str(SPACE), str(''), str(hash), str(new Uint8Array(await crypto.subtle.digest(hash === 'sha256' ? 'SHA-256' : 'SHA-512', text(message)))));

// The signature of that text with this device's key, in one line.
export async function sign(pair, message) {
  const rs = new Uint8Array(await crypto.subtle.sign(SIGN, pair.privateKey, await said('sha512', message)));
  const sig = cat(str(KIND), str(cat(mpint(rs.subarray(0, 32)), mpint(rs.subarray(32)))));
  return b64(cat(text('SSHSIG'), u32(1), str(pair.blob), str(SPACE), str(''), str('sha512'), str(sig)));
}

// Whether `sig` is the signature of that text by the one with that key (its line).
export async function signed(key, message, sig) {
  try {
    const r = new Reader(un64(String(sig).replace(/\s/g, '')));
    if (!same(r.take(6), text('SSHSIG')) || r.u32() !== 1) return false;
    const its = r.str(), space = new TextDecoder().decode(r.str()); r.str();
    const hash = new TextDecoder().decode(r.str()), s = new Reader(r.str());
    if (!r.done || space !== SPACE || !['sha256', 'sha512'].includes(hash) || `${KIND} ${b64(its)}` !== String(key).trim().split(' ').slice(0, 2).join(' ')) return false;
    const k = new Reader(its);
    if (!same(k.str(), text(KIND)) || !same(k.str(), text(CURVE))) return false;
    const q = k.str();
    if (!k.done || !same(s.str(), text(KIND))) return false;
    const two = new Reader(s.str()), rs = new Uint8Array(64);
    for (const at of [0, 32]) {
      let n = two.str(); while (n.length > 32 && n[0] === 0) n = n.subarray(1);
      if (n.length > 32) return false;
      rs.set(n, at + 32 - n.length);
    }
    if (!two.done || !s.done) return false;
    return await crypto.subtle.verify(SIGN, await crypto.subtle.importKey('raw', q, ALG, true, ['verify']), rs, await said(hash, message));
  } catch { return false; }
}
