# MFA manager sequence diagrams

These diagrams describe the extracted `MSALNativeAuthMFAManager` enrollment and token-update orchestration, including host-facing SDK calls and SAS operations. The notes below also describe session discovery and authentication pushes:

- [V2 push-token updates](token-update.md): callback-driven waiting, reported-failure recovery, cancellation, and overlapping updates.
- [QR/manual enrollment](enrollment.md): validation before activation returns, the one-second grace period, and late pushes.

GitHub renders the Mermaid blocks. Xcode displays the Markdown source under the MFA `diagrams` group; these files have no target membership and are not framework resources.

## Scope and conventions

- This extraction implements local registration reads, token updates, enrollment, pending-session discovery, and validation/authentication push handling. Decisions and deletion remain fail-closed contracts. References to responses and deletion in API contracts describe later layers, not implemented behavior here.
- Validation callbacks retain their own operation correlation ID and log a link to the initiating operation. Callback cancellation becomes validation interruption for a still-active waiter, not an invented network failure. Unknown callback failures use a bounded internal category; provider errors remain untouched and unlogged.
- Use `MSALNativeAuthMFAManager.shared` instead of public direct construction. The singleton coordinates only one process. Tests retain internal dependency injection.
- The host forwards APNs notifications using `handlePushNotification(payload:)`. The SDK does not receive APNs notifications directly.
- SAS arrows identify service operations behind the [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift). This manager layer contains fail-closed dependency placeholders; concrete clients, networking, and storage are supplied in later implementation layers.
- The diagrams describe source behavior, not evidence of live service success or an APNs delivery guarantee.
- HTTP timeouts still apply. A validation-wait policy does not extend an individual network request's timeout.
- Storage failures and unrelated error paths are omitted from the main sequences. Enrollment requires local persistence before returning a registration.
- Concurrent public calls can resume in either order; the arrows do not promise completion ordering or a particular callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).

## Pending-notification polling

An on-demand polling pass checks equivalent wire queries once and finishes after the first positive discovery. It returns at most one session; it does not continue checking other accounts after finding that result. The SAS client determines request equivalence, and the manager also requires exact destination equality.

Recognized no-work discovery results continue to the next query. A positive discovery whose details are protocol-classified as expired or use unsupported policy ends the pass with no session. This does not mean every account has no pending request. Other service errors, transport failures, cancellation, malformed responses, account/endpoint mismatches and storage failures remain errors. These polling-only rules do not suppress push or decision failures, add retries, or migrate usernames.

The internal pending-notification parity gate is enabled for this experimental implementation. Disabling it preserves the manager's prior collection-or-error orchestration.

## Endpoint resolution and metadata

Challenge metadata refresh follows Authenticator: nonempty changed display/routing values update the account, while empty values preserve it. Nonempty DOS values are retained on every refresh. The snapshot store combines account/DOS persistence best-effort; a failed write logs a sanitized warning and preserves the validated in-memory session. This does not make enrollment persistence best-effort.

The manager asks its SAS client to resolve a destination for each new polling query or token-change start. Discovery, selection and derived routing caches belong to that client, not the manager. Active authentication sessions and token-change attempts retain their captured destinations independently. Concrete SAS routing, networking, and storage remain fail-closed placeholders in this layer.

## Enhanced authentication pushes

Complete Authenticator-shaped enhanced pushes can provide challenge details without an initial SAS `PhoneAppAuthentication` request. The SAS client validates the route, matches a local registration, checks supported policy and constructs any protocol-specific decision context. Incomplete data or an unmatched account falls back to the existing SAS lookup; unsupported policy does not silently become a weaker challenge. Polling still retrieves details from SAS.

The internal enhanced-push gate is enabled for this experimental implementation. Disabling it retains fetch-first behavior. Clients without enhanced-push support return no projection and use the same fallback.

Push `expiration` is a Unix-seconds deadline, checked at issuance and duplicate reuse (`now >= expiration` is expired). SAS responses without an expiration retain an unknown deadline; the SDK invents no TTL, countdown or timer. Response-time validation belongs to the later decision layer.

Duplicate delivery reuses the exact original object and never refreshes its endpoint, credentials or deadline. Contexts are tied to their registration's in-memory generation and discarded when that registration is replaced. A concurrent details response with conflicting identity or supported policy is rejected without replacing the already-issued context.

No active session or expiry is stored on disk. After restart, a complete push can create a new session locally; other requests fetch details again. An object issued by another manager remains invalid.
