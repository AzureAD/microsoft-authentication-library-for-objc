const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve(__dirname, "..");
const read = (name) => fs.readFileSync(path.join(root, name), "utf8");

test("PWA entry point references files that exist", () => {
  const html = read("index.html");
  for (const asset of ["./manifest.json", "./icon.svg", "./icon-180.png", "./app.css", "./workos.bundle.js", "./msal.bundle.js", "./vault-crypto.js", "./app.js"]) {
    assert.ok(fs.existsSync(path.join(root, asset.slice(2))), `missing asset: ${asset}`);
    assert.ok(html.includes(asset), `index.html does not reference ${asset}`);
  }
  assert.ok(html.includes('name="apple-mobile-web-app-capable"'));
  assert.ok(html.includes('rel="apple-touch-icon"'));
});

test("authentication controls have matching DOM elements", () => {
  const html = read("index.html");
  const js = read("app.js");
  const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map((match) => match[1]));
  const referenced = [...js.matchAll(/\$\("([^"]+)"\)/g)].map((match) => match[1]);
  const missing = [...new Set(referenced)].filter((id) => !ids.has(id));
  assert.deepEqual(missing, []);
});

test("browser client references the expected server authentication routes", () => {
  const js = read("app.js");
  for (const route of [
    "/v1/auth/register", "/v1/auth/login", "/v1/auth/verification/request",
    "/v1/auth/verify-email", "/v1/auth/password/forgot", "/v1/auth/password/reset",
    "/v1/auth/refresh", "/v1/auth/logout", "/v1/users/me",
    "/v1/passkeys/registration/options", "/v1/passkeys/registration/verify",
    "/v1/passkeys/authentication/options", "/v1/passkeys/authentication/verify",
    "/v1/devices/binding/challenge", "/v1/devices/binding/verify", "/v1/devices",
    "/v1/auth/workos/exchange", "/oauth/device/approve", "/oauth/device/deny"
  ]) assert.ok(js.includes(route), `missing client route: ${route}`);
});

test("tokens stay out of persistent storage while the device key is stored separately", () => {
  const js = read("app.js");
  const worker = read("sw.js");
  for (const forbidden of ["localStorage", "sessionStorage"]) {
    assert.ok(!js.includes(forbidden), `persistent token storage API found: ${forbidden}`);
  }
  assert.ok(js.includes("indexedDB.open(DEVICE_DB"));
  assert.ok(js.includes("privateKey"));
  assert.ok(js.includes('namedCurve:"P-256"},false,["sign","verify"]'));
  assert.ok(js.includes('credentials:"omit"'));
  assert.ok(worker.includes("/v1/"));
  assert.ok(worker.includes("/health"));
  assert.ok(worker.includes('request.method !== "GET"'));
});

test("device-bound sessions sign authenticated requests and support enrollment/revocation", () => {
  const js = read("app.js");
  const html = read("index.html");
  const routes = read("../Server/Sources/App/routes.swift");
  const migration = read("../Server/Sources/App/Migrations/AddDeviceBindings.swift");
  assert.ok(js.includes("X-AuthPlatform-Device-Signature"));
  assert.ok(js.includes("crypto.subtle.sign"));
  assert.ok(js.includes('generateKey({name:"ECDSA",namedCurve:"P-256"},false,["sign","verify"])'),
    "the browser private key must be generated non-extractable");
  assert.ok(js.includes("verifyPasskeyForDeviceBinding"));
  assert.ok(js.includes("ephemeralDeviceRecord"));
  assert.ok(js.includes('DataCloneError'));
  assert.ok(js.includes("keyPersisted"));
  assert.ok(js.includes('generateKey({name:"ECDSA",namedCurve:"P-256"},false'));
  assert.ok(!js.includes('exportKey("pkcs8"'));
  assert.ok(js.includes("device-bind"));
  assert.ok(html.includes('id="device-list"'));
  assert.ok(routes.includes('devices", "binding", "challenge"'));
  assert.ok(routes.includes('devices", "binding", "verify"'));
  assert.ok(routes.includes('devices", "binding", "passkey", "options"'));
  assert.ok(routes.includes('devices", "binding", "passkey", "verify'));
  assert.ok(routes.includes("DeviceRequestNonce"));
  assert.ok(routes.includes("revokedAt"));
  assert.ok(migration.includes("DeviceRequestNonce.schema"));
  const integration = read("../Server/Tests/AppTests/DeviceBindingIntegrationTests.swift");
  assert.ok(integration.includes("P256.Signing.PrivateKey"));
  assert.ok(integration.includes("previously used device nonce must be rejected"));
  assert.ok(integration.includes("persistedSession?.revokedAt"));
});

test("manifest is valid JSON and service worker caches the static shell", () => {
  const manifest = JSON.parse(read("manifest.json"));
  assert.equal(manifest.display, "standalone");
  assert.ok(manifest.icons.some(icon => icon.src === "./icon-180.png" && icon.sizes === "180x180"));
  const worker = read("sw.js");
  assert.match(worker, /\.\/index\.html/);
  assert.match(worker, /\.\/app\.js/);
  assert.match(worker, /\.\/manifest\.json/);
  assert.match(worker, /\.\/icon-180\.png/);
  assert.doesNotMatch(worker, /caches\.put\([^)]*response/i);
});


test("WorkOS AuthKit uses the public client ID and exchanges only verified access tokens", () => {
  const html = read("index.html");
  const js = read("app.js");
  const entry = read("workos-entry.js");
  const bundle = read("workos.bundle.js");
  const routes = read("../Server/Sources/App/routes.swift");
  assert.ok(html.includes('id="workos-sign-in"'));
  assert.ok(html.includes("./workos.bundle.js"));
  assert.ok(entry.includes('@workos-inc/authkit-js'));
  assert.ok(js.includes("getSignInUrl()"));
  assert.ok(js.includes("getAccessToken()"));
  assert.ok(js.includes("workosClientID"));
  assert.ok(routes.includes('Environment.get("WORKOS_CLIENT_ID")'));
  assert.ok(routes.includes('workosClientID: workosClientID'));
  assert.ok(routes.includes('WORKOS_WEB_REDIRECT_URI'));
  assert.ok(routes.includes('workosRedirectURI: workosClientID == nil ? nil : workosRedirectURI'));
  assert.ok(routes.includes('if workosClientID != nil && isConfigured(\"WORKOS_API_KEY\")'));
  assert.ok(routes.includes('"workos-authkit"'));
  assert.ok(routes.includes('"v1", "auth", "workos", "exchange"'));
  assert.ok(!entry.includes("WORKOS_API_KEY"));
  assert.ok(!bundle.includes("WORKOS_API_KEY"), "server-only WorkOS key must not enter the browser bundle");
  assert.ok(js.includes('redirectUri: new URL("/", window.location.origin).href'), "WorkOS redirect URI must exactly match the registered root URI including trailing slash");
  assert.ok(js.includes('returnTo:new URL("/", location.origin).href'), "WorkOS logout return URI must match the registered root URI");
});


test("browser vault is client-encrypted and interoperable with the native iOS vault format", () => {
  const crypto = read("vault-crypto.js");
  const js = read("app.js");
  const html = read("index.html");
  const worker = read("sw.js");
  const server = read("../Server/Sources/App/routes.swift");
  assert.ok(crypto.includes("AuthPlatform vault recovery v1"));
  assert.ok(crypto.includes("AuthPlatform.vault.item.v1:"));
  assert.ok(crypto.includes('name:"HKDF", hash:"SHA-256"'));
  assert.ok(crypto.includes('name:"AES-GCM"'));
  assert.ok(crypto.includes("indexedDB.open(DB_NAME"));
  assert.ok(!crypto.includes("localStorage") && !crypto.includes("sessionStorage"));
  assert.ok(js.includes("sealCredential"));
  assert.ok(js.includes("openCredential"));
  assert.ok(js.includes('"/v1/vault/items"'));
  assert.ok(html.includes('id="vault-create-key"'));
  assert.ok(html.includes('id="vault-restore-form"'));
  assert.ok(html.includes('id="vault-list"'));
  assert.ok(worker.includes("vault-crypto.js"));
  assert.ok(server.includes('"v1", "vault", "items"'));
  assert.ok(server.includes("EncryptedVaultItemWriteRequest"));
});


test("Microsoft MSAL SPA uses PKCE redirect and server-side ID-token validation", () => {
  const html = read("index.html");
  const js = read("app.js");
  const entry = read("msal-entry.js");
  const server = read("../Server/Sources/App/routes.swift");
  const oidc = read("../Server/Sources/App/Services/OIDCService.swift");
  assert.ok(html.includes("./msal.bundle.js"));
  assert.ok(entry.includes("BrowserCacheLocation.SessionStorage"));
  assert.ok(!entry.includes("BrowserCacheLocation.MemoryStorage"));
  assert.ok(!entry.includes("clientSecret") && !entry.includes("MICROSOFT_CLIENT_SECRET"));
  assert.ok(js.includes("loginRedirect"));
  assert.ok(js.includes("nonce:challenge.nonce"));
  assert.ok(js.includes("await client.clearCache()"), "temporary MSAL token cache must be cleared after redirect processing");
  assert.ok(js.includes("/v1/auth/microsoft/msal/challenge"));
  assert.ok(js.includes("/v1/auth/microsoft/msal/exchange"));
  assert.ok(server.includes('"microsoft", "msal", "challenge"'));
  assert.ok(server.includes('"microsoft", "msal", "exchange"'));
  assert.ok(server.includes("MICROSOFT_SPA_CLIENT_ID"));
  assert.ok(server.includes("MICROSOFT_SPA_REDIRECT_URI"));
  assert.ok(server.includes("stored.consumedAt == nil"));
  assert.ok(oidc.includes("claims.nonce == nonce"));
  assert.ok(oidc.includes("UUID(uuidString: tenantID) != nil"));
});



test("device authorization approval is exposed only inside the authenticated session", () => {
  const html = read("index.html");
  const js = read("app.js");
  const routes = read("../Server/Sources/App/routes.swift");
  const migration = read("../Server/Sources/App/Migrations/AddOAuthDeviceAuthorizations.swift");
  assert.ok(html.includes('id="device-code-approve-form"'));
  assert.ok(html.includes('id="device-user-code"'));
  assert.ok(js.includes('authenticatedRequest("/oauth/device/approve"'));
  assert.ok(js.includes('authenticatedRequest("/oauth/device/deny"'));
  assert.ok(routes.includes('app.post("oauth", "device", "code")'));
  assert.ok(routes.includes('app.post("oauth", "device", "token")'));
  assert.ok(routes.includes("urn:ietf:params:oauth:grant-type:device_code"));
  assert.ok(routes.includes("authorization_pending"));
  assert.ok(routes.includes("slow_down"));
  assert.ok(routes.includes("access_denied"));
  assert.ok(routes.includes("expired_token"));
  assert.ok(routes.includes("FOR UPDATE"));
  assert.ok(routes.includes('authorization.status = "consumed"'));
  assert.ok(migration.includes('unique(on: "device_code_hash")'));
  assert.ok(migration.includes('unique(on: "user_code")'));
});


test("web app advertises cross-browser support without Safari-only runtime requirements", () => {
  const html = read("index.html");
  const js = read("app.js");
  const readme = read("README.md");
  const manifest = JSON.parse(read("manifest.json"));
  assert.ok(html.includes('rel="manifest"'));
  assert.ok(html.includes('name="apple-mobile-web-app-capable"'), "Apple install metadata remains an optional iOS enhancement");
  assert.ok(readme.includes("Google Chrome"));
  assert.ok(readme.includes("Microsoft Edge"));
  assert.ok(readme.includes("Apple Safari"));
  assert.ok(!/Safari-only|requires Safari|Safari device|Safari blocked/i.test(js));
  assert.ok(!html.includes("AuthPlatform Safari Web App"));
  assert.ok(manifest.display === "standalone");
  assert.ok(manifest.start_url && manifest.scope);
  assert.ok(js.includes("window.PublicKeyCredential") && js.includes("navigator.credentials"));
  assert.ok(js.includes("crypto?.subtle"));
});
