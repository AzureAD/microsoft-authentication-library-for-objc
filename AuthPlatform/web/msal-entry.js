import { PublicClientApplication, BrowserCacheLocation } from "@azure/msal-browser";

// Redirect-based MSAL flows need a tab-scoped cache across navigation to Microsoft
// and back. The redirect handler clears this temporary MSAL cache after token exchange;
// AuthPlatform's own server-issued session remains page-memory only.
window.AuthPlatformMSAL = Object.freeze({
  createClient: config => new PublicClientApplication({
    auth: config,
    cache: { cacheLocation: BrowserCacheLocation.SessionStorage, storeAuthStateInCookie: false },
    system: { allowRedirectInIframe: false }
  })
});
