const CACHE = "authplatform-shell-v7";
const SHELL = ["./", "./index.html", "./app.css", "./app.js", "./workos.bundle.js", "./msal.bundle.js", "./vault-crypto.js", "./manifest.json", "./icon.svg", "./icon-180.png"];
const NETWORK_FIRST = new Set([
  "./",
  "./index.html",
  "./app.css",
  "./app.js",
  "./workos.bundle.js",
  "./msal.bundle.js",
  "./vault-crypto.js",
  "./manifest.json"
]);

self.addEventListener("install", event => {
  event.waitUntil(caches.open(CACHE).then(cache => cache.addAll(SHELL)));
  self.skipWaiting();
});

self.addEventListener("activate", event => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys.filter(key => key !== CACHE).map(key => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", event => {
  const request = event.request;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin || request.method !== "GET") return;
  if (url.pathname.includes("/health") || url.pathname.includes("/v1/")) return;

  const appRoot = self.registration.scope;
  const relativeURL = new URL(url.href);
  const relativePath = "./" + relativeURL.pathname.slice(new URL(appRoot).pathname.length);
  const isAppShell = request.mode === "navigate" || NETWORK_FIRST.has(relativePath);

  if (isAppShell) {
    event.respondWith((async () => {
      const cache = await caches.open(CACHE);
      try {
        const response = await fetch(request, { cache: "no-cache" });
        if (response.ok && response.type === "basic") {
          await cache.put(request, response.clone());
        }
        return response;
      } catch {
        const cached = await caches.match(request);
        if (cached) return cached;
        if (request.mode === "navigate") {
          const fallback = await caches.match("./index.html");
          if (fallback) return fallback;
        }
        return Response.error();
      }
    })());
    return;
  }

  event.respondWith(
    caches.match(request).then(cached => cached || fetch(request).then(response => {
      if (response.ok && response.type === "basic") {
        const copy = response.clone();
        caches.open(CACHE).then(cache => cache.put(request, copy));
      }
      return response;
    }))
  );
});
