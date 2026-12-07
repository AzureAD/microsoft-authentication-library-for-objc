# V2 push-token updates

The host supplies each APNs token through `updatePushRegistration(deviceToken:apnsEnvironment:)` and forwards validation pushes through `handlePushNotification(payload:)`.

After a successful start request, the manager waits for validation without a local 120-second deadline. This is a silent maintenance flow, not enrollment.

## Delayed validation succeeds

This sequence shows one registration. A changed global token updates every registration sequentially. With the same global token, only stale account tokens require SAS; missing account tokens are migrated locally.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS
    participant APNs

    App->>SDK: updatePushRegistration(deviceToken: A, apnsEnvironment: environment)
    SDK->>SDK: Remember observation
    opt Legacy endpoint cache miss with nonempty replication scope
        SDK->>SAS: PhoneAppGetEndpoints
        SAS-->>SDK: Endpoint map
    end
    SDK->>SDK: Select validated destination and capture live attempt
    SDK->>SAS: PhoneAppStartDeviceTokenChangeV2Request
    SAS-->>SDK: Success
    Note over App,SDK: Caller stays pending with no local validation deadline

    SAS->>APNs: Validation push
    APNs-->>App: Deliver push, possibly much later
    App->>SDK: handlePushNotification(payload:)
    SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2Request
    SAS-->>SDK: Success
    SDK->>SDK: Update account token A in memory and save best-effort
    SDK-->>App: handlePushNotification returns []
    SDK->>SDK: Advance global activated/previous pair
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

Start or Complete failures are recorded while processing continues sequentially for the remaining registrations. Successful account updates remain in memory and persistence is attempted best-effort. After processing finishes, the global activated/previous pair advances even if every V2 request failed. The manager releases the busy state and throws the first account error; it does not return success for a partially failed update.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: updatePushRegistration(deviceToken: A, apnsEnvironment: environment)
    SDK->>SDK: Remember latest token A in memory
    opt Legacy account 1 endpoint cache miss with nonempty replication scope
        SDK->>SAS: PhoneAppGetEndpoints
        SAS-->>SDK: Endpoint map
    end
    SDK->>SDK: Select validated destination for account 1
    SDK->>SAS: PhoneAppStartDeviceTokenChangeV2Request (account 1)
    alt Start reports failure
        SAS-->>SDK: Error
    else Start succeeds, Complete reports failure
        SAS-->>SDK: Start success
        App->>SDK: Forward validation push
        SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2Request (account 1)
        SAS-->>SDK: Error
        SDK-->>App: handlePushNotification throws
    end
    SDK->>SDK: Record error and release account 1 callback state
    opt Legacy account 2 endpoint cache miss with nonempty replication scope
        SDK->>SAS: PhoneAppGetEndpoints
        SAS-->>SDK: Endpoint map
    end
    SDK->>SDK: Select validated destination for account 2
    SDK->>SAS: PhoneAppStartDeviceTokenChangeV2Request (account 2)
    SAS-->>SDK: Start success
    App->>SDK: Forward validation push
    SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2Request (account 2)
    SAS-->>SDK: Success
    SDK->>SDK: Retain confirmed account 2 token A and save best-effort
    SDK-->>App: handlePushNotification returns []
    SDK->>SDK: Advance global pair and release busy state
    SDK-->>App: updatePushRegistration throws first account error
```

A later explicit call with the same global token can retry unconfirmed registrations; already confirmed registrations are skipped. There is no automatic retry queue or durable attempt marker.

If an early validation callback is already executing Complete when Start reports failure, the manager waits for that callback to settle before advancing. This preserves confirmed updates and prevents overlapping callback ownership or duplicate Complete requests.

If Complete succeeds but the account save fails, the updated token remains in memory, a sanitized warning is logged, and that failure alone does not fail validation. A later successful snapshot write may persist it incidentally. Global-token writes and missing-value migration still surface storage errors; a simultaneous V2 error remains the first reported error. Enrollment/deletion persistence is not made best-effort. Failed writes may leave stale state after restart, without implying server rollback or adding a retry.

Cancellation stops additional requests instead of being collected as an ordinary account failure. A newer observation does not change the captured batch target. Successful Start without a push still waits indefinitely; it is not a reported failure.

## Cancellation ends the wait, not the pending attempt

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS
    participant APNs

    App->>SDK: updatePushRegistration(deviceToken: A, apnsEnvironment: environment)
    opt Legacy endpoint cache miss with nonempty replication scope
        SDK->>SAS: PhoneAppGetEndpoints
        SAS-->>SDK: Endpoint map
    end
    SDK->>SDK: Select validated destination
    SDK->>SAS: PhoneAppStartDeviceTokenChangeV2Request
    SAS-->>SDK: Success
    App->>SDK: Cancel the calling Swift task
    SDK-->>App: updatePushRegistration throws CancellationError
    Note over SDK: Retain unsettled attempt A

    SAS->>APNs: Validation push for A
    APNs-->>App: Deliver delayed push
    App->>SDK: handlePushNotification(payload:)
    SDK->>SAS: PhoneAppCompleteDeviceTokenChangeV2Request
    SAS-->>SDK: Success
    SDK->>SDK: Retain confirmed account token A and save best-effort
    SDK-->>App: handlePushNotification returns []
    Note over App,SDK: The cancelled call does not later report success
```

Without a push or cancellation, the caller can remain pending indefinitely. Cancellation does not cancel or roll back a server-side token change, and does not itself unblock another update.

## A newer token does not start a parallel update

If token B arrives while A is unsettled:

1. `updatePushRegistration(deviceToken: B, apnsEnvironment:)` remembers B only in memory.
2. It reports an operation-in-progress error without sending a start request for B.
3. A's validation still uses A, not B, and updates its account on confirmed completion.
4. If A's caller is still active, the remaining accounts continue using A and its global transition completes normally. B remains the latest observation for subsequent operations.

B is not automatically queued. A later explicit call can attempt B after A settles. A process restart can start a fresh attempt from the latest supplied token, but does not prove that an earlier server operation failed or guarantee recovery.

## Token lifetime and migration

The reference is Authenticator revision `2c9f0510200ad25bc3cbfc49af5886dcc39b94bf`. This follows `MfaSdkRegistrationHandler`'s default-enabled sovereign-support branch: enrollment initializes per-account tokens; when a supplied token already equals the global activated token, missing historical account values migrate locally and nonempty stale values use V2. Missing/null account tokens decode as an empty internal sentinel without changing the clients' string-based wire contract.

The latest observation is memory-only. The first read without an observation lazily caches the persisted global activated token, as Authenticator's `DeviceTokenManager` does. No-account callbacks rotate the global pair only when the token changes. Enrollment initializes a missing global token, but never overwrites an existing one. Completing each account changes only its account token; global history advances once after the V2 loop, before reporting aggregate failures. Cancellation before that boundary does not publish an unfinished batch, though delayed confirmed callbacks still update their account.

Removing the last registration clears the global pair but retains any current in-memory observation. This selects the actual Authenticator host adapter's no-op current-token deletion, not `MfaSdkDefaultStore`'s memory clearing. A restarted manager cannot reconstruct an observation from the deleted global state.

Old `currentToken` was only an observation, not activation evidence; it is ignored on decode, even if it happens to equal every account's token. Old `tokenChangeAttempts` and decision markers are also ignored. The old account-order-dependent `previousToken` is retained only alongside a new `activatedToken`; otherwise it is discarded. No network call or eager write occurs during decoding. Confirmed accounts and legacy enrollment decoding remain compatible.

MSAL keeps environment-qualified tokens distinct (`sb-apns2-` versus `apns2-`), a single-snapshot Keychain store, singleton process ownership, sequential single-account V2 and no automatic retries. These are explicit platform/backend boundaries, not byte-for-byte copying of Authenticator's host settings writes or V1/batching behavior. Legacy pending discovery uses global activated/previous through the client projection hook; EEID retains its per-account token and does not add the legacy previous-token wire field.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `updateDeviceToken`, `processNotification`, `waitForValidation`, `persistConfirmedTokenChange`.
- [SAS operations](../network/sas/client/MSALNativeAuthSASClient.swift): `startDeviceTokenChange`, `completeDeviceTokenChange`.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): failure recovery and retry, partial persistence, token-update waiting, cancellation, early/duplicate callbacks, and newer-token overlap.
