# Poll for pending sign-in requests

`pullPendingNotifications()` performs one on-demand pass. With the default-enabled pending-notification parity gate, it returns at most one actionable session and stops after the first positive discovery, even if that discovery's details are suppressed.

The SDK includes the SAS adapter. Legacy endpoint resolution sends `PhoneAppGetEndpoints` only on a cache miss with a nonempty replication scope; EEID validates and returns its gateway without a discovery request. Query-account projection is local, not a SAS API.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: pullPendingNotifications()
    SDK->>SDK: Load local accounts
    loop Accounts until a positive discovery or an error
        SDK->>SDK: Check cancellation and registration availability
        SDK->>SDK: Resolve endpoint locally where possible
        opt Legacy cache miss with nonempty replication scope
            SDK->>SAS: PhoneAppGetEndpoints
            SAS-->>SDK: Endpoint map
        end
        SDK->>SDK: Select validated destination and project pending-query account locally
        SDK->>SDK: Compare resolved destination and client query equivalence
        alt Equivalent query already checked at this destination
            Note over SDK: Skip this query
        else New query
            SDK->>SAS: PhoneAppCheckForAuthentication
            SAS-->>SDK: No pending request or discovery result
            SDK->>SDK: Recheck registration generation and availability
            alt No pending request
                Note over SDK: Continue to the next account
            else Positive discovery
                break Finish this pass after processing the positive result
                    SDK->>SDK: Match one stored registration by ID, username and group
                    SDK->>SDK: Reuse a valid bound session or fetch its details
                    opt No reusable session
                        SDK->>SAS: PhoneAppAuthentication
                        SAS-->>SDK: Challenge details or error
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

Polling does not supply enhanced-push fields. It may reuse a previously issued session; otherwise details come from SAS. The original stored account, not its query-token projection, remains authoritative for challenge binding. Validated metadata remains in memory if its best-effort save fails.

The host owns presentation and later calls [respond](decision.md) with the exact returned object. No automatic polling, retry, UI presentation or decision occurs. Disabling the internal parity gate restores the earlier collect-or-error behavior instead of first-positive termination.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `pullPendingNotifications`, `fetchPendingSessions`, `fetchAuthSession`, `saveMetadataBestEffort`.
- [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift): pending-query projection, equivalence and error classification.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testPullPendingNotifications` and `testChallengeMetadata` cases.
