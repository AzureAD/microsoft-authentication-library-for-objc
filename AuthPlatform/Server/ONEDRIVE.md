# AuthPlatform OneDrive integration

## Implementation status

The feature branch now contains the first delegated OAuth connection layer:
- PKCE authorization-code start and callback for personal and work/school Microsoft accounts via the `common` authority.
- Single-use, short-lived OAuth state bound to the authenticated AuthPlatform user.
- AES-GCM encryption of the delegated refresh token using a separate 32-byte Base64 key.
- Connection status and disconnect endpoints.
- Fluent migrations for OAuth transactions and per-user OneDrive connections.

This is not yet a complete storage or backup integration. Graph file listing, upload, download, folder management, refresh-token rotation, remote token revocation, and backup/restore workflows remain outstanding. Do not enable the feature in production or run backups yet. The checked-in development template intentionally keeps `ONEDRIVE_ENABLED=false`.

## Microsoft Entra application

Dedicated OneDrive Application (client) ID: `969ec24d-a136-4cc5-85a8-363e8cef1973`.

Keep the existing Microsoft sign-in Application (client) ID separate: `aa29617f-81ca-4adb-8e22-77e090bc40da`. The OneDrive app registration Object ID `07da8053-a925-4673-90e2-bae0788b7ff0` is not the OAuth client ID.

- Authority: `https://login.microsoftonline.com/common`
- Supported accounts: organizational directories and personal Microsoft accounts
- Web redirect URI: `http://localhost:3000/v1/integrations/onedrive/callback`
- Delegated scopes: `openid profile offline_access User.Read Files.ReadWrite`

Add the callback under the **Web** platform in the dedicated OneDrive app registration. Do not replace existing iOS/MSAL redirect URIs or existing Microsoft sign-in settings.

## Local secrets

Use the separate `ONEDRIVE_*` settings. Keep the client secret and token-encryption key out of Git and chat. The encryption key must be 32 random bytes, Base64-encoded; it is not the client secret.

From the repository root, verify that the local secrets file is ignored before writing secrets:

```sh
git check-ignore -v AuthPlatform/Server/.env
```

Generate a separate key in a trusted shell:

```sh
openssl rand -base64 32
```

Set the following in `AuthPlatform/Server/.env`:

```dotenv
ONEDRIVE_ENABLED=false
ONEDRIVE_CLIENT_ID=969ec24d-a136-4cc5-85a8-363e8cef1973
ONEDRIVE_CLIENT_SECRET=your-secret-value
ONEDRIVE_AUTHORITY=https://login.microsoftonline.com/common
ONEDRIVE_REDIRECT_URI=http://localhost:3000/v1/integrations/onedrive/callback
ONEDRIVE_GRAPH_BASE_URL=https://graph.microsoft.com/v1.0
ONEDRIVE_SCOPES=openid profile offline_access User.Read Files.ReadWrite
ONEDRIVE_TOKEN_ENCRYPTION_KEY=your-base64-encoded-32-byte-key
```

Do not commit this file. Do not paste the secret values into chat.

## Endpoints in this branch

- `GET /v1/integrations/onedrive/connect` — requires an AuthPlatform bearer access token; returns the Microsoft authorization URL for the client to open.
- `GET /v1/integrations/onedrive/callback` — Microsoft redirects here after consent; consumes the one-time state and stores the encrypted refresh token.
- `GET /v1/integrations/onedrive/status` — requires an AuthPlatform bearer access token.
- `POST /v1/integrations/onedrive/disconnect` — requires an AuthPlatform bearer access token and locally revokes the connection.

The connection flow requires the new database migration to be applied in the target environment. Do not apply it to production as part of this branch work.

## Safe rollout

1. Keep `ONEDRIVE_ENABLED=false` while building and validating.
2. Run Swift build and tests in GitHub Actions or another Swift-capable environment; iSH does not provide the Swift compiler.
3. Test OAuth consent with both a personal Microsoft account and a work/school account.
4. Implement and test Graph file operations and refresh-token lifecycle.
5. Add backup/restore verification before considering any backup execution.
6. Keep production deployment, production migrations, and backup execution disabled until separately reviewed and explicitly approved.
