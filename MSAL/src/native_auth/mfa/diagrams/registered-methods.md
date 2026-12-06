# Read registered authentication methods

`registeredAuthMethods()` returns display metadata from the manager's local snapshot. It does not contact SAS, acquire an OAuth token, or check whether a method still exists remotely.

In this foundation layer, the shared manager's Keychain dependency is still a fail-closed placeholder. The successful storage path below describes operation with an injected storage implementation, as exercised by the authored regression tests.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Storage as SDK storage

    App->>SDK: registeredAuthMethods()
    SDK->>SDK: Establish operation correlation and check cancellation
    alt Snapshot already cached
        SDK->>SDK: Use cached registrations
    else First state read
        SDK->>Storage: Load stored snapshot
        Storage-->>SDK: Accounts and token state
        SDK->>SDK: Ignore legacy pending enrollment and cache snapshot
    end
    SDK->>SDK: Project registration ID, account name and username
    SDK-->>App: Registration results, or [] when no accounts exist
```

Cancellation is checked even on a cache hit. A storage failure throws through the manager's error boundary rather than returning an empty list. Reading does not write a migration or include pending enrollments, secrets, device tokens or active sign-in sessions.

The snapshot is process-local once loaded. A result is not proof of server-side registration or successful sign-in; this API does not refresh other processes' changes.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `registeredAuthMethods`, `readRegistrations`, `loadState`, `withErrorMapping`.
- [Registration result](../../public/mfa/MSALNativeAuthMFARegistrationResult.swift).
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testRegisteredAuthMethods` cases.
