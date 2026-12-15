# AuthPlatform Cross-Browser Web App (PWA)

This is an installable, responsive Progressive Web App for modern Chromium and WebKit browsers, including Google Chrome, Microsoft Edge, and Apple Safari on desktop and mobile. Chrome on iOS uses Apple's WebKit engine. The web app does not require Xcode, a Mac, Apple signing, TestFlight, or paid Apple Developer enrollment.

## Implemented UI and flows

- Responsive sign-in and account-registration screens.
- Forgot-password request, password-reset form, and email-verification form.
- Cross-browser WebAuthn passkey sign-in and authenticated passkey enrollment where supported by the browser, platform authenticator, and HTTPS origin.
- WorkOS AuthKit browser sign-in using the official `@workos-inc/authkit-js` SDK, authorization-code + PKCE, a public client ID returned by the API capabilities endpoint, and server-side access-token verification/exchange.
- Authenticated profile retrieval, access-token refresh with refresh-token rotation, and server-side logout/revocation.
- Encrypted password vault with create, restore, list, reveal, edit, delete, and refresh. WebCrypto uses AES-256-GCM and HKDF with the same associated data and recovery-package format as the native iOS vault. The master `CryptoKey` is stored non-extractably in IndexedDB; plaintext credentials are never sent to the API. Save the one-time recovery code and package when creating the vault. If those are lost, the vault remains available only on the browser that still has its IndexedDB key.
- AuthPlatform access and refresh tokens remain in JavaScript memory only. They are not written to localStorage, IndexedDB, or the service-worker cache. Reloading/closing the page clears the AuthPlatform session. WorkOS AuthKit manages its own PKCE verifier and session using the official SDK's browser storage/cookie behavior; the WorkOS API key never reaches the browser.
- Service worker caches only static application-shell assets. API requests are never cached or intercepted.
- API origin defaults to `https://authplatform-api.onrender.com` and can be changed in Connection settings for development.

## Render deployment

## Microsoft Entra ID and Microsoft Authenticator MFA

The browser PWA uses `@azure/msal-browser` with authorization-code + PKCE and the public Entra SPA client ID. The API validates the returned Microsoft ID token signature, issuer, audience, nonce, expiry, subject, and tenant ID before creating an AuthPlatform session. The SPA client secret is never shipped to the browser. The tenant defaults to `organizations` for work/school accounts. A separate server-side OIDC callback remains available for clients configured with the confidential Web platform.

Register this exact redirect URI in the Microsoft Entra app registration while the current Render API hostname is in use:

```text
https://authplatform-api.onrender.com/v1/oidc/microsoft/callback
```

Configure these server-only values in the API environment: `MICROSOFT_CLIENT_ID`, `MICROSOFT_CLIENT_SECRET`, `MICROSOFT_TENANT_ID=organizations`, and `MICROSOFT_REDIRECT_URI`. Never place the client secret in this web app. The previously used `auth.moredesa.com` hostname currently fails DNS resolution; switch the redirect URI only after that custom domain has working DNS and TLS.

Microsoft Authenticator approval is enforced by the organization's Microsoft Entra Conditional Access policy, not by the `prompt=select_account` browser parameter. Configure a Conditional Access policy for this enterprise application that requires multifactor authentication, and ensure users have registered Microsoft Authenticator. The account-selection prompt is only a UX choice and is not proof of MFA.

## Optional GitHub Pages

The canonical web deployment is the Render Static Site `authplatform-web`:

- URL: `https://authplatform-web.onrender.com/`
- Repository: `dabelstech-creator/microsoft-authentication-library-for-objc`
- Branch: `feature/secure-auth-platform-vapor`
- Build command: `npm ci --prefix AuthPlatform/web && npm run build --prefix AuthPlatform/web`
- Publish directory: `AuthPlatform/web`
- API: `https://authplatform-api.onrender.com`

The static site auto-deploys on commits to the configured branch. The optional GitHub Pages workflow remains separate from `.github/workflows/authplatform-ios.yml` and does not replace or modify the iOS simulator build.

## Backend environment configuration

The production Render API is configured for the canonical Render site with:

```text
AUTH_WEB_ORIGIN=https://authplatform-web.onrender.com
AUTH_WEB_APP_URL=https://authplatform-web.onrender.com/
AUTH_PUBLIC_URL=https://authplatform-api.onrender.com
WEBAUTHN_RP_ID=authplatform-web.onrender.com
WEBAUTHN_RP_NAME=Moredesa AuthPlatform
WEBAUTHN_ORIGIN=https://authplatform-web.onrender.com
```

- `AUTH_WEB_ORIGIN` is the exact browser origin for CORS; do not include the repository path.
- `AUTH_WEB_APP_URL` is the full HTTPS PWA URL including its repository path. The API's email-action redirect routes preserve this path and append a one-time token query.
- `AUTH_PUBLIC_URL` remains the API host. Email verification and password-reset emails first reach the API's `/verify-email` or `/reset-password` redirect routes.
- `WEBAUTHN_RP_ID` must be the PWA host or a valid registrable parent domain. `WEBAUTHN_ORIGIN` must exactly match the browser origin.
- The web vault requires IndexedDB structured-clone support for non-extractable WebCrypto `CryptoKey` objects. If the browser cannot persist the key, vault setup fails closed rather than saving credentials that would become undecryptable after reload.
- A custom domain is preferable for a long-lived passkey relying-party ID. Changing the RP ID later can make existing passkeys unavailable to the new origin.

The Vapor CORS middleware allows only the configured exact HTTPS origin, GET/POST/OPTIONS/DELETE, and the required request headers. Credentialed CORS and wildcard origins are disabled. The production API is configured for the Render origin above.

For WorkOS browser sign-in, register `https://authplatform-web.onrender.com` as an allowed Redirect URI and Sign-out URI in the WorkOS application. The API must have both `WORKOS_CLIENT_ID` and the server-only `WORKOS_API_KEY` configured. The API key must never be exposed to the browser. WorkOS is currently not advertised by the production `/v1/auth/capabilities` response, so its button remains hidden until those server-side values and the provider redirect configuration are in place.

## iPhone installation

1. Open `https://authplatform-web.onrender.com/` in Chrome or Safari.
2. Tap **Share → Add to Home Screen**.
3. Enable **Open as Web App** if offered, then tap **Add**.
4. Launch AuthPlatform from the Home Screen.

## Current scope and validation

This PWA implements email/password, account recovery, email verification, WebAuthn passkey enrollment/sign-in, Microsoft/OpenAI OIDC browser sign-in, WorkOS AuthKit browser sign-in (when configured), profile refresh, refresh-token rotation, server-side logout, encrypted vault CRUD, and device binding. Browser vault recovery packages are compatible with the native iOS vault format, allowing the same master key to be restored on both platforms. Native Keychain and Credential Provider management remain iOS-only; the browser uses its native password manager and passkeys instead. The browser vault key is protected by non-extractable WebCrypto key storage in IndexedDB, not by the native Keychain access group. Chrome, Edge, and Safari use their own browser-profile storage; vault keys and passkeys are not automatically shared between different browser profiles.

Passkeys require HTTPS, a correctly configured relying-party ID and origin, and a a supported browser/platform-authenticator combination. Test enrollment and sign-in on a physical iPhone with the intended iCloud Keychain/passkey settings. A successful simulator build does not validate WebAuthn or iCloud Keychain behavior.

Never enter production credentials into an unverified development deployment.


### Microsoft MSAL Browser SPA

The cross-browser PWA now includes `@azure/msal-browser` and uses its authorization-code flow with PKCE. Configure `MICROSOFT_SPA_CLIENT_ID` to the public client ID of the Entra application and `MICROSOFT_SPA_REDIRECT_URI` to the exact HTTPS PWA origin registered under the **Single-page application (SPA)** platform (currently `https://authplatform-web.onrender.com/`). The server validates the returned ID token signature against Microsoft JWKS and checks audience, tenant-specific issuer, expiry, subject and the one-time nonce/state transaction before issuing an AuthPlatform session. No client secret is shipped to the browser; MSAL uses tab-scoped session storage for redirect state and clears its temporary cache after the AuthPlatform session exchange.

The same Entra app registration can contain both redirect platform entries: the server-side **Web** callback at `https://authplatform-api.onrender.com/v1/oidc/microsoft/callback` and the SPA callback above. Keep `MICROSOFT_CLIENT_SECRET` server-only. Add the SPA redirect URI exactly in Entra before enabling the client ID.

### Microsoft Authenticator MFA

MFA is enforced by Microsoft Entra Conditional Access, not by `prompt=select_account` and not by a client-side claim. Create and test a Conditional Access policy for the AuthPlatform enterprise application that requires an appropriate authentication strength (for example, multifactor authentication) and targets the intended users. Microsoft Authenticator is one eligible method when allowed by the tenant's Authentication Methods policy. Do not treat a missing `amr` claim as proof of MFA; AuthPlatform currently does not claim to independently verify an Authenticator-specific method. Test policy behavior with a pilot account before broad enforcement.


## OAuth 2.0 Device Authorization Grant (CLI / second device)

AuthPlatform implements the RFC 8628 device authorization grant for headless CLI clients. A CLI starts a device authorization request, displays the returned short user code and verification URL, and polls the token endpoint. The user opens the URL on an already signed-in AuthPlatform browser session, enters the user code, and explicitly approves or denies the request. Only the CLI's original device code can exchange a successful approval for an AuthPlatform access/refresh-token pair.

The CLI client ID defaults to `authplatform-cli`; configure `AUTH_DEVICE_CLIENT_ID` to a different registered identifier if needed. Configure `AUTH_DEVICE_VERIFICATION_URI` to the public HTTPS AuthPlatform PWA URL. No client secret is embedded in the CLI.

### Start a device authorization

```sh
curl -sS -X POST "$AUTHPLATFORM_API/oauth/device/code" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'client_id=authplatform-cli' \
  --data-urlencode 'scope=authplatform'
```

The response contains `device_code` (keep private), `user_code` (display to the user), `verification_uri`, `verification_uri_complete`, `expires_in`, and `interval`. The device code is stored only as a SHA-256 digest on the server. Never log or share the device code.

### Approve in Chrome or Safari

1. Open the returned `verification_uri` in your preferred browser.
2. Sign in with **Continue with Microsoft** or another enabled AuthPlatform identity method. Microsoft Authenticator number matching/TOTP is handled by Microsoft Entra Conditional Access and its authentication-method policy.
3. In the signed-in session, enter the CLI's `user_code` and choose **Approve this device**. Choose **Deny request** if you did not initiate it.

The approval endpoint requires an authenticated AuthPlatform account. It never accepts the user code as a bearer credential.

### Poll and exchange the device code

```sh
curl -sS -X POST "$AUTHPLATFORM_API/oauth/device/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=urn:ietf:params:oauth:grant-type:device_code' \
  --data-urlencode 'device_code=DEVICE_CODE_FROM_START_RESPONSE' \
  --data-urlencode 'client_id=authplatform-cli'
```

Poll no more frequently than the returned `interval` (initially five seconds). Handle RFC 8628 errors: `authorization_pending`, `slow_down` (increase the interval by at least five seconds), `access_denied`, `expired_token`, and `invalid_grant`. The grant expires after ten minutes. The approval is consumed atomically, so a device code can mint only one token pair. Successful token responses are `no-store` and contain `access_token`, `token_type`, `expires_in`, `refresh_token`, and `scope=authplatform`. This is the single account-level AuthPlatform API scope and grants the same account permissions as a normal AuthPlatform session; granular per-resource scopes are not implemented by this API yet.

### Security and operational notes

- Use HTTPS only. Do not place Microsoft client secrets or AuthPlatform bearer tokens in the browser bundle.
- Device codes are high-entropy, stored hashed, expire after ten minutes, and are bound to the configured CLI client ID.
- Human-readable user codes are short-lived, single-use approval selectors—not authentication credentials.
- PostgreSQL row locks serialize approval and polling transitions. The approved-to-consumed transition prevents replay and concurrent token issuance.
- Production deployment and database migration remain separate release steps. Do not enable this flow on the production API until the migration and CI checks have passed and the reviewed backend is deployed.
