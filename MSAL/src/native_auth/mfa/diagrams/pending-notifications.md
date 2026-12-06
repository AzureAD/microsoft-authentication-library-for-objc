# Poll for pending sign-in requests

`pullPendingNotifications()` performs one on-demand pass. With the default-enabled pending-notification parity gate, it returns at most one actionable session and stops after the first positive discovery, even if that discovery's details are suppressed.

The client participant is the SAS contract, backed by the concrete legacy client by default. It owns endpoint resolution and pending-query equivalence; Keychain storage is also implemented. Concrete EEID support is outside this layer. The sequence describes source behavior, not evidence of live-service success.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Client as SAS client

    App->>SDK: pullPendingNotifications()
    SDK->>SDK: Load local accounts
    loop Accounts until a positive discovery or an error
        SDK->>SDK: Check cancellation and registration availability
        SDK->>Client: resolveEndpoint(for: account)
        Client-->>SDK: Validated destination
        SDK->>SDK: Recheck registration availability
        SDK->>Client: Project polling account with global activated token
        Client-->>SDK: Protocol-specific query account
        SDK->>SDK: Compare resolved destination and client query equivalence
        alt Equivalent query already checked at this destination
            Note over SDK: Skip this query
        else New query
            SDK->>Client: checkForAuthentication(queryAccount, previousToken, endpoint)
            Client-->>SDK: No pending request or discovery result
            SDK->>SDK: Recheck registration generation and availability
            alt No pending request
                Note over SDK: Continue to the next account
            else Positive discovery
                break Finish this pass after processing the positive result
                    SDK->>SDK: Match one stored registration by ID, username and group
                    SDK->>SDK: Reuse a valid bound session or fetch its details
                    opt No reusable session
                        SDK->>Client: fetchAuthenticationChallenge(account, guid, counter, endpoint)
                        Client-->>SDK: Challenge details or error
                        SDK->>SDK: Validate identity, policy, expiry and registration generation
                        SDK->>SDK: Refresh metadata best-effort and retain session in memory
                    end
                    alt Actionable session
                        SDK-->>App: [original session object]
                    else Protocol-classified expired details or unsupported policy
                        SDK-->>App: []
                    else Other failure
                        SDK-->>App: Throw error
                    end
                end
            end
        end
    end
    Note over App,SDK: With no accounts or no positive discovery, return []
```

The normal detail-processing arrows describe success; a thrown validation or retrieval error goes directly to the corresponding outcome, without issuing a session or persisting invalid metadata. Discovery errors and registration-binding failures also terminate the pass.

Only a recognized no-work discovery continues searching. Suppression applies narrowly to details of a positive pending result, not to transport/cancellation failures, malformed responses, identity mismatches or known local session-expiry failures. An empty result does not prove every account has no pending work.

Polling does not supply enhanced-push fields. It may reuse a previously issued session; otherwise details come from SAS. The original stored account remains authoritative for challenge binding and details retrieval. Before grouping and discovery, the client can project the global activated token into the query account; the default projection leaves it unchanged. The manager passes global `previousToken` to discovery and requires a current observation or global activated fallback before retrieving a new challenge. Validated metadata remains in memory if its best-effort save fails.

The host owns presentation and invokes [`respond(authSession:action:appLock:)`](decision.md) separately with the exact returned session object and a host verifier when local or SAS App Lock is required. Discovery does not perform local verification; the manager invokes the verifier for the reserved approval session. No automatic polling, retry, UI presentation or decision occurs. Disabling the internal parity gate restores the earlier collect-or-error behavior instead of first-positive termination.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `pullPendingNotifications`, `fetchPendingSessions`, `fetchAuthSession`, `saveMetadataBestEffort`.
- [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift): endpoint resolution, query equivalence and error classification.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testPullPendingNotifications` and `testChallengeMetadata` cases.
