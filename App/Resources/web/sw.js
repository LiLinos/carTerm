// Opened from the home screen while the Mac cannot be reached, the page still comes up and says
// so. The Mac's own files always win.
const NAME = 'carterm';

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin || url.pathname.startsWith('/api/') || url.pathname === '/ws') return;
  e.respondWith((async () => {
    const cache = await caches.open(NAME);
    const late = new Promise(done => setTimeout(done, 4000));
    const fresh = fetch(e.request).then(async r => {
      if (r.ok) await cache.put(e.request, r.clone());
      return r;
    });
    fresh.catch(() => {});
    const first = await Promise.race([fresh.catch(() => null), late]);
    // 502: Tailscale is there, carTerm is not.
    if (first && first.status < 500) return first;
    return (await cache.match(e.request)) || first || fresh;
  })());
});
