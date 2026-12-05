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

## Validation-push correlation

Before Start, the manager captures the account's routing metadata and the selected request endpoint. A token-change push must identify V2, contain a counter, and match that account's tenant. An unmarked push can still be an enrollment callback, but is never inferred to be V2 merely because a token update is pending.

The default SAS validation follows Authenticator's legacy V2 rules: replication scope, routing hint, and country code must also match, treating absent values as empty strings. The EEID adapter can allow omitted routing echoes because their requiredness is not established, but must reject any supplied mismatch. Parsers are responsible for recognizing protocol-supported V2 markers; unsupported V1 scenarios remain rejected.

The legacy adapter recognizes explicit `QrRegistration` and `DeviceTokenChangeV2` scenarios case-insensitively. Only when the scenario is missing or empty does it consult the deprecated `deviceTokenChangeVersion` marker: a case-insensitive `V2` identifies token change; otherwise the scenario remains unspecified for enrollment-only inference. The marker never overrides an explicit unsupported scenario, including V1 or sign-in scenarios.

The EEID adapter requires the exact `DeviceTokenChangeV2` scenario, a decimal counter, and a matching tenant for V2 correlation. Routing echoes are optional because their requiredness is unconfirmed; every supplied routing value must match the captured account. A supplied empty value does not match a nonempty stored value. EEID never infers V2 from the deprecated `deviceTokenChangeVersion` marker. A missing scenario remains unspecified for enrollment-only inference; an empty or unsupported scenario is rejected.

Callback hosts must match the captured account or Start destination, case-insensitively. Endpoint trust validation remains the adapter's responsibility; legacy `/pad` and MAC service paths are not compared as raw URLs. Mismatched callbacks fail before taking ownership of the pending attempt, so a later matching callback can still complete it. Existing one-in-flight and duplicate guards remain in effect.

These checks establish matching request context, not unique server-attempt identity. Neither a local attempt UUID nor identical routing distinguishes an old, previously unseen push from a new attempt with the same context; SAS must validate the counter/proof and replacement token.

## Reported failures do not block remaining accounts

Start or Complete failures are recorded while processing continues sequentially for the remaining registrations. Successful account updates stay saved. After processing finishes, the manager releases the busy state and throws the first account error; it does not return success for a partially failed update.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: updatePushRegistration(deviceToken: A, apnsEnvironment: environment)
    SDK->>SDK: Save latest token A
    SDK->>SAS: Start for account 1
    alt Start reports failure
        SAS-->>SDK: Error
    else Start succeeds, Complete reports failure
        SAS-->>SDK: Start success
        App->>SDK: Forward validation push
        SDK->>SAS: Complete for account 1
        SAS-->>SDK: Error
        SDK-->>App: handlePushNotification throws
    end
    SDK->>SDK: Record error and release account 1 callback state
    SDK->>SAS: Start for account 2
    SAS-->>SDK: Start success
    App->>SDK: Forward validation push
    SDK->>SAS: Complete for account 2
    SAS-->>SDK: Success
    SDK->>SDK: Save confirmed account 2 token A
    SDK-->>App: handlePushNotification returns []
    SDK->>SDK: Release busy state
    SDK-->>App: updatePushRegistration throws first account error
```

A later explicit call on the same manager can retry unconfirmed registrations; already confirmed registrations are skipped. There is no automatic retry queue. Failed attempt markers remain until a fresh attempt replaces them or a confirmed update removes them.

If an early validation callback is already executing Complete when Start reports failure, the manager waits for that callback to settle before advancing. This preserves confirmed updates and prevents overlapping callback ownership or duplicate Complete requests.

Local storage errors are also reported, not suppressed. If Complete succeeds but saving fails, the account remains locally unconfirmed and may be retried on a later call. This policy follows Authenticator's reported-failure recovery, not a guarantee that the server rolled back: safe repeated requests and rejection of stale pushes still depend on SAS.

Cancellation and a newer supplied token stop remaining work instead of being collected as ordinary account failures. Successful Start without a push still waits indefinitely; it is not a reported failure.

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
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): failure recovery and retry, partial persistence, token-update waiting, cancellation, early/duplicate callbacks, and newer-token overlap.
