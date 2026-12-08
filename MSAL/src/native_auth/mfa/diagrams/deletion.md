# Delete a registered authentication method

`deleteAuthMethod(registrationId:tokenProvider:)` orchestrates remote deletion before removing SDK-owned local account state. The host supplies an `MSALTokenProvider`; the manager does not store its returned OAuth token with MFA credentials.

This layer implements the manager workflow, not concrete Graph networking or Keychain persistence. The default `MSALNativeAuthMFAGraphDeletionRequest(account:)` and its send methods throw `networkUnavailable`; default storage also fails closed. The sequences below require injected storage and a Graph request implementation, as used by the manager tests. With usable storage but the default Graph factory, deletion throws before invoking the host token provider.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Provider as Host token provider
    participant Request as Injected Graph deletion request
    participant Storage as Injected snapshot storage

    App->>SDK: deleteAuthMethod(registrationId, tokenProvider)
    SDK->>Storage: Load snapshot if not cached
    SDK->>SDK: Reject another deletion or a missing registration
    alt Remote deletion already confirmed on this manager
        Note over SDK,Request: Retry local cleanup without token acquisition or send
    else Remote deletion not yet confirmed
        SDK->>Request: Create request with tokenParameters
        SDK->>SDK: Capture registration generation and reserve deletion
        SDK->>Provider: getAccessToken(parameters: request.tokenParameters)
        Provider-->>SDK: Token result
        SDK->>SDK: Check cancellation, validation/token-update guards and target decision reservations
        SDK->>SDK: Recheck registration generation and mark deletion submitting
        SDK->>Request: send(tokenResult:)
        Request-->>SDK: Return successfully (remote deletion confirmed by request contract)
        SDK->>SDK: Remember remote deletion and change registration generation
    end
    SDK->>SDK: Remove sessions for the registration
    SDK->>SDK: invalidateEndpoints(for: account), local cache invalidation only
    SDK->>SDK: Remove account, clear global token pair if last account
    SDK->>Storage: Save updated snapshot
    alt Save succeeds
        Storage-->>SDK: Saved
        SDK-->>App: Return successfully
    else Save fails
        Storage-->>SDK: Storage error
        SDK-->>App: Throw while retaining remote-deletion marker and invalidated sessions
    end
```

The main sequence assumes successful prerequisites and an injected request honoring the Graph contract. The public contract calls for commercial-cloud deletion, delegated Graph token requirements including essential `ngcmfa`, identity/authority/expiry/Bearer/scope validation, and acceptance of HTTP 204 or 404. Those checks and HTTP execution are responsibilities of the later networking implementation, not behavior supplied by this layer's placeholder. The manager treats a successful `send(tokenResult:)` return as confirmation.

Deletion sends no SAS request: network deletion belongs to the Graph request only. `invalidateEndpoints(for:)` is a local adapter cache operation, shown as an SDK self-call; this layer's legacy placeholder has no routing state and performs no work.

Provider errors propagate unchanged through the manager's operation boundary, without wrapping at the public API or logging, and no request is sent. The provider owns any UI/main-actor requirements. Other SDK failures are mapped to `MSALNativeAuthMFAError`; cancellation propagates separately. A factory failure prevents token acquisition, and a thrown send leaves local credentials intact.

While token acquisition is suspended, retrieval and decisions remain available. Another deletion is rejected. Before request submission the manager rejects active enrollment/token-validation state, a token-update loop, or an in-flight decision for the selected registration, then rechecks the registration generation. Once submission begins, target decisions and conflicting registration/token operations are guarded. After confirmed deletion, session operations for that registration remain blocked even if local persistence fails.

The decision reservation is independent of the session context: re-enrollment, context invalidation, or reissuing the same challenge cannot permit deletion while that target decision request is still in flight. Only the decision operation releases its own reservation. Expiration pruning and exact-object retirement remain separate from deletion.

## Confirmed deletion with failed local cleanup

```mermaid
sequenceDiagram
    participant App
    participant SDK as Same MFA Manager
    participant Storage as Injected snapshot storage

    Note over App,SDK: Request returned successfully but the local save failed
    App->>SDK: deleteAuthMethod(same registrationId, tokenProvider)
    SDK->>SDK: Load account and find in-memory remote-deletion marker
    SDK->>SDK: Remove target sessions
    SDK->>SDK: invalidateEndpoints(for: account), local cache invalidation only
    SDK->>SDK: Remove local account, clear global token pair if last account
    SDK->>Storage: Retry snapshot save only
    Storage-->>SDK: Saved
    SDK-->>App: Return successfully
```

After a successful request return, local cleanup deliberately bypasses cancellation checks. If the request instead throws cancellation, the remote outcome can be unknown; there is no automatic retry or rollback. A host-initiated retry may reconcile HTTP 404 once concrete Graph networking is supplied. The local-cleanup-only retry requires the same manager and a still-stored account; remote-deletion markers are not durable.

Other registrations, recent-session decision history, and the host OAuth cache remain untouched. Removing the last account clears global activated/previous tokens but retains the current in-memory observation; removing one of several accounts preserves the global pair. No token-change attempt marker is persisted. The legacy SAS placeholder's invalidation method is a no-op because it owns no routing state.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `deleteAuthMethod`, `deleteRegistration`, `removeDeletedRegistrationLocally`, `ensureRegistrationAvailable`, and `withErrorMapping`.
- [Graph request abstraction and placeholder](../network/graph/MSALNativeAuthMFAGraphDeletionRequest.swift): injected token parameters and fail-closed initialization/send methods.
- [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift): `invalidateEndpoints(for:)`.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): deletion, provider-error, local-cleanup retry, and session-race cases.
- [Injected Graph request mock](../../../../test/unit/native_auth/mock/MSALNativeAuthMFAGraphDeletionRequestMock.swift).
