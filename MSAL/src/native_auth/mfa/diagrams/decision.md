# Approve or deny an authentication session

Call `respond(authSession:action:)` with the exact object returned by [polling](pending-notifications.md) or [push handling](push-notification.md). IDs cannot reconstruct a valid session. The host owns UI and submits the user's explicit action; the manager does not present a prompt.

Use `respond(authSession:action:appLock:)` to supply a fresh host verifier. Approval requires verification if `session.requiresAppLock` or the local configuration requires it. The original overload has no verifier and cannot approve a protected session. Missing, failed or cancelled verification sends no decision.

The iOS sample starts each biometric or device passcode check with a fresh `LAContext` while the app is active. It accepts success while the system prompt is dismissing, even if the app is temporarily inactive. Entering the background cancels only pending local verification, allowing an explicit retry or denial. It does not cancel a submitted decision. The local toggle defaults to off and cannot disable server policy.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: respond(authSession, action)
    SDK->>SDK: Load state and reject completed, foreign or already-submitting session
    SDK->>SDK: Check registration availability, generation and known expiry
    opt Approval
        SDK->>SDK: Check supported policy and required number format
    end
    SDK->>SDK: Check cancellation and reserve original session
    opt Approval requires App Lock
        SDK->>App: verifyAppLock(for: session)
        App-->>SDK: Local verification succeeded
        SDK->>SDK: Recheck cancellation, reservation, session, registration and expiry
    end
    alt Approval requires number matching
        SDK->>SAS: PhoneAppPinValidation (selectedEntropyNumber)
        SAS-->>SDK: approved or confirmed wrong-number denied
    else Ordinary approval
        SDK->>SAS: PhoneAppAuthenticationResult (authenticationResult=1)
        SAS-->>SDK: Acknowledged approval
    else Explicit denial
        SDK->>SAS: PhoneAppAuthenticationResult (authenticationResult=2)
        SAS-->>SDK: Acknowledged denial
    end
    opt Context still owns the original session object
        SDK->>SDK: Mark existing recent-cache entry complete and remove original session
    end
    SDK->>SDK: Release original reservation
    SDK-->>App: approved or denied
```

These are success paths. Any failed prerequisite exits before the next arrow. The manager retains the original SAS policy, account, token and endpoint; duplicate deliveries do not change them. A separate reservation keyed by challenge ID survives re-enrollment and expiry cleanup until the client call settles. A replacement object with the same ID cannot submit while that reservation exists. The original result is returned to its caller, but it cannot complete or remove a replacement context.

The sample offers a new prompt for explicit retry or denial only when its verifier reports that local authentication failed or was cancelled. A timeout or cancellation after verification does not prove the decision was unsent and does not restore the prompt.

Required matching numbers must contain 1-10 ASCII digits. Malformed required numbers fail locally before reservation or submission, permitting correction. Ordinary approval needs no matching number; denial bypasses number validation and sends no number-matching request. Never log the entered number.

A confirmed wrong number returns `.denied` and completes the session without a second denial request. Other service rejections and transport failures throw rather than becoming `.denied`. A decision is not proof that hosted sign-in finished or a token was issued.

For number matching, `PhoneAppPinValidation` sends `selectedEntropyNumber` with `authenticate=yes` for Legacy and `authenticate=no` for EEID. The EEID flag is not a denial. Both clients use `PhoneAppAuthenticationResult` for ordinary approval and denial.

Both clients enable App Lock support by default. They send `isAppLockUsed=yes` only after successful verification for that approval, and `no` for unprotected approvals and denials. With support disabled, both clients reject challenges requiring App Lock and omit `isAppLockUsed` from permitted decisions. Verification is never cached.

## Failed submission

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: respond with original session
    SDK->>SDK: Validate and reserve session
    alt Number-matching approval
        SDK->>SAS: PhoneAppPinValidation (selectedEntropyNumber)
    else Ordinary approval
        SDK->>SAS: PhoneAppAuthenticationResult (authenticationResult=1)
    else Explicit denial
        SDK->>SAS: PhoneAppAuthenticationResult (authenticationResult=2)
    end
    SAS-->>SDK: Error or cancellation through the adapter
    alt Service reports completedSession and context still owns original object
        SDK->>SDK: Mark existing cache entry complete and remove original session
    else Uncertain failure or original context replaced
        SDK->>SDK: Leave completion history and replacement context unchanged
    end
    SDK->>SDK: Release original reservation
    SDK-->>App: Throw error without automatic retry
    Note over App,SAS: Remote outcome may be unknown
```

If the client returns a confirmed decision, the manager returns it even if cancellation occurred while awaiting that response; it does not perform a post-response cancellation check. Local completion updates require the original session object still to own its context. The shared transport preserves a winning response through later cancellation, and the legacy client still validates its envelope and result before returning a decision. A new send checks cancellation before dispatch. A thrown `completedSession` retires only that original context and remains an `isInvalidChallenge` error. Other errors and thrown cancellation release the reservation without completing the session. SDK failures use the public MFA error boundary; Swift `CancellationError` propagates separately.

An uncertain error permits another explicit local submission if the session remains valid, but does not guarantee SAS accepts it or that the earlier decision was unapplied. A known closed or expired session cannot be retried.

Recent-session history has five entries and is memory-only. Completion marks an existing entry without refreshing its order or reinserting an evicted entry. It never writes Keychain history; object-identity and in-flight guards remain separate from cache eviction. See [decision lifetime](README.md#authentication-decision-lifetime) for these limits.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `respond`, `submitDecision`, `validateSessionContext`, `rememberAuthSession`.
- [SAS client contract](../network/sas/client/shared/MSALNativeAuthSASClient.swift): `submitNumberMatchingResponse` and `authenticationResult`.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testRespond`, `testDecision`, `testDecisionCache`, and decision-dependent `testEnhancedPush` cases.
