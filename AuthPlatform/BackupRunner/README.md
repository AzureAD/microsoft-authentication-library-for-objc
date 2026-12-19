# AuthPlatform one-time encrypted backup runner

This is a free Render Web Service with a single authenticated trigger. It is not a scheduled job; the trigger is accepted only once per container lifetime.

## Required Render runtime secrets

Set these directly in the Render Web Service environment settings. Never commit them or paste them into chat.

- `DATABASE_URL`: PostgreSQL **Internal Database URL** for `sign-trigger-passkeys`.
- `DROPBOX_ACCESS_TOKEN`: short-lived Dropbox OAuth token with only `files.content.write` and `files.metadata.read` scopes. Do not grant sharing scopes.
- `BACKUP_ENCRYPTION_PASSPHRASE`: unique random passphrase of at least 24 characters; store separately from the backup.
- `BACKUP_TRIGGER_TOKEN`: separate random bearer token of at least 32 characters; store in a password manager.
- `BACKUP_TOTP_SECRET`: 20 random bytes encoded as unpadded Base32; keep this secret only in Render and the authenticator enrollment QR.
- Optional `DROPBOX_DEST`: defaults to `/AuthPlatform Backups`.
- Optional `BACKUP_FILENAME`: defaults to `authplatform-production-one-time.dump.gpg`.

Use the Free plan in Oregon, matching the database. No database credentials or tokens belong in GitHub.

## Dropbox app setup

The staging folder was created at the Dropbox account root (`/AuthPlatform Backups`). Configure the Dropbox app for Full Dropbox access, but grant only `files.content.write` and `files.metadata.read` OAuth scopes. Do not grant sharing scopes. Generate a short-lived token for the one-time run and revoke it after upload.

## Authenticator CLI (Termius / operator shell)

Microsoft Authenticator is a standard TOTP generator, not a command-line
program. Use the operator CLI to enter its current six-digit code securely.

Install the CLI from this repository on the operator workspace:

    sudo install -m 0755 AuthPlatform/BackupRunner/authplatform_backup_cli.py /usr/local/bin/authplatform-backup
    authplatform-backup --help

Commands:

- authplatform-backup status reads the runner's public execution state.
- authplatform-backup preflight prompts for the bearer token using hidden
  terminal input, then performs authenticated read-only PostgreSQL/Dropbox
  checks. It does not start a backup.
- authplatform-backup run --confirm-production-export requires explicit
  command-line confirmation, repeats the read-only preflight, prompts for the
  current Microsoft Authenticator code using hidden input, and sends the
  authenticated one-time request.

The bearer token and six-digit code are not written to shell history, files,
or output. The TOTP seed remains only in the runner's secret configuration and
the authenticator enrollment. The CLI uses the existing X-Authy-TOTP header
for compatibility; the header name does not require the Authy app. Never pass
a code or token as a command-line argument.

Do not run the run command until the production export is intended and the
preflight passes. The runner's /status endpoint exposes state only; it does
not prove archive integrity or a successful restore. A restore test must use
an isolated disposable PostgreSQL instance, never production.

## GitHub Actions workflow

The current manual workflow does not submit a live TOTP code. It therefore
cannot trigger the runner successfully. Do not store a static six-digit code
as a GitHub secret or disable runner-side TOTP enforcement. Use the operator
CLI above until a separately reviewed short-lived GitHub Actions input flow is
implemented.

## Read-only integration verification

After deploying the Runner, an operator can call `GET /verify` with the
`BACKUP_TRIGGER_TOKEN` bearer token. It performs only PostgreSQL `SELECT 1`
with read-only transaction settings and a Dropbox `files/list_folder` metadata
request against `DROPBOX_DEST`. It does not create, upload, delete, or modify
files and does not start a backup. The Dropbox token therefore needs
`files.metadata.read` in addition to the backup upload scope.

The public `/status` endpoint returns only the current execution state; it does
not expose backup result metadata. `/source-counts` and `/run` remain
authenticated. `/health` is a liveness check, not an integration check.

## Authenticated source count endpoint

`GET /source-counts` requires the same `Authorization: Bearer <BACKUP_TRIGGER_TOKEN>`
header as the backup trigger. It returns exact aggregate row counts and existence flags
for the fixed 14-table application allowlist, including trusted-device binding tables used by the isolated restore validation.
It does not accept SQL, schema names, or table names from the request and never returns
records or credentials. The query runs with PostgreSQL's read-only transaction setting
and a 15-second statement timeout. Failures return a generic error without database
diagnostics. Responses are marked `Cache-Control: no-store`.

Example response shape (counts shown here are illustrative only):

```json
{
  "status": "ok",
  "source": "production_database",
  "read_only": true,
  "count_type": "exact",
  "tables": [
    {"table": "users", "exists": true, "row_count": 0}
  ]
}
```

## One-time execution

1. Configure all secrets above in the Render service Environment page.
2. Deploy and wait for `/health` to return ready.
3. Send one HTTPS POST to `/run` with both `Authorization: Bearer <BACKUP_TRIGGER_TOKEN>`
   and `X-Authy-TOTP: <current-six-digit-code>`. Never put either value in a URL or chat.
4. Poll `/status` until it reports `succeeded` or `failed`.
5. Download the encrypted `.gpg` file from Dropbox to the iPhone and move it into `iCloud Drive/AuthPlatform Backups/`.
6. Revoke the Dropbox token, remove the trigger token and passphrase from Render, then suspend or delete the runner service.

The fixed Dropbox filename uses add-only upload with strict conflict handling to prevent a second successful upload under a different filename.

## Safety properties

- `pg_dump` is read-only and does not apply migrations.
- The source-count endpoint uses fixed table identifiers, exact aggregate counts, and read-only database settings.
- Custom-format archive is inspected with `pg_restore --list` before encryption.
- GPG symmetric AES-256 encryption occurs before any network upload.
- Dropbox upload uses the content API only; no shared link is created.
- Plaintext is held in an ephemeral container directory and removed when the process exits.
- The service does not log request headers, TOTP codes, tokens, passphrases, database URLs, or subprocess stderr.
- TOTP uses HMAC-SHA1, six digits, and a 30-second period as specified by RFC 6238; a one-step clock-skew window is allowed and accepted counters cannot be reused during the container lifetime.
- A successful upload and archive listing are not a restore test. Restore validation must occur against an isolated, disposable PostgreSQL instance, never production.

## Decryption

```sh
gpg --output authplatform-production.dump --decrypt authplatform-production-one-time.dump.gpg
pg_restore --list authplatform-production-one-time.dump.gpg
```

GPG prompts for the passphrase. Do not store it alongside the encrypted dump.
