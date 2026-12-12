# AuthPlatform Passkeys

This document describes the passkey implementation currently present in
`AuthPlatform/Server` and how to configure it for local development and
production password-manager compatibility.

## Current backend implementation

The server already includes the `swift-webauthn` package and these routes:

| Method | Route | Purpose |
| --- | --- | --- |
| POST | `/v1/passkeys/registration/options` | Create registration options for the signed-in user |
| POST | `/v1/passkeys/registration/verify` | Verify and persist a new credential |
| POST | `/v1/passkeys/authentication/options` | Start email-first passkey authentication |
| POST | `/v1/passkeys/authentication/verify` | Verify an assertion and issue an AuthPlatform session |

Registration and authentication options require the WebAuthn relying-party
configuration. Registration also requires an existing AuthPlatform bearer
session. The current sign-in ceremony is email-first: the client supplies the
account email before requesting authentication options.

Passkey credential public keys and metadata are stored in PostgreSQL. Private
passkey keys remain with the authenticator/password manager and are never
uploaded to AuthPlatform.

## Local development on port 3000

Copy the values from `.env.development.example` into
`AuthPlatform/Server/.env`. Preserve any other provider credentials already
configured in that file.

Use:

- Host: `localhost`
- Port: `3000`
- WebAuthn RP ID: `localhost`
- WebAuthn origin: `http://localhost:3000`

The RP ID is a hostname and does not include the port. Use `localhost`, not
`127.0.0.1`, for local browser-based WebAuthn development.

From `AuthPlatform/Server`, with Swift and PostgreSQL available:

```sh
HOST=localhost PORT=3000 swift run App serve
```

Check the server:

```sh
curl -i http://localhost:3000/health
curl -i http://localhost:3000/v1/auth/capabilities
```

The passkey ceremony must run in a browser or native client that supports
WebAuthn/passkeys. Starting the Vapor API alone does not display the system
passkey prompt.

## Production configuration

Use a stable HTTPS hostname, for example:

- RP ID: `auth.moredesa.com`
- Origin: `https://auth.moredesa.com`

Configure the exact production hostname and origin in the deployment's
environment. Do not use the local RP ID in production. Passkeys are scoped to
their RP ID; changing the RP ID later can require users to register new
passkeys.

For a native iOS app using Apple's AuthenticationServices passkey APIs, enable
the Associated Domains capability and add:

```text
webcredentials:auth.moredesa.com
```

Serve an Apple App Site Association file at
`https://auth.moredesa.com/.well-known/apple-app-site-association` with the
correct Apple Developer Team ID and bundle identifier under the
`webcredentials.apps` array. Do not copy placeholder identifiers into
production.

## Google Password Manager compatibility

Google Password Manager is a passkey provider, not the relying-party server.
AuthPlatform remains responsible for generating challenges, verifying
assertions, storing public keys and issuing its own sessions.

For browser clients, use the Web Authentication API:

- `navigator.credentials.create()` for registration.
- `navigator.credentials.get()` for authentication.

Send the resulting credential response to the matching AuthPlatform verify
route. Keep the challenge and credential conversion in the client consistent
with the WebAuthn JSON format expected by the server library.

On Android, Chrome can create and use passkeys stored in Google Password
Manager. On iOS/iPadOS, Google documents Google Password Manager passkey
support in Chrome when enabled in system settings on supported OS versions.
Other compatible platform credential providers may also be offered by the
operating system.

## Security requirements

- Keep `WEBAUTHN_RP_ID` and `WEBAUTHN_ORIGIN` aligned with the actual client
  origin.
- Use HTTPS in production.
- Keep registration and authentication challenges short-lived and single-use.
- Require user verification for registration and authentication.
- Never store passkey private keys; store only credential identifiers and
  public keys.
- Do not link a passkey to an account based only on an unverified email.
- Keep AuthPlatform access and refresh tokens separate from provider tokens.
- Add tests for expired, replayed, cross-user and invalid-signature ceremonies
  before enabling passkeys for production accounts.

## Remaining client and product work

The backend routes are not a complete end-user passkey experience. Remaining
work includes:

1. iOS registration and assertion flows using AuthenticationServices.
2. Web client registration and assertion flows, if a browser client is needed.
3. Passkey listing, rename and revocation endpoints.
4. Usernameless/discoverable sign-in if desired; the current API is email-first.
5. Automated positive and negative WebAuthn integration tests.
6. Separate Google and Apple social-login integrations and TOTP MFA; those are
   distinct features and are not implemented by passkeys.
