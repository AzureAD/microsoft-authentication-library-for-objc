# Handle a forwarded push notification

The host passes Apple's unmodified `userInfo` to `handlePushNotification(payload:isolation:)`, normally omitting the defaulted `isolation` argument. The parser validates the callback URL against the selected service's endpoint rules on the caller's actor, before the manager processes the notification. Never log the payload.

```mermaid
sequenceDiagram
    participant APNs
    participant App
    participant SDK as MFA Manager
    participant SAS

    APNs-->>App: Deliver notification userInfo
    App->>SDK: handlePushNotification(payload: userInfo)
    SDK->>SDK: Parse supported fields locally without stringifying arbitrary values
    SDK->>SDK: Enter error boundary, consume parse result and load state
    alt Unrelated notification
        SDK-->>App: []
    else Authentication notification
        SDK->>SDK: Fetch or reuse a validated session
        Note over SDK,SAS: Expanded in the authentication sequence below
        SDK-->>App: [original session object]
    else Validation notification
        SDK->>SDK: Require matching pending scenario and callback context
        alt Matching callback already processing
            SDK-->>App: [] without another SAS request
        else Callback accepted
            SDK->>SDK: Reserve validation callback
            alt Token-change validation
                SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2Request
                SAS-->>SDK: Confirmed completion
                SDK->>SDK: Retain confirmed account token and save best-effort
            else Enrollment validation accepted while activation is in flight
                SDK->>SAS: PhoneAppValidateDeviceToken
                SAS-->>SDK: Validation metadata
                SDK->>SDK: Retain result only for the live enrollment flow
            end
            SDK->>SDK: Settle validation and resume any waiting initiating call
            SDK-->>App: []
        end
    end
```

Malformed recognized payloads, failed state reads and invalid callback context throw rather than following a success arrow. An unrelated notification still passes cancellation/storage checks. A validation failure settles an active waiter with a failure; it is not an authentication session. Completed or mismatched callbacks are rejected, not treated as the in-flight duplicate case shown above.

See [enrollment](enrollment.md) for the activation-response boundary and grace period, and [token updates](token-update.md) for delayed completion after cancellation. Those initiating calls and the callback can resume independently; no completion order is promised.

## Authentication notification

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: Forward an authentication notification
    SDK->>SDK: Reject cached completion and check registration and known expiry
    alt Original live session already cached
        SDK->>SDK: Validate captured context and refresh in-progress cache order
        SDK-->>App: Same session object, without refreshing its snapshot
    else No cached session
        SDK->>SDK: Require current observed or persisted activated token
        SDK->>SDK: Project enhanced fields locally when present
        alt Complete supported projection
            SDK->>SDK: Use bound challenge without a SAS request
        else Incomplete, unmatched or absent fields
            SDK->>SAS: PhoneAppAuthentication
            SAS-->>SDK: Validated challenge details
        end
        SDK->>SDK: Recheck GUID, registration generation, identity, policy and expiry
        SDK->>SDK: Reconcile a concurrent session or create a bound session
        SDK->>SDK: Refresh changed metadata best-effort and retain session in memory
        SDK-->>App: [original session object]
    end
```

Unsupported policy and binding failures throw; they do not trigger a weaker fallback. EEID requires a nonblank `sasSessionId` for enhanced projection and otherwise retrieves details. A concurrent response cannot replace an issued context with conflicting identity or policy.

The handler never presents UI or submits approval/denial. Delivery or tapping a notification is not consent. The host interprets explicit actions and invokes [respond](decision.md) separately. Forwarding/awaiting this call does not extend iOS background execution or system callback deadlines. Active sessions are not persisted.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `handlePushNotification`, `processNotification`, `fetchAuthSession`, `completeValidation`.
- [Shared APNs payload parser](../notification/MSALNativeAuthMFANotification.swift).
- [SAS endpoint and challenge operations](../network/sas/client/MSALNativeAuthSASClient.swift).
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testHandlePushNotification`, `testEnhancedPush`, and validation-correlation cases.
