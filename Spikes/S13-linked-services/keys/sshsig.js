// S13, item 1: a device's key in the browser, and signatures that OpenSSH's `ssh-keygen -Y`
// takes and makes (PROTOCOL.sshsig). ECDSA P-256: the one kind both sides have had for years.
const KIND = 'ecdsa-sha2-nistp256', CURVE = 'nistp256', ALG = { name: 'ECDSA', namedCurve: 'P-256' }, SIGN = { name: 'ECDSA', hash: 'SHA-256' }
const text = s => new TextEncoder().encode(s)
const b64 = b => btoa(String.fromCharCode(...b)), un64 = s => Uint8Array.from(atob(s), c => c.charCodeAt(0))
const cat = (...p) => { const o = new Uint8Array(p.reduce((n, x) => n + x.length, 0)); let at = 0; for (const x of p) { o.set(x, at); at += x.length }; return o }
const u32 = n => new Uint8Array([n >>> 24, n >>> 16, n >>> 8, n])
const str = b => cat(u32(b.length), typeof b === 'string' ? text(b) : b)
// A number as ssh writes it: no leading zeros, and one zero byte in front if its first bit is set.
const mpint = b => { let i = 0; while (i < b.length - 1 && b[i] === 0) i++; b = b.subarray(i); return str(b[0] & 0x80 ? cat([0], b) : b) }
const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i])

class Reader {
  constructor(b) { this.b = b; this.at = 0 }
  take(n) { if (this.at + n > this.b.length) throw new Error('short'); return this.b.subarray(this.at, this.at += n) }
  u32() { const b = this.take(4); return (b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]) >>> 0 }
  str() { return this.take(this.u32()) }
  get done() { return this.at === this.b.length }
}

// The pair stays in the browser's own store; the private half cannot be read out by any page.
const store = () => new Promise((ok, no) => { const r = indexedDB.open('carterm-key', 1); r.onupgradeneeded = () => r.result.createObjectStore('k'); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error) })
const tx = async (mode, f) => { const db = await store(); try { return await new Promise((ok, no) => { const t = db.transaction('k', mode), q = f(t.objectStore('k')); t.oncomplete = () => ok(q.result); t.onabort = t.onerror = () => no(t.error) }) } finally { db.close() } }
export async function pair() {
  let p = await tx('readonly', s => s.get('pair')), made = false
  if (!p) {
    p = await crypto.subtle.generateKey(ALG, false, ['sign', 'verify'])
    await tx('readwrite', s => s.put(p, 'pair'))
    made = true
  }
  return { ...p, made, blob: blob(new Uint8Array(await crypto.subtle.exportKey('raw', p.publicKey))) }
}
export const forget = () => tx('readwrite', s => s.delete('pair'))

const blob = q => cat(str(KIND), str(CURVE), str(q))
// As in authorized_keys and allowed_signers.
export const line = blob => `${KIND} ${b64(blob)}`
const signed = async (namespace, hash, message) => cat(text('SSHSIG'), str(namespace), str(''), str(hash), str(new Uint8Array(await crypto.subtle.digest(hash === 'sha256' ? 'SHA-256' : 'SHA-512', message))))

export async function sign(pair, namespace, message) {
  const rs = new Uint8Array(await crypto.subtle.sign(SIGN, pair.privateKey, await signed(namespace, 'sha512', message)))
  const sig = cat(str(KIND), str(cat(mpint(rs.subarray(0, 32)), mpint(rs.subarray(32)))))
  const all = b64(cat(text('SSHSIG'), u32(1), str(pair.blob), str(namespace), str(''), str('sha512'), str(sig)))
  return `-----BEGIN SSH SIGNATURE-----\n${all.match(/.{1,70}/g).join('\n')}\n-----END SSH SIGNATURE-----\n`
}

// Whose it is: the line of its key, if it is a good signature of `message` for `namespace`.
export async function signer(armoured, namespace, message) {
  try {
    const m = /^-----BEGIN SSH SIGNATURE-----\n([A-Za-z0-9+/=\s]+)-----END SSH SIGNATURE-----\s*$/.exec(armoured)
    const r = new Reader(un64(m[1].replace(/\s/g, '')))
    if (!same(r.take(6), text('SSHSIG')) || r.u32() !== 1) return null
    const key = r.str(), ns = new TextDecoder().decode(r.str()); r.str()
    const hash = new TextDecoder().decode(r.str()), sig = new Reader(r.str())
    if (!r.done || ns !== namespace || !['sha256', 'sha512'].includes(hash)) return null
    const k = new Reader(key)
    if (!same(k.str(), text(KIND)) || !same(k.str(), text(CURVE))) return null
    const q = k.str()
    if (!k.done || !same(sig.str(), text(KIND))) return null
    const two = new Reader(sig.str()), rs = new Uint8Array(64)
    for (const at of [0, 32]) {
      let n = two.str(); while (n.length > 32 && n[0] === 0) n = n.subarray(1)
      if (n.length > 32) return null
      rs.set(n, at + 32 - n.length)
    }
    if (!two.done || !sig.done) return null
    const pub = await crypto.subtle.importKey('raw', q, ALG, true, ['verify'])
    return await crypto.subtle.verify(SIGN, pub, rs, await signed(namespace, hash, message)) ? line(key) : null
  } catch { return null }
}
