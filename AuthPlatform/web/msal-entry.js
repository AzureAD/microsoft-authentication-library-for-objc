import { PublicClientApplication, BrowserCacheLocation } from "@azure/msal-browser";

// MSAL uses in-memory token caching. AuthPlatform persists only its own server-issued
// session in page memory; no Microsoft token is written to localStorage.
window.AuthPlatformMSAL = Object.freeze({
  createClient: config => new PublicClientApplication({
    auth: config,
    cache: { cacheLocation: BrowserCacheLocation.MemoryStorage, storeAuthStateInCookie: false },
    system: { allowRedirectInIframe: false }
  })
});
