# MFA manager sequence diagrams

These diagrams describe the extracted `MSALNativeAuthMFAManager` enrollment and token-update orchestration, including host-facing SDK calls and SAS operations:

- [V2 push-token updates](token-update.md): callback-driven waiting, reported-failure recovery, cancellation, and overlapping updates.
- [QR/manual enrollment](enrollment.md): validation before activation returns, the one-second grace period, and late pushes.

GitHub renders the Mermaid blocks. Xcode displays the Markdown source under the MFA `diagrams` group; these files have no target membership and are not framework resources.

## Scope and conventions

- This extraction implements local registration reads, token updates, enrollment, and their validation callbacks. Discovery, decisions, deletion, and authentication notification processing remain fail-closed contracts.
- Validation callbacks retain their own operation correlation ID and log a link to the initiating operation. Callback cancellation becomes validation interruption for a still-active waiter, not an invented network failure. Unknown callback failures use a bounded internal category; provider errors remain untouched and unlogged.
- Use `MSALNativeAuthMFAManager.shared` instead of public direct construction. The singleton coordinates only one process. Tests retain internal dependency injection.
- The host forwards APNs notifications using `handlePushNotification(payload:)`. The SDK does not receive APNs notifications directly.
- SAS arrows identify service operations behind the [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift). This manager layer contains fail-closed dependency placeholders; concrete clients, networking, and storage are supplied in later implementation layers.
- The diagrams describe source behavior, not evidence of live service success or an APNs delivery guarantee.
- HTTP timeouts still apply. A validation-wait policy does not extend an individual network request's timeout.
- Storage failures and unrelated error paths are omitted from the main sequences. Enrollment requires local persistence before returning a registration.
- Concurrent public calls can resume in either order; the arrows do not promise completion ordering or a particular callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).
