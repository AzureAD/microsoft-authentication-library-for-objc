# AuthPlatform iPhone Web App (PWA)

This is an installable development client for iPhone Safari. It does not require Xcode, a Mac, Apple signing, TestFlight, or paid Apple Developer enrollment.

## Implemented UI and flows

- Responsive sign-in and account-registration screens.
- Forgot-password request, password-reset form, and email-verification form.
- Safari WebAuthn passkey sign-in and authenticated passkey enrollment.
- WorkOS AuthKit browser sign-in using the official `@workos-inc/authkit-js` SDK, authorization-code + PKCE, a public client ID returned by the API capabilities endpoint, and server-side access-token verification/exchange.
- Authenticated profile retrieval, access-token refresh with refresh-token rotation, and server-side logout/revocation.
- Encrypted password vault with create, restore, list, reveal, edit, delete, and refresh. WebCrypto uses AES-256-GCM and HKDF with the same associated data and recovery-package format as the native iOS vault. The master `CryptoKey` is stored non-extractably in IndexedDB; plaintext credentials are never sent to the API. Save the one-time recovery code and package when creating the vault. If those are lost, the vault remains available only on the browser that still has its IndexedDB key.
- AuthPlatform access and refresh tokens remain in JavaScript memory only. They are not written to localStorage, IndexedDB, or the service-worker cache. Reloading/closing the page clears the AuthPlatform session. WorkOS AuthKit manages its own PKCE verifier and session using the official SDK's browser storage/cookie behavior; the WorkOS API key never reaches the browser.
- Service worker caches only static application-shell assets. API requests are never cached or intercepted.
- API origin defaults to `https://authplatform-api.onrender.com` and can be changed in Connection settings for development.

## Publish with GitHub Pages

1. Open repository **Settings → Pages**.
2. Under Build and deployment, select **GitHub Actions** as the source.
3. Review and merge this branch into the intended deployment branch. The separate workflow `.github/workflows/authplatform-web-pwa.yml` publishes `AuthPlatform/web`.
4. The expected URL is `https://dabelstech-creator.github.io/microsoft-authentication-library-for-objc/`.

The Pages workflow is separate from `.github/workflows/authplatform-ios.yml`; it does not replace or modify the iOS simulator build.

## Backend environment configuration

After deploying the reviewed backend changes to a test/staging API, configure:

```text
AUTH_WEB_ORIGIN=https://dabelstech-creator.github.io
AUTH_WEB_APP_URL=https://dabelstech-creator.github.io/microsoft-authentication-library-for-objc/
AUTH_PUBLIC_URL=https://YOUR_AUTHPLATFORM_API_HOST
WEBAUTHN_RP_ID=dabelstech-creator.github.io
WEBAUTHN_RP_NAME=Moredesa AuthPlatform
WEBAUTHN_ORIGIN=https://dabelstech-creator.github.io
```

- `AUTH_WEB_ORIGIN` is the exact browser origin for CORS; do not include the repository path.
- `AUTH_WEB_APP_URL` is the full HTTPS PWA URL including its repository path. The API's email-action redirect routes preserve this path and append a one-time token query.
- `AUTH_PUBLIC_URL` remains the API host. Email verification and password-reset emails first reach the API's `/verify-email` or `/reset-password` redirect routes.
- `WEBAUTHN_RP_ID` must be the PWA host or a valid registrable parent domain. `WEBAUTHN_ORIGIN` must exactly match the browser origin.
- The web vault requires IndexedDB structured-clone support for non-extractable WebCrypto `CryptoKey` objects. If the browser cannot persist the key, vault setup fails closed rather than saving credentials that would become undecryptable after reload.
- A custom domain is preferable for a long-lived passkey relying-party ID. Changing the RP ID later can make existing passkeys unavailable to the new origin.

The Vapor CORS middleware is opt-in and allows only the configured exact HTTPS origin, GET/POST/OPTIONS/DELETE, and the required request headers. Credentialed CORS and wildcard origins are disabled. No production environment values are changed by this PR.

For WorkOS browser sign-in, register the exact deployed PWA origin as an allowed Redirect URI and Sign-out URI in the WorkOS application. The API must have both `WORKOS_CLIENT_ID` and the server-only `WORKOS_API_KEY` configured. The public client ID is returned by `/v1/auth/capabilities`; the API key is never returned. The current production API has not yet advertised WorkOS in its capabilities response, so this branch's WorkOS button will remain hidden until the reviewed backend deployment and server-side WorkOS configuration are active.

## iPhone installation

1. Open the published HTTPS URL in Safari.
2. Tap **Share → Add to Home Screen**.
3. Enable **Open as Web App** if offered, then tap **Add**.
4. Launch AuthPlatform from the Home Screen.

## Current scope and validation

This PWA implements email/password, account recovery, email verification, WebAuthn passkey enrollment/sign-in, Microsoft/OpenAI OIDC browser sign-in, WorkOS AuthKit browser sign-in (when configured), profile refresh, refresh-token rotation, server-side logout, encrypted vault CRUD, and device binding. Browser vault recovery packages are compatible with the native iOS vault format, allowing the same master key to be restored on both platforms. Native Keychain and Credential Provider management remain iOS-only; the browser uses Safari Password AutoFill and passkeys instead. The browser vault key is protected by non-extractable WebCrypto key storage in IndexedDB, not by the native Keychain access group.

Passkeys require HTTPS, a correctly configured relying-party ID and origin, and a supported Safari/iOS version. Test enrollment and sign-in on a physical iPhone with the intended iCloud Keychain/passkey settings. A successful simulator build does not validate WebAuthn or iCloud Keychain behavior.

Never enter production credentials into an unverified development deployment.
