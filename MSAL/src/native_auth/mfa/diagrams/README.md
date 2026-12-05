# MFA manager sequence diagrams

These diagrams describe `MSALNativeAuthMFAManager` orchestration, including host-facing SDK calls and SAS operations:

- [V2 push-token updates](token-update.md): callback-driven waiting, reported-failure recovery, cancellation, and overlapping updates.
- [QR/manual enrollment](enrollment.md): validation before activation returns, the one-second grace period, and late pushes.

GitHub renders the Mermaid blocks. Xcode displays the Markdown source under the MFA `diagrams` group; these files have no target membership and are not framework resources.

## Scope and conventions

- The host forwards APNs notifications using `handlePushNotification(payload:)`. The SDK does not receive APNs notifications directly.
- SAS arrows identify service operations behind the [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift). This manager layer contains fail-closed dependency placeholders; concrete clients, networking, and storage are supplied in later implementation layers.
- The diagrams describe source behavior, not evidence of live service success or an APNs delivery guarantee.
- HTTP timeouts still apply. A validation-wait policy does not extend an individual network request's timeout.
- Storage failures and unrelated error paths are omitted from the main sequences. Success requires the corresponding local persistence to succeed.
- Concurrent public calls can resume in either order; the arrows do not promise completion ordering or a particular callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).
