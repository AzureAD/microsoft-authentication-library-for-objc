# Approve or deny an authentication session

Call `respond(authSession:action:appLock:)` with the exact object returned by [polling](pending-notifications.md) or [push handling](push-notification.md). IDs cannot reconstruct a valid session. The optional App Lock configuration defaults to no additional host requirement; it cannot override a SAS requirement.

The SDK participant includes the concrete legacy SAS client; arrows to SAS show exact wire-operation names. Keychain storage is implemented, while concrete EEID support is outside this layer. These sequences describe manager orchestration, not live-service guarantees.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Verifier as Host App Lock verifier
    participant SAS

    App->>SDK: respond(authSession, action, appLock)
    SDK->>SDK: Load state and reject completed, foreign or already-submitting session
    SDK->>SDK: Check registration availability, generation and known expiry
    opt Approval
        SDK->>SDK: Check supported policy and required number format
    end
    SDK->>SDK: Check cancellation and reserve original session
    opt Approval requires SAS or local App Lock
        SDK->>SDK: Require enabled policy and a configured verifier
        SDK->>Verifier: verifyAppLock(for: originalSession)
        Verifier-->>SDK: Fresh biometric or passcode verification
        SDK->>SDK: Recheck cancellation, reservation, identity, registration and expiry
        SDK->>SDK: Create session-bound verified evidence
    end
    SDK->>SDK: Check cancellation before dispatch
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

These are success paths. Any failed prerequisite exits before the next arrow. Missing, failed or cancelled App Lock verification sends no SAS decision, creates no terminal marker and never fabricates denial. Denial does not invoke the verifier. The host owns verification UI and must marshal it appropriately. A separate reservation keyed by challenge ID is acquired before verification and survives re-enrollment and expiry cleanup until the client call settles; concurrent/reentrant responses and replacement objects with the same ID cannot submit while that reservation exists. The original result is returned to its caller, but it cannot complete or remove a replacement context.

The manager retains the challenge, account, token and endpoint captured for the original session; later routing changes do not redirect the decision. Required matching numbers must contain 1-10 ASCII digits. Malformed required numbers fail locally before reservation or verification, permitting correction. Ordinary approval needs no matching number; denial bypasses number validation and sends no number-matching request. Never log the entered number.

A confirmed wrong number returns `.denied` and completes the session without a second denial request. Other service rejections and transport failures throw rather than becoming `.denied`. A decision is not proof that hosted sign-in finished or a token was issued.

The SDK calls `submitNumberMatchingResponse` for `PhoneAppPinValidation` and `authenticationResult` for `PhoneAppAuthenticationResult`, passing captured session context and App Lock evidence. The concrete legacy client sends `authenticate=yes` for number matching. `PhoneAppAuthenticationResult` uses `authenticationResult=1` for ordinary approval and `authenticationResult=2` for explicit denial. Verified approval sends `isAppLockUsed=yes`; unprotected approval and explicit denial send `no`. Denial never invokes the verifier.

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
- [App Lock configuration](../../public/mfa/MSALNativeAuthMFAAppLock.swift).
- [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift): decision methods and session-bound evidence.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testRespond`, `testDecision`, `testDecisionCache`, and App Lock cases.
