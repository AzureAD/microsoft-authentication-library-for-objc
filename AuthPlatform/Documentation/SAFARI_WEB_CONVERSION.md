# AuthPlatform Safari Web Conversion

## Objective
Make the browser application the primary user-facing AuthPlatform experience, optimized for iPhone Safari and installable as a Progressive Web App (PWA). Preserve the Swift/Vapor API and PostgreSQL identity store. Keep the native iOS app and Credential Provider source intact during migration; do not modify upstream MSAL SDK files.

## Working branch and safety boundary
- Base: `ci/iphone-cloud-xcode-setup-20261209`
- Work branch: `feature/authplatform-safari-web-conversion-20261210`
- No production database, Render service, secret, DNS, or provider configuration is changed by this work.
- The device-binding migration is committed to this branch only; it has not been applied to any database.
- The Safari conversion branch validates in CI but does not publish to GitHub Pages.
- Do not enable OneDrive or alter production auth settings as part of frontend conversion.
- All releases require review, CI, staging validation, and an explicit deployment decision.

## Existing browser functionality confirmed
| Capability | Current implementation | Status |
|---|---|---|
| Responsive sign-in | `AuthPlatform/web/index.html`, `app.css` | Existing; improve UX and test |
| Registration / password sign-in | `POST /v1/auth/register`, `/v1/auth/login` | Browser wired |
| Email verification / recovery | Verification and password endpoints | Browser wired |
| Microsoft / OpenAI OIDC | Server authorization-code + PKCE routes | Popup wired; Safari callback/state need device tests |
| WorkOS AuthKit | Official `@workos-inc/authkit-js`, PKCE redirect, server token exchange | Browser client wired; requires server `WORKOS_CLIENT_ID` + `WORKOS_API_KEY` and exact WorkOS redirect allowlist |
| WebAuthn passkeys | Registration and authentication ceremonies | Browser wired; physical iPhone test required |
| Profile | `GET /v1/users/me` | Browser wired |
| Refresh / logout | Refresh rotation and server-side revocation | Browser wired; tokens remain in page memory |
| Device binding | P-256 enrollment, request signatures, replay protection, device list/revocation | Implemented on feature branch; Swift build and integration validation pending |
| PWA install shell | Manifest, service worker, GitHub Pages workflow | Existing; deployment-domain/RP configuration remains |

## Native and platform features requiring web equivalents
1. WorkOS AuthKit: native SDK is not a browser integration. Implement a server-owned OIDC/AuthKit flow with PKCE and callback allowlisting; never put a WorkOS API key or client secret in browser code.
2. Keychain/shared credential vault: browsers cannot access the iOS app's Keychain access group. Use WebAuthn/passkeys and Safari Password AutoFill semantics; do not claim direct Keychain sharing.
3. Credential Provider extension: remains an iOS extension. Keep it as an optional companion; expose account and credential-management web workflows only where supported by server APIs.
4. Device binding and session/device management: fresh session-scoped WebAuthn passkey step-up with required user verification, five-minute enrollment authorization, P-256 public-key verification, session association, per-request signatures over method/path/query/body hash, timestamp checks, single-use nonce replay protection, device listing/revocation, and audit events are implemented on this branch.
5. OneDrive / Microsoft Graph: use the existing delegated server integration only after routes, encryption, tenant isolation, refresh rotation, and tests are verified. Keep feature disabled until the security gate passes.
6. Other native-only capabilities: map each screen/service to an existing API or reviewed server contract before porting. UI must not simulate unavailable operations.

## Device binding design
- Each Safari origin generates a P-256 ECDSA key pair with a non-extractable private key from inception. The key is stored as a CryptoKey in IndexedDB where supported; access and refresh tokens are never stored there.
- Enrollment first requires a fresh WebAuthn passkey assertion with user verification. The server binds the assertion challenge to the current session, records the step-up timestamp for five minutes, and consumes that authorization when it verifies the device public key and enrollment challenge signature.
- Every authenticated request for a bound session signs the HTTP method, URL path, timestamp, random nonce, and SHA-256 hash of the exact request body.
- The server verifies the signature, enforces a 60-second clock window, and rejects reused nonces. Expired nonce rows are cleaned during authenticated requests.
- Refresh requests also require device proof. Device revocation revokes sessions associated with that binding and their refresh-token records.
- The key is origin-bound browser storage, not Secure Enclave hardware backing. In Safari privacy configurations where IndexedDB is unavailable or rejects the CryptoKey, the key is held in page memory only; the UI warns that the device must be re-enrolled after the page ends. The private key is never exported as a fallback. A browser compromise or same-origin script injection can still invoke the key; CSP and XSS prevention remain required hardening.
- The native iOS Keychain and Credential Provider are separate and remain unchanged.

## Target architecture
- Safari-first responsive PWA hosted on the intended AuthPlatform HTTPS origin.
- Swift/Vapor remains authoritative for identity, password hashing, OIDC code exchange, WebAuthn verification, authorization, and persistence.
- PostgreSQL remains the identity/session source of truth.
- Prefer a same-origin web/API deployment with Secure, HttpOnly, SameSite cookies and CSRF protection for browser sessions. The present cross-origin client uses bearer tokens in page memory and is transitional; never move tokens to localStorage, sessionStorage, IndexedDB, or service-worker caches.
- OIDC uses authorization code + PKCE, one-time state, nonce where applicable, strict redirect URI validation, and exact postMessage origin validation if popup handoff remains.
- CORS remains exact-origin only. No wildcard origins and no browser-held provider secrets. The device-proof headers and DELETE method are allowed only under the existing exact HTTPS origin configuration.
- Service worker caches only static application-shell assets. Never cache API, identity, profile, or token responses.

## Execution phases and acceptance gates
### Phase 1 — Baseline and inventory
- [x] Confirm repository and working branch.
- [x] Confirm existing PWA assets, current auth routes, CORS policy, and native/web feature gaps.
- [ ] Complete file-by-file native screen/service mapping and API contract inventory.
- [ ] Resolve the distinct roles of `AuthPlatform/Web` (portal contract/resources) and `AuthPlatform/web` (PWA) without deleting either.

### Phase 2 — Browser foundation
- [x] Preserve a separate feature branch.
- [x] Add automated static smoke tests to the PWA workflow.
- [x] PWA JavaScript, manifest, static assets, and device-binding smoke tests pass in GitHub Actions.
- [x] Prevent automatic GitHub Pages deployment from this conversion branch.
- [x] Fix signed-in session status visibility/accessibility.
- [ ] Add browser E2E tests for registration, login, recovery, verification, OIDC callback, passkey, and device-binding flows.

### Phase 3 — Account portal
- [ ] Build overview, profile, security, sessions, linked identity providers, and preferences screens only against verified API contracts.
- [x] Add device enrollment, proof verification, device listing/revocation, session association, replay protection, and audit events.
- [ ] Add remaining server endpoints for profile changes, preferences, and broader account-management operations.
- [ ] Implement cookie-backed browser sessions before treating the portal as production-ready.

### Phase 4 — Integrations
- [x] Browser WorkOS/AuthKit flow with server-side secrets; public client ID only is exposed through capabilities.
- [ ] Configure and verify WorkOS application Redirect URI / Sign-out URI and server credentials in staging.
- [ ] Microsoft and OpenAI OIDC physical Safari testing.
- [ ] OneDrive delegated Graph web workflows after security review; feature remains off until then.
- [x] Define the web-safe boundary for native-only Keychain and Credential Provider capabilities.

### Phase 5 — Verification and release
- [x] Swift server build and unit/PostgreSQL integration tests on the current local branch head; 14 tests pass against a disposable PostgreSQL instance, including the device-binding, encrypted-vault, refresh-token replay, and registration-email integration suites.
- [x] PWA static smoke-test workflow, including a pinned WorkOS AuthKit bundle build and browser contract checks.
- [ ] Physical iPhone Safari tests for WebCrypto CryptoKey persistence, passkeys, OIDC redirects, installability, CORS, and session lifecycle.
- [ ] Verify production domain, CORS/origin, WebAuthn RP ID/origin, email action links, CSP/security headers, and monitoring in staging.
- [ ] Review and merge via PR only after all gates pass. Do not auto-deploy or change production configuration from this branch.

## Current known limitations
- The PWA now includes encrypted password-vault CRUD over the existing opaque AES-GCM API. Its WebCrypto HKDF/AES-GCM recovery package is compatible with the native iOS vault format; physical Safari/Keychain recovery and sync testing is still required.
- Browser tokens are held in JavaScript memory and cleared on reload. The non-extractable P-256 device key is stored in IndexedDB when Safari permits it; otherwise it remains memory-only and requires re-enrollment after the page session.
- Device enrollment requires a second, fresh WebAuthn passkey assertion with user verification; accounts must register a passkey before device binding.
- Email/password browser sessions still use bearer tokens in page memory rather than the target same-origin Secure/HttpOnly cookie architecture. WorkOS AuthKit retains its own browser session using its SDK-managed cookie/session flow and re-exchanges an access token with AuthPlatform after reload.
- The live `authplatform-api.onrender.com` endpoint responds HTTP 200 and reports PostgreSQL ready, but its currently deployed capabilities response does not advertise WorkOS. The WorkOS button remains hidden until the backend branch is deployed and WorkOS server configuration is present.
- The production CORS preflight check did not return the expected allow-origin response for the tested website origins. Configure only the final chosen HTTPS web origin after the web hostname is settled.
- A simulator build cannot validate Safari WebAuthn, IndexedDB CryptoKey persistence, iCloud Keychain, OAuth cookies, or Universal Links.