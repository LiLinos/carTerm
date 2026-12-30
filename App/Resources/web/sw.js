// Opened from the home screen while its machine cannot be reached, the page still comes up and
// says so (§23.11). The machine's own files always win.
const NAME = 'carterm';

// What the page is made of is kept from the first time on: that one was loaded without this.
self.addEventListener('install', e => {
  self.skipWaiting();
  e.waitUntil((async () => {
    const c = await caches.open(NAME), page = await fetch('/');
    const parts = [...(await page.clone().text()).matchAll(/(?:href|src)="(\/[^"]+)"/g)].map(m => m[1]);
    await Promise.all([c.put('/', page), c.addAll([...new Set(parts)])]);
  })().catch(() => {}));
});
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

// All the files of a page are of the same age: where the first came from, and when.
let old = 0;
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin || url.pathname.startsWith('/api/') || url.pathname === '/ws') return;
  const fresh = fetch(e.request).then(async r => {
    if (r.ok) await (await caches.open(NAME)).put(e.request, r.clone());
    return r;
  });
  e.waitUntil(fresh.catch(() => {}));
  e.respondWith((async () => {
    const had = await (await caches.open(NAME)).match(e.request), first = e.request.mode === 'navigate';
    if (had && !first && Date.now() - old < 20000) return had;
    const answer = await Promise.race([fresh.catch(() => null), new Promise(done => setTimeout(done, 4000))]);
    // 502: Tailscale is there, carTerm is not.
    if (answer && answer.status < 500) { if (first) old = 0; return answer; }
    if (had) old = Date.now();
    return had || answer || fresh;
  })());
});
