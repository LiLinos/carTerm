// Opened from the home screen while the Mac cannot be reached, the page still comes up and says
// so, or goes on with a server (§23.7). The Mac's own files always win.
const NAME = 'carterm';

self.addEventListener('install', () => self.skipWaiting());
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
    // Not long where the page is used with a server: the Mac may well be off.
    const patience = had && await caches.match('/with-a-server') ? 1000 : 4000;
    const answer = await Promise.race([fresh.catch(() => null), new Promise(done => setTimeout(done, patience))]);
    // 502: Tailscale is there, carTerm is not.
    if (answer && answer.status < 500) { if (first) old = 0; return answer; }
    if (had) old = Date.now();
    return had || answer || fresh;
  })());
});
