# QR and manual-code enrollment

The host calls `registerAuthMethod(registrationParameters:)` with decoded QR content or a manual activation code and URL. A persisted APNs token is required first.

New enrollment validation pushes are accepted only while `ActivateNew` is in flight. After activation succeeds, validation that was already accepted gets up to one second to finish. This is a grace period for an HTTP response, not an extra window for receiving pushes.

## Validation finishes before activation returns

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS
    participant APNs

    App->>SDK: registerAuthMethod(registrationParameters:)
    SDK->>SAS: ActivateNew
    Note over SDK,SAS: Activation request remains in flight
    SAS->>APNs: Enrollment validation push
    APNs-->>App: Deliver push
    App->>SDK: handlePushNotification(payload:)
    SDK->>SAS: PhoneAppValidateDeviceToken
    SAS-->>SDK: Validation metadata
    SDK->>SDK: Save validation result
    SDK-->>App: handlePushNotification returns []

    SAS-->>SDK: ActivateNew success
    SDK->>SDK: Stop accepting new enrollment validation pushes
    Note over SDK: Validation already complete; no grace delay
    SDK->>SAS: ConfirmActivation
    SAS-->>SDK: Registration ID
    SDK->>SDK: Save registration
    SDK-->>App: registerAuthMethod succeeds
```

## Activation returns while validation is still in flight

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: registerAuthMethod(registrationParameters:)
    SDK->>SAS: ActivateNew
    App->>SDK: handlePushNotification(payload:) for validation push
    SDK->>SAS: PhoneAppValidateDeviceToken
    SAS-->>SDK: ActivateNew success
    SDK->>SDK: Close admission of new validation pushes
    Note over SDK: Start one-second grace for accepted validation

    alt Validation completes within grace
        SAS-->>SDK: Validation metadata
        SDK->>SDK: Save validation and cancel grace timer
        SDK-->>App: handlePushNotification returns []
        SDK->>SAS: ConfirmActivation
        SAS-->>SDK: Registration ID
        SDK->>SDK: Save registration
        SDK-->>App: registerAuthMethod succeeds
    else Grace expires first
        SDK-->>App: registerAuthMethod fails
        Note over SDK,SAS: No automatic ConfirmActivation
        SAS-->>SDK: Validation metadata arrives later
        SDK->>SDK: Save result from already-accepted request
        SDK-->>App: handlePushNotification returns []
        Note over App,SDK: Explicit same-input retry can resume from complete saved results
    end
```

The manager verifies the validation identity against activation before confirming. A validation failure does not produce a successful registration.

## The push arrives only after activation returns

This is the same kind of enrollment validation push as above, but the manager has not accepted it or sent `PhoneAppValidateDeviceToken` before activation returns.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS
    participant APNs

    App->>SDK: registerAuthMethod(registrationParameters:)
    SDK->>SAS: ActivateNew
    SAS-->>SDK: ActivateNew success
    SDK->>SDK: Close admission of new validation pushes
    Note over SDK: One-second grace starts but cannot admit a new push

    APNs-->>App: Late enrollment validation push
    App->>SDK: handlePushNotification(payload:)
    SDK-->>App: Reject unexpected notification
    Note over SDK,SAS: No PhoneAppValidateDeviceToken request

    SDK->>SDK: Grace expires without validation
    SDK-->>App: registerAuthMethod fails
    Note over SDK,SAS: No ConfirmActivation
```

If no push arrives at all, enrollment likewise fails after the grace period. If `ActivateNew` fails, new-push admission closes and its error is returned without starting the grace period.

## Recovery boundaries

- A late push cannot reopen enrollment, even after restarting the manager or process.
- Already-accepted validation can finish saving after the caller times out or cancels. It does not automatically confirm enrollment.
- An explicit retry with the same activation input can resume only when the saved activation and validation results are complete and confirmation is not unresolved.
- Incomplete checkpoints or uncertain activation/confirmation outcomes block replay. A new activation input cannot replace a pending enrollment.
- The one-second value follows the researched Authenticator QR flow. It is not a SAS protocol requirement or an APNs delivery guarantee.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `enrollAccount`, `processNotification`, `waitForValidation`.
- [Validation metadata](../network/sas/MSALNativeAuthSASValidationResult.swift): `username`, `accountName`, `groupKey`, `dosPreventer`.
- [SAS operations](../network/sas/client/MSALNativeAuthSASClient.swift): `activate`, `validateDeviceToken`, `confirmActivation`.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): early validation, in-flight validation within/beyond grace, late/restarted pushes, and activation failure.
