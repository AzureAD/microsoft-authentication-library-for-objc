# V2 push-token updates

The host supplies each APNs token through `updatePushRegistration(deviceToken:apnsEnvironment:)` and forwards validation pushes through `handlePushNotification(payload:)`.

After a successful start request, the manager waits for validation without a local 120-second deadline. This is a silent maintenance flow, not enrollment.

## Delayed validation succeeds

This sequence shows one registration. Registrations needing an update are processed sequentially; if none need updating, the method saves the token and returns without a SAS request.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS
    participant APNs

    App->>SDK: updatePushRegistration(deviceToken: A, apnsEnvironment: environment)
    SDK->>SDK: Save latest token and pending attempt
    SDK->>SAS: PhoneAppStartDeviceTokenChangeV2
    SAS-->>SDK: Success
    Note over App,SDK: Caller stays pending; no local validation deadline

    SAS->>APNs: Validation push
    APNs-->>App: Deliver push, possibly much later
    App->>SDK: handlePushNotification(payload:)
    SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2
    SAS-->>SDK: Success
    SDK->>SDK: Persist confirmed token A and settle attempt
    SDK-->>App: handlePushNotification returns []
    SDK-->>App: updatePushRegistration succeeds
```

Validation can also finish before the start request returns. The manager retains that early result and consumes it after the start succeeds.

## Cancellation ends the wait, not the pending attempt

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS
    participant APNs

    App->>SDK: updatePushRegistration(deviceToken: A, apnsEnvironment: environment)
    SDK->>SAS: PhoneAppStartDeviceTokenChangeV2
    SAS-->>SDK: Success
    App->>SDK: Cancel the calling Swift task
    SDK-->>App: updatePushRegistration throws CancellationError
    Note over SDK: Retain unsettled attempt A

    SAS->>APNs: Validation push for A
    APNs-->>App: Deliver delayed push
    App->>SDK: handlePushNotification(payload:)
    SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2
    SAS-->>SDK: Success
    SDK->>SDK: Persist confirmed token A
    SDK-->>App: handlePushNotification returns []
    Note over App,SDK: The cancelled call does not later report success
```

Without a push or cancellation, the caller can remain pending indefinitely. Cancellation does not cancel or roll back a server-side token change, and does not itself unblock another update.

## A newer token does not start a parallel update

If token B arrives while A is unsettled:

1. `updatePushRegistration(deviceToken: B, apnsEnvironment:)` saves B as the latest token.
2. It reports an operation-in-progress error without sending a start request for B.
3. A's validation still uses A, not B, and persists A on confirmed completion.
4. If A's original caller is still waiting, it detects that the latest token changed and reports an operation-in-progress error rather than reporting the whole update successful.

B is not automatically queued. A later explicit call can attempt B after A settles. A process restart can start a fresh attempt from the latest supplied token, but does not prove that an earlier server operation failed or guarantee recovery.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `updateDeviceToken`, `processNotification`, `waitForValidation`, `persistConfirmedTokenChange`.
- [SAS operations](../network/sas/client/MSALNativeAuthSASClient.swift): `startDeviceTokenChange`, `completeDeviceTokenChange`.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): token-update waiting, cancellation, early/duplicate callbacks, and newer-token overlap.
