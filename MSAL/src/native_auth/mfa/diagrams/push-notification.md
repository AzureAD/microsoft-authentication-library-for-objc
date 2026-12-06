# Handle a forwarded push notification

The host passes Apple's unmodified `userInfo` to `handlePushNotification(payload:isolation:)`, normally omitting the defaulted `isolation` argument. Parsing occurs on the caller's actor before the manager processes the normalized result. Never log the payload.

The client participant is the SAS contract, backed by the concrete legacy client by default; Keychain storage is implemented. Concrete EEID support is outside this layer. These sequences describe manager orchestration, not live-service or APNs delivery guarantees.

```mermaid
sequenceDiagram
    participant APNs
    participant App
    participant SDK as MFA Manager
    participant Client as SAS client

    APNs-->>App: Deliver notification userInfo
    App->>SDK: handlePushNotification(payload: userInfo)
    SDK->>Client: Parse supported fields without stringifying arbitrary values
    Client-->>SDK: Unrelated, authentication, validation, or parsing error
    SDK->>SDK: Enter error boundary; consume parse result and load state
    alt Unrelated notification
        SDK-->>App: []
    else Authentication notification
        SDK->>SDK: Fetch or reuse a validated session
        Note over SDK,Client: Expanded in the authentication sequence below
        SDK-->>App: [original session object]
    else Validation notification
        SDK->>SDK: Require matching pending scenario and callback context
        alt Matching callback already processing
            SDK-->>App: [] without another SAS request
        else Callback accepted
            SDK->>SDK: Reserve validation callback
            alt Token-change validation
                SDK->>Client: completeDeviceTokenChange with captured account and token
                Client-->>SDK: Confirmed completion
                SDK->>SDK: Retain confirmed account token; save best-effort under live attempt guard
            else Enrollment validation accepted while activation is in flight
                SDK->>Client: validateDeviceToken
                Client-->>SDK: Validation metadata
                SDK->>SDK: Retain result only for the live enrollment flow
            end
            SDK->>SDK: Settle validation and resume any waiting initiating call
            SDK-->>App: []
        end
    end
```

Malformed recognized payloads, failed state reads and invalid callback context throw rather than following a success arrow. An unrelated notification still passes cancellation/storage checks. A validation failure settles an active waiter with a failure; it is not an authentication session. Completed or mismatched callbacks are rejected, not treated as the in-flight duplicate case shown above. A confirmed account-token save is best-effort: failure logs a sanitized warning and retains the update in memory, without failing the callback solely for that write. Global-token publication belongs to the initiating update loop.

See [enrollment](enrollment.md) for the activation-response boundary and grace period, and [token updates](token-update.md) for delayed completion after cancellation. Those initiating calls and the callback can resume independently; no completion order is promised.

## Authentication notification

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Client as SAS client

    App->>SDK: Forward an authentication notification
    SDK->>SDK: Load state and reject cached completion
    alt Original live session already cached
        SDK->>SDK: Validate captured registration generation and known expiry
        SDK->>SDK: Refresh in-progress cache order
        SDK-->>App: Same session object, without refreshing its snapshot
    else No cached session
        SDK->>SDK: Require current observation or global activated fallback
        opt Enhanced projection enabled and fields present
            SDK->>Client: Project enhanced fields
            Client-->>SDK: Bound challenge or no projection
        end
        alt Complete supported projection
            Note over SDK,Client: No initial details request
        else Incomplete, unmatched, absent fields or projection disabled
            SDK->>Client: fetchAuthenticationChallenge
            Client-->>SDK: Validated challenge details
        end
        SDK->>SDK: Recheck GUID, registration generation, identity, policy and expiry
        SDK->>SDK: Reconcile a concurrent session or create a bound session
        SDK->>SDK: Refresh changed metadata best-effort; retain session in memory
        SDK-->>App: [original session object]
    end
```

Unsupported policy and binding failures throw; they do not trigger a weaker fallback. Enhanced projection is an opt-in SAS contract whose default returns no projection. The concrete legacy client supports complete Authenticator-shaped enhanced pushes, validates their endpoint and account binding, and leaves device-based pushes disabled. Incomplete or unmatched fields fall back to `PhoneAppAuthentication`. A concurrent response cannot replace an issued context with conflicting identity or policy. Known expiration is checked at issuance and reuse without inventing a deadline or extending it on duplicate delivery.

The handler never presents UI or submits approval/denial. Delivery or tapping a notification is not consent. The host interprets explicit actions and invokes [`respond(authSession:action:appLock:)`](decision.md) separately with the original session object and a host verifier when local or SAS App Lock is required. Verification is bound to that session during approval, not notification delivery. Forwarding/awaiting this call does not extend iOS background execution or system callback deadlines. Active sessions are not persisted.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `handlePushNotification`, `processNotification`, `fetchAuthSession`, `completeValidation`.
- [SAS notification and client contract](../network/sas/client/MSALNativeAuthSASClient.swift).
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testHandlePushNotification`, `testEnhancedPush`, and validation-correlation cases.
