# AuthPlatform OneDrive integration

## Current status

This branch adds development configuration only. OneDrive remains disabled. No production Render service, production PostgreSQL database, existing sign-in flow, or passkey route is changed.

## Microsoft Entra application

Existing Application (client) ID: `aa29617f-81ca-4adb-8e22-77e090bc40da`

- Authority: `https://login.microsoftonline.com/common`
- Supported accounts: accounts in any organizational directory and personal Microsoft accounts
- Add a **Web** platform redirect URI: `http://localhost:3000/v1/integrations/onedrive/callback`
- Keep existing iOS/MSAL redirect URIs. Do not replace them.

The callback URI above is the planned server-side callback. The environment template uses a separate `ONEDRIVE_REDIRECT_URI` and `ONEDRIVE_CLIENT_SECRET`; do not overwrite `MICROSOFT_REDIRECT_URI` or other existing Microsoft sign-in settings. The callback implementation is not included yet.

## Delegated Graph permissions

The intended delegated scopes are `openid profile offline_access User.Read Files.ReadWrite`. This gives a signed-in user access to their own OneDrive. Do not use client-credentials `.default` tokens for a personal user's `/me/drive` endpoint.

## Secrets

Use `ONEDRIVE_CLIENT_ID`, `ONEDRIVE_CLIENT_SECRET`, `ONEDRIVE_AUTHORITY`, `ONEDRIVE_REDIRECT_URI`, `ONEDRIVE_SCOPES`, and `ONEDRIVE_TOKEN_ENCRYPTION_KEY` for this separate integration. Never commit the client secret or token encryption key. Supply them through a secure local secret store or runtime environment settings. The encryption key must be a randomly generated 32-byte key, Base64-encoded. Do not reuse the client secret as the encryption key.

Before placing secrets in a local `.env`, verify Git ignores it:

```sh
git check-ignore -v .env
```

If no ignore rule is printed, do not put secrets in that file until the ignore rule is fixed.

## Planned endpoints

- `GET /v1/integrations/onedrive/connect`
- `GET /v1/integrations/onedrive/callback`
- `GET /v1/integrations/onedrive/status`
- `DELETE /v1/integrations/onedrive/disconnect`

The callback will use short-lived, single-use OAuth state bound to the authenticated AuthPlatform user. Refresh tokens will be encrypted at rest. File listing, upload, download, and folder operations will be added after the connection flow is validated. Backup execution remains separate and disabled until restore testing and authorization checks pass.

## Safe rollout

1. Verify the Entra account audience and add the Web redirect URI without removing native redirect URIs.
2. Implement the delegated flow on this feature branch.
3. Build and test in GitHub Actions or another Swift-capable environment; the current iSH environment does not have Swift installed.
4. Test personal and work/school accounts independently.
5. Deploy to a non-production preview first.
6. Keep production feature flags off until explicitly approved.
