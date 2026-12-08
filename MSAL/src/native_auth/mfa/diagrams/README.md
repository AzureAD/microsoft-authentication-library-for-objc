# MFA manager sequence diagrams

These diagrams cover the `MSALNativeAuthMFAManager` foundation, token-update, and enrollment orchestration implemented in this layer:

| Public API | Sequence diagram |
|---|---|
| `shared` | [Shared manager access](#shared-manager-access) |
| `registeredAuthMethods()` | [Local registration reads](registered-methods.md) |
| `updatePushRegistration(deviceToken:apnsEnvironment:)` | [V2 push-token updates](token-update.md) |
| `registerAuthMethod(registrationParameters:)` | [QR/manual enrollment](enrollment.md) |
| `handlePushNotification(payload:)` (validation routing only) | [Token-validation callbacks](token-update.md) and [enrollment-validation callbacks](enrollment.md) |

GitHub renders the Mermaid blocks. Xcode displays the Markdown source under the MFA `diagrams` group; these files have no target membership and are not framework resources.

## Shared manager access

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager

    App->>SDK: MSALNativeAuthMFAManager.shared
    opt First access in this process
        SDK->>SDK: Initialize legacy SAS and Keychain storage placeholders
    end
    SDK-->>App: Same shared actor instance
    Note over App,SDK: Use this instance for all manager operations and APNs callbacks
```

There is no public initializer or public adapter-selection API. This singleton coordinates one process, not other apps or extensions. Tests retain internal dependency injection.

## Scope and conventions

- `registeredAuthMethods` reads and caches the injected storage snapshot, checks cancellation and maps SDK failures through the operation error boundary. It does not contact a server or write storage.
- The shared instance's SAS and Keychain dependencies remain fail-closed placeholders. Accessing `shared` does not load storage; a registration read through its default storage throws rather than fabricating an empty result.
- `updatePushRegistration` remembers the latest observation in memory and updates registrations sequentially through V2 validation before advancing global token history, deferring global publication if an initially empty account token fails V2. Confirmed account updates are retained in memory and saved best-effort. `handlePushNotification` handles token/enrollment-validation callbacks and unrelated notifications; authentication notification processing remains fail-closed.
- `registerAuthMethod` uses the current APNs observation or global activated fallback and seeds the global activated token only if missing and no stored account still has an empty token after replacing or adding the confirmed registration. This preserves V2 validation on retry for unconfirmed empty-token accounts. It keeps activation and validation in memory, accepts new enrollment validation only while activation is in flight, and gives already-accepted validation a one-second grace period after activation returns. It confirms with the service before persisting the registration; late pushes cannot reopen enrollment.
- `pullPendingNotifications`, `respond` and `deleteAuthMethod` remain explicit not-implemented stubs. Their implementation and diagrams belong to later layers.
- Validation callbacks retain their own operation correlation ID and log a link to the initiating operation. Callback cancellation becomes validation interruption for a still-active waiter, not an invented network failure. Unknown callback failures use a bounded internal category; provider errors remain untouched and unlogged.
- The host forwards APNs notifications using `handlePushNotification(payload:)`. The SDK does not receive APNs notifications directly.
- SAS arrows identify service operations behind the [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift). This manager layer contains fail-closed dependency placeholders; concrete clients, networking, and storage are supplied in later implementation layers.
- Arrows to `SAS` use exact wire-operation names, not abbreviated SDK method names, including the `Request` suffix on V2 token-change operations.
- Within Mermaid labels, use words or commas instead of literal semicolons: Mermaid treats semicolons as statement separators.
- The diagrams describe source behavior, not evidence of live service success or an APNs delivery guarantee.
- HTTP timeouts still apply. A validation-wait policy does not extend an individual network request's timeout.
- Storage failures and unrelated error paths are omitted from the main sequences. Enrollment requires local persistence before returning a registration.
- Concurrent public calls can resume in either order; the arrows do not promise completion ordering or a particular callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).
