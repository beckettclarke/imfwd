const SHELL = [
  '/', '/index.html', '/setup.html', '/style.css', '/reader.css',
  '/app.js', '/thread.js', '/contacts.js', '/setup.js', '/account.js', '/theme.js', '/manifest.json',
  '/icon.svg?flight', '/apple-touch-icon.png', '/symbols.svg',
  '/dm-sans.woff2', '/newsreader-italic.woff2', '/flight.webp',
];
const VERSION = 'imforward-fast-threads';

self.addEventListener('install', (event) => {
  const files = SHELL.map((url) => new Request(url, { cache: 'reload' }));
  event.waitUntil(caches.open(VERSION).then((cache) => cache.addAll(files)));
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((keys) => Promise.all(
      keys.filter((key) => key !== VERSION).map((key) => caches.delete(key))
    ))
  );
});

// App shell from cache, message data always from the network so a thread that
// was synced while the Chromebook was offline never sticks at a stale version.
self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== 'GET' || url.origin !== location.origin) return;

  const isShell = SHELL.includes(url.pathname) || SHELL.includes(url.pathname + url.search)
    || url.pathname.endsWith('.css')
    || url.pathname.endsWith('.js');

  if (!isShell) return;

  event.respondWith(
    caches.match(event.request).then((cached) => cached ?? fetch(event.request))
  );
});
