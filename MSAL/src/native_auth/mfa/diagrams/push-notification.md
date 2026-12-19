# Handle a forwarded push notification

The host passes Apple's unmodified `userInfo` to `handlePushNotification(payload:isolation:)`, normally omitting the defaulted `isolation` argument. The parser validates the callback URL against the selected service's endpoint rules on the caller's actor, before the manager processes the notification. Never log the payload.

The SDK participant includes the selected Legacy or EEID SAS client. Parsing and enhanced projection are local SDK operations; arrows to SAS show exact wire-operation names. These sequences describe manager orchestration, not live-service or APNs delivery guarantees.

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
        SDK->>SDK: Check for a duplicate or issue a validated session
        Note over SDK,SAS: Expanded in the authentication sequence below
        SDK-->>App: [new session] or [] for an active duplicate
    else Validation notification
        SDK->>SDK: Require matching pending scenario and callback context
        alt Matching callback already processing
            SDK-->>App: [] without another SAS request
        else Callback accepted
            SDK->>SDK: Reserve validation callback
            alt Token-change validation
                SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2Request
                SAS-->>SDK: Confirmed completion
                SDK->>SDK: Retain confirmed account token, save best-effort under live attempt guard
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

For both Legacy and EEID, `userObjectId` is optional on validation pushes. When supplied, it must match the pending account's object ID or its SHA-256 hash for enrollment or token rotation.

Malformed recognized payloads, failed state reads and invalid callback context throw rather than following a success arrow. An unrelated notification still passes cancellation/storage checks. A validation failure settles an active waiter with a failure; it is not an authentication session. Completed or mismatched callbacks are rejected, not treated as the in-flight duplicate case shown above. A confirmed account-token save is best-effort: failure logs a sanitized warning and retains the update in memory, without failing the callback solely for that write. Global-token publication belongs to the initiating update loop.

See [enrollment](enrollment.md) for the activation-response boundary and grace period, and [token updates](token-update.md) for delayed completion after cancellation. Those initiating calls and the callback can resume independently; no completion order is promised.

## Authentication notification

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: Forward an authentication notification
    SDK->>SDK: Load state and reject cached completion
    alt Original live session already cached
        SDK->>SDK: Validate captured registration generation and known expiry
        SDK->>SDK: Refresh in-progress cache order
        SDK-->>App: [] without fetching details
    else No cached session
        SDK->>SDK: Require current observation or global activated fallback
        opt Enhanced fields present
            SDK->>SDK: Validate policy and bind the account
        end
        alt Complete supported projection
            Note over SDK,SAS: Use the snapshot locally, SAS still validates the decision
        else Incomplete, unmatched or absent fields
            SDK->>SAS: PhoneAppAuthentication
            SAS-->>SDK: Validated challenge details
        end
        SDK->>SDK: Recheck GUID, registration generation, identity, policy and expiry
        alt Matching active session issued during lookup
            SDK-->>App: []
        else Still new
            SDK->>SDK: Refresh changed metadata best-effort and retain session in memory
            SDK-->>App: [new session]
        end
    end
```

Pushes for an active session already issued by push or [polling](pending-notifications.md) return `[]`. Overlapping requests can both fetch details, but only the first to issue the session returns it. Expired, completed or submitting sessions still produce `isInvalidChallenge` rather than an empty success.

Both clients can skip `PhoneAppAuthentication` for a [complete enhanced push](README.md#enhanced-authentication-pushes). Legacy leaves device-based pushes disabled. Both clients support ordinary approval and number matching. Partial or malformed entropy values fail rather than falling back to ordinary approval. Incomplete metadata or an unmatched registration triggers a fetch using the server's policy, including App Lock. Unsupported policy or conflicting tenant identity fails. Known expiration is checked at issuance and reuse without extending it on duplicate delivery.

The handler never presents UI or submits approval/denial. Delivery or tapping a notification is not consent. The host interprets explicit actions and invokes [`respond(authSession:action:)`](decision.md) separately with the original session object. Forwarding/awaiting this call does not extend iOS background execution or system callback deadlines. Active sessions are not persisted.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `handlePushNotification`, `processNotification`, `fetchAuthSession`, `completeValidation`.
- [Shared APNs payload parser](../notification/MSALNativeAuthMFANotification.swift).
- [SAS endpoint and challenge operations](../network/sas/client/shared/MSALNativeAuthSASClient.swift).
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testHandlePushNotification`, `testLegacyEnhancedPush`, `testEEIDEnhancedPush`, `testEnhancedPush`, and validation-correlation cases.
