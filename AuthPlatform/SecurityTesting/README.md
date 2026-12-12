# AuthPlatform security testing

This directory contains an **opt-in, local-only** MITM proxy harness. It is
separate from the Vapor application, production Render service, and production
PostgreSQL database. It is not a production dependency and must never be
deployed with the API.

## Safety boundary

- Use synthetic test accounts and synthetic credentials only.
- Point the proxy only at a local AuthPlatform test instance.
- The bundled addon permits loopback destinations only and blocks external
  destinations with HTTP 403.
- The addon does not inspect or log request/response bodies, authorization
  headers, cookies, Set-Cookie values, or query strings.
- Do not enable mitmproxy flow dumps, HAR exports, body logging, or traffic
  recording. Do not install the test CA on a device used for real accounts.
- Never intercept real Microsoft or Google sign-in credentials.
- Do not weaken certificate validation in AuthPlatform to make interception
  work. The production API and production secrets are out of scope.

## Run the proxy locally

Start AuthPlatform in a dedicated local test configuration on port 3000. Do
not point this harness at Render or another production/staging environment.

From this directory, create and activate a Python virtual environment, then
install the test dependencies:

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r mitmproxy/requirements.txt
```

Start the reverse proxy in a second terminal:

```sh
mitmdump --quiet --mode reverse:http://127.0.0.1:3000 \
  --listen-host 127.0.0.1 --listen-port 8080 \
  --set flow_detail=0 \
  -s mitmproxy/local_only_proxy.py
```

Send a synthetic test request through the proxy:

```sh
curl --noproxy "" http://127.0.0.1:8080/health
```

The proxy is an HTTP reverse proxy for the local development server. If the
local server does not expose `/health`, substitute a harmless, existing
health or test route. The proxy is not an identity provider and does not
create test users.

## Run the proxy policy tests

```sh
python -m pytest -q mitmproxy/test_local_only_proxy.py
```

The tests verify that localhost and loopback destinations are permitted and
external or lookalike hostnames are blocked.

## Security test coverage and limits

The proxy policy tests establish destination isolation; they do **not** prove
that OAuth, TLS, token replay, or session controls are secure. Those require
dedicated Swift integration tests with a mock identity provider and synthetic
tokens:

1. OAuth state is single-use, expires, and is bound to the initiating session.
2. PKCE rejects a missing or incorrect verifier.
3. OIDC nonce, issuer, audience, signature, and expiry are validated.
4. Invalid TLS certificates are rejected by the test client; do not disable
   certificate verification.
5. Access and refresh tokens, passwords, cookies, and authorization headers
   never appear in application logs.
6. Session expiry and revocation are enforced.
7. Concurrent refresh operations do not reuse or overwrite rotated tokens.

The current local AuthPlatform redirect may use plain HTTP on loopback. A
loopback HTTP proxy session does not test TLS certificate validation. Perform
TLS tests against a dedicated local HTTPS test server or mock identity
provider with a test-only CA, and trust that CA only in the isolated test
client. Never install that CA on a production device.

## Operational boundary

The proxy is optional developer tooling. It is not started by the Vapor
application, does not modify the existing API workflow, does not access the
production database, and does not enable OneDrive. Keep
`ONEDRIVE_ENABLED=false` while the OneDrive feature remains under review.
