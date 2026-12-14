const CACHE = "authplatform-shell-v6";
const SHELL = ["./", "./index.html", "./app.css", "./app.js", "./workos.bundle.js", "./msal.bundle.js", "./vault-crypto.js", "./manifest.json", "./icon.svg", "./icon-180.png"];
self.addEventListener("install", event => {
  event.waitUntil(caches.open(CACHE).then(cache => cache.addAll(SHELL)));
  self.skipWaiting();
});
self.addEventListener("activate", event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(key => key !== CACHE).map(key => caches.delete(key)))));
  self.clients.claim();
});
self.addEventListener("fetch", event => {
  const url = new URL(event.request.url);
  if (url.origin !== self.location.origin || event.request.method !== "GET") return;
  if (url.pathname.includes("/health") || url.pathname.includes("/v1/")) return;
  event.respondWith(caches.match(event.request).then(cached => cached || fetch(event.request)));
});