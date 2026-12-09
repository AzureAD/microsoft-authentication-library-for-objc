# MFA manager sequence diagrams

These diagrams cover the manager foundation and token-update orchestration implemented in this layer:

| Public API | Sequence diagram |
|---|---|
| `shared` | [Shared manager access](#shared-manager-access) |
| `registeredAuthMethods()` | [Local registration reads](registered-methods.md) |
| `updatePushRegistration(deviceToken:apnsEnvironment:)` | [V2 push-token updates](token-update.md) |
| `handlePushNotification(payload:)` (token validation only) | [Token-validation callbacks](token-update.md) |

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
- `updatePushRegistration` remembers the latest observation in memory and updates registrations sequentially through V2 validation before advancing global token history, deferring global publication if an initially empty account token fails V2. Confirmed account updates are retained in memory and saved best-effort. `handlePushNotification` handles token-validation callbacks and unrelated notifications; authentication and enrollment notification processing remain fail-closed.
- `registerAuthMethod`, `pullPendingNotifications`, `respond` and `deleteAuthMethod` remain explicit not-implemented stubs. Their implementation and diagrams belong to later layers.
- Arrows to `SAS` use exact wire-operation names, not abbreviated SDK method names, including the `Request` suffix on V2 token-change operations.
- Within Mermaid labels, use words or commas instead of literal semicolons: Mermaid treats semicolons as statement separators.
- The diagrams describe source behavior, not evidence of live service success. Concurrent calls do not imply a particular completion order or callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).
