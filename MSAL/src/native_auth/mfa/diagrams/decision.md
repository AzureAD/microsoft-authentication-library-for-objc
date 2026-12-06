# Approve or deny an authentication session

Call `respond(authSession:action:appLock:)` with the exact object returned by [polling](pending-notifications.md) or [push handling](push-notification.md). IDs cannot reconstruct a valid session. The optional App Lock configuration defaults to no additional host requirement; it cannot override a SAS requirement.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Verifier as Host App Lock verifier
    participant SAS

    App->>SDK: respond(authSession, action, appLock)
    SDK->>SDK: Load state and reject completed, foreign or already-submitting session
    SDK->>SDK: Check registration generation and known expiry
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
    else Ordinary approval through legacy SAS
        SDK->>SAS: PhoneAppAuthenticationResult (authenticationResult=1)
        SAS-->>SDK: Acknowledged approval
    else Explicit denial
        SDK->>SAS: PhoneAppAuthenticationResult (authenticationResult=2)
        SAS-->>SDK: Acknowledged denial
    end
    SDK->>SDK: Mark existing recent-cache entry complete and remove live session
    SDK-->>App: approved or denied
```

These are success paths. Any failed prerequisite exits before the next arrow. Missing, failed or cancelled App Lock verification sends no SAS decision, creates no terminal marker and never fabricates denial. Denial does not invoke the verifier. The host owns verification UI and must marshal it appropriately; the manager reserves the session while awaiting it and rejects concurrent/reentrant responses.

Malformed required numbers fail locally before reservation or verification. A confirmed wrong number returns `.denied` and completes the session without a second denial request. Other service rejections and transport failures throw rather than becoming `.denied`. A decision is not proof that hosted sign-in finished or a token was issued.

The arrows show exact SAS wire-operation names. The SDK calls `submitNumberMatchingResponse` for `PhoneAppPinValidation` and `authenticationResult` for `PhoneAppAuthenticationResult`, passing captured context and App Lock evidence. EEID rejects ordinary approval before dispatch; its approvals use number matching. Both adapters use `PhoneAppAuthenticationResult` for explicit denial without App Lock verification.

## Failed submission

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: respond with original session
    SDK->>SDK: Validate and reserve session
    alt Number-matching approval
        SDK->>SAS: PhoneAppPinValidation
    else Ordinary legacy approval or explicit denial
        SDK->>SAS: PhoneAppAuthenticationResult
    end
    SAS-->>SDK: Error or cancellation wins
    SDK->>SDK: Release reservation without marking completion
    SDK-->>App: Throw error without automatic retry
    Note over App,SAS: Remote outcome may be unknown
```

A validated response that wins transport arbitration completes the session despite later cancellation. An error permits another explicit local submission if the session remains valid, but does not guarantee SAS accepts it or that the earlier decision was unapplied.

Recent-session history has five entries and is memory-only. Completion marks an existing entry without refreshing its order or reinserting an evicted entry. It never writes Keychain history; object-identity and in-flight guards remain separate from cache eviction. See [decision lifetime](README.md#authentication-decision-lifetime) for these limits.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `respond`, `submitDecision`, `validateSessionContext`, `rememberAuthSession`.
- [App Lock configuration](../../public/mfa/MSALNativeAuthMFAAppLock.swift).
- [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift): decision methods and session-bound evidence.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testRespond`, `testDecision`, `testDecisionCache`, and App Lock cases.
