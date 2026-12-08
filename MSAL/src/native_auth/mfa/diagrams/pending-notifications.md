# Poll for pending sign-in requests

`pullPendingNotifications()` performs one on-demand pass. It returns at most one actionable session and stops after the first positive discovery, even if that discovery's details are suppressed.

The SDK participant includes the injected SAS adapter contract, which owns endpoint resolution and pending-query equivalence. Arrows to SAS show exact wire-operation names for intended adapter operations, not working concrete networking in this layer. Concrete SAS and storage dependencies remain fail-closed placeholders. The query-account projection hook defaults to leaving the account unchanged; the concrete legacy override belongs to a later layer.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: pullPendingNotifications()
    SDK->>SDK: Snapshot local accounts and their registration generations together
    loop Accounts until a positive discovery or an error
        SDK->>SDK: Check cancellation, captured generation and registration availability
        SDK->>SDK: Resolve validated destination through the adapter contract
        SDK->>SDK: Recheck captured generation and registration availability
        SDK->>SDK: Project polling account with global activated token through adapter hook
        SDK->>SDK: Compare resolved destination and client query equivalence
        alt Equivalent query already checked at this destination
            Note over SDK: Skip this query
        else New query
            SDK->>SAS: PhoneAppCheckForAuthentication (intended adapter operation)
            SAS-->>SDK: No pending request or discovery result
            SDK->>SDK: Recheck registration generation and availability
            alt No pending request
                Note over SDK: Continue to the next account
            else Positive discovery
                break Finish this pass after processing the positive result
                    SDK->>SDK: Match one stored registration by ID, username and group
                    SDK->>SDK: Reuse a valid bound session or fetch its details
                    opt No reusable session
                        SDK->>SAS: PhoneAppAuthentication (intended adapter operation)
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

Every account keeps the generation captured with the initial account snapshot. Replacement during an earlier account's lookup fails before resolving that stale account; replacement during its own lookup fails immediately after resolution, before query projection, grouping or discovery. Pass completion also releases contexts with known elapsed deadlines without changing recent-session bookkeeping or inventing deadlines for other sessions.

When a query for one account returns another registration, the matched registration must also exist in the original snapshot with an unchanged generation before details are fetched. A registration added or replaced while discovery is suspended cannot accept that earlier discovery result.

Only a recognized no-work discovery continues searching. Suppression applies narrowly to details of a positive pending result, not to transport/cancellation failures, malformed responses, identity mismatches or known local session-expiry failures. An empty result does not prove every account has no pending work.

Polling does not supply enhanced-push fields. It may reuse a previously issued session; otherwise details come from SAS. The original stored account remains authoritative for challenge binding and details retrieval. Before grouping and discovery, the client can project the global activated token into the query account; the default projection leaves it unchanged. The manager passes global `previousToken` to discovery and requires a current observation or global activated fallback before retrieving a new challenge. Validated metadata remains in memory if its best-effort save fails.

The host owns presentation. The intended contract requires the exact returned object for `respond`, but that API remains an explicit not-implemented stub here. No automatic polling, retry, UI presentation or decision occurs.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `pullPendingNotifications`, `fetchPendingSessions`, `fetchAuthSession`, `saveMetadataBestEffort`.
- [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift): endpoint resolution, query equivalence and error classification.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testPullPendingNotifications` and `testChallengeMetadata` cases.
