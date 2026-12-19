# QR and manual-code enrollment

The host calls `registerAuthMethod(registrationParameters:)` with decoded QR content or a manual activation code and URL. The parameters preserve the supplied text. Registration parses it before loading storage or calling SAS; the SAS client is responsible for validating the destination before sending activation or confirmation requests. The manager uses the current in-memory APNs observation, falling back to the global activated token when no observation exists. If neither exists, enrollment fails with `isPushTokenMissing`.

New enrollment validation pushes are accepted only while `ActivateNew` is in flight. After activation succeeds, validation that was already accepted gets up to one second to finish. This is a grace period for an HTTP response, not an extra window for receiving pushes.

Pending activation and validation results live only in memory, following Authenticator's QR/manual flow. The manager writes the account only after `ConfirmActivation` succeeds. A later call after failure or restart starts a fresh activation, not a durable continuation.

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
    SDK->>SDK: Retain validation result in memory
    SDK-->>App: handlePushNotification returns []

    SAS-->>SDK: ActivateNew success
    SDK->>SDK: Stop accepting new enrollment validation pushes
    Note over SDK: Validation already complete with no grace delay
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
        SDK->>SDK: Retain validation in memory and cancel grace timer
        SDK-->>App: handlePushNotification returns []
        SDK->>SAS: ConfirmActivation
        SAS-->>SDK: Registration ID
        SDK->>SDK: Save registration
        SDK-->>App: registerAuthMethod succeeds
    else Grace expires first
        SDK-->>App: registerAuthMethod fails
        Note over SDK,SAS: No automatic ConfirmActivation
        SAS-->>SDK: Validation metadata arrives later
        SDK->>SDK: Discard result and release transient validation state
        SDK-->>App: handlePushNotification returns []
        Note over App,SDK: Another enrollment starts from ActivateNew and validates again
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

## Failure, restart, and persistence

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS
    participant Storage

    App->>SDK: registerAuthMethod(registrationParameters:)
    SDK->>SAS: ActivateNew
    App->>SDK: handlePushNotification(payload:) for validation push
    SDK->>SAS: PhoneAppValidateDeviceToken
    SAS-->>SDK: Validation metadata
    SAS-->>SDK: ActivateNew success
    Note over SDK,Storage: No pending enrollment writes
    SDK->>SAS: ConfirmActivation
    alt Confirmation fails
        SAS-->>SDK: Error
        SDK-->>App: Throw error and release flow state
    else Confirmation succeeds
        SAS-->>SDK: Registration ID
        SDK->>Storage: Save confirmed account
        alt Save succeeds
            Storage-->>SDK: Saved
            SDK-->>App: Return registration
        else Save fails
            Storage-->>SDK: Storage error
            SDK-->>App: Throw error and release flow state
            Note over App,SAS: Remote registration may exist without a local account
        end
    end
    Note over App,SDK: After failure or restart, an explicit new call starts a fresh flow
```

- Failure or cancellation does not write a resumable enrollment checkpoint. Existing confirmed accounts remain stored.
- A late push cannot reopen an abandoned enrollment. Already-accepted validation may finish after timeout/cancellation, but its result is discarded rather than saved or automatically confirmed. Its live callback guard remains until that request finishes.
- Overlapping enrollment is rejected while the current flow or accepted validation request remains active.
- Another explicit call, with the same or different activation input, runs activation and validation again. The service may reject reuse of a code; no retry queue or automatic recovery is provided.
- Known confirmation success is saved even if the caller cancels during confirmation. Local saving must succeed before returning a registration.
- Both clients retain `ReplicationScope`, `RoutingHint` and `CountryCode` from `ActivateNew`, defaulting missing values to empty strings. A nonempty scope lets Legacy discover endpoints on the first poll or token update, before any challenge arrives.
- Saving a confirmed registration seeds the global activated token only if it is missing and no stored account still has an empty token after the registration is replaced or added. Otherwise the global token stays unset, so a later token update must validate those accounts through V2 rather than migrate them locally. Existing global activated and previous token values are preserved; enrollment does not queue a token update.
- A lost confirmation response or failed local save can leave a remote method without local credentials. Starting fresh does not undo or reconcile that remote operation.
- The one-second value follows the researched Authenticator QR flow. It is not a SAS protocol requirement or an APNs delivery guarantee.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `enrollAccount`, `processNotification`, `waitForValidation`.
- [Validation metadata](../network/sas/response/shared/MSALNativeAuthSASValidationResult.swift): `username`, `accountName`, `groupKey`, `dosPreventer`.
- [SAS operations](../network/sas/client/shared/MSALNativeAuthSASClient.swift): `activate`, `validateDeviceToken`, `confirmActivation`.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): validation timing, fresh enrollment after failure/restart, final-save failure, cancellation, and preservation of confirmed accounts and global token history.
