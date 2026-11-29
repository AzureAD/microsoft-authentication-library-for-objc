# AuthPlatform OneDrive integration

## Implementation status

The feature branch now contains:
- Delegated OAuth authorization-code flow with PKCE and one-time state bound to the authenticated AuthPlatform user.
- AES-GCM encryption of both access and refresh tokens using a dedicated 32-byte Base64 key.
- Serialized refresh-token renewal under a PostgreSQL row lock; rotated refresh tokens replace the previous encrypted token.
- Authenticated Graph endpoints for listing, uploading, downloading, and creating folders.
- Per-user backup upload and checksum-verified backup retrieval endpoints.
- Additive migrations for encrypted access-token storage and backup metadata.
- Unit tests for file-name/path traversal rejection, backup identifier validation, and opaque OAuth state hashing.

This remains feature-branch code requiring Swift CI and integration verification. No production migration, deployment, backup execution, or feature enablement has been performed.

## Microsoft Entra application

Dedicated OneDrive Application (client) ID: `969ec24d-a136-4cc5-85a8-363e8cef1973`.

Keep the existing Microsoft sign-in Application (client) ID separate: `aa29617f-81ca-4adb-8e22-77e090bc40da`. The OneDrive app registration Object ID `07da8053-a925-4673-90e2-bae0788b7ff0` is not the OAuth client ID.

- Authority: `https://login.microsoftonline.com/common`
- Supported accounts: organizational directories and personal Microsoft accounts
- Web redirect URI: `http://localhost:3000/v1/integrations/onedrive/callback`
- Delegated scopes: `openid profile offline_access User.Read Files.ReadWrite`

Add the callback under the **Web** platform in the dedicated OneDrive app registration. Do not replace existing iOS/MSAL redirect URIs or existing Microsoft sign-in settings.

## Local secrets

Keep the client secret and token-encryption key out of Git and chat. The encryption key must be 32 random bytes, Base64-encoded; it is not the client secret.

Generate a separate key in a trusted shell:

```sh
openssl rand -base64 32
```

Set these values in the ignored local `AuthPlatform/Server/.env` file:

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

Do not commit this file. Do not paste secret values into chat.

## Endpoints

All endpoints below require an AuthPlatform bearer access token except the OAuth callback, which is protected by its one-time state:
- `GET /v1/integrations/onedrive/connect` — begin Microsoft consent.
- `GET /v1/integrations/onedrive/callback` — complete consent and persist encrypted tokens.
- `GET /v1/integrations/onedrive/status` — current user's connection status.
- `POST /v1/integrations/onedrive/disconnect` — revoke the local connection.
- `GET /v1/integrations/onedrive/files` — list the current user's OneDrive root children.
- `POST /v1/integrations/onedrive/upload` — upload Base64 content (maximum 4 MiB) to the root.
- `GET /v1/integrations/onedrive/files/{itemID}/content` — download content for a Graph item ID.
- `POST /v1/integrations/onedrive/folders` — create a root folder.
- `POST /v1/integrations/onedrive/backups` — upload a Base64 JSON snapshot (maximum 5 MiB) into `AuthPlatformBackups`.
- `GET /v1/integrations/onedrive/backups/{name}?sha256={expected}` — retrieve a snapshot only after its SHA-256 checksum matches.

Before the first backup, create a folder named `AuthPlatformBackups` using the folders endpoint. The backup endpoint stores caller-supplied JSON bytes; it does not export AuthPlatform's PostgreSQL database, credentials, sessions, or other server records. The retrieval endpoint returns the verified snapshot bytes; it does not automatically overwrite application data. Any application-specific restore must validate the snapshot schema and target before applying it.

The upload and backup endpoints use bounded request sizes. Larger files require a separately designed Graph upload-session workflow. File and folder operations always use the authenticated user's delegated Graph connection; clients cannot select another user's connection.

## Safe rollout and remaining verification

1. Keep `ONEDRIVE_ENABLED=false` until the feature passes review.
2. Run Swift build and tests in GitHub Actions or another Swift-capable environment; iSH does not provide the Swift compiler.
3. Add PostgreSQL-backed tests for concurrent token rotation, OAuth state replay/expiry, and two-user isolation before production use.
4. Test personal Microsoft and work/school accounts, Graph paging, file download/upload, and backup round trips against a non-production OneDrive.
5. Test restore schema validation and recovery behavior before enabling any automated restore.
6. Keep production deployment, production migrations, and automated backup scheduling disabled until separately reviewed and explicitly approved.

The existing Render API and production PostgreSQL configuration remain unchanged by this branch work.
