# Delete a registered authentication method

`deleteAuthMethod(registrationId:tokenProvider:)` orchestrates remote deletion before removing SDK-owned local account state. The host supplies an `MSALTokenProvider`; the manager does not store its returned OAuth token with MFA credentials.

The [MFA deletion operation](../MSALNativeAuthMFAGraphDeletionOperation.swift) acquires a delegated token from the host provider. After the manager rechecks the registration, the operation constructs and executes the authorized `MSALNativeAuthMFAGraphDeletionRequest`. CommonCore serializes and sends the DELETE; the manager handles local cleanup.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Op as MFA deletion operation
    participant Provider as Host token provider
    participant Request as Graph deletion request
    participant Graph as Microsoft Graph
    participant Storage as SDK Keychain storage

    App->>SDK: deleteAuthMethod(registrationId, tokenProvider)
    SDK->>Storage: Load snapshot if not cached
    SDK->>SDK: Reject another deletion or a missing registration
    alt Remote deletion already confirmed on this manager
        Note over SDK,Request: Retry local cleanup without token acquisition or send
    else Remote deletion not yet confirmed
        SDK->>Op: Capture target identifiers and prepare token parameters
        SDK->>SDK: Capture registration generation and reserve deletion
        SDK->>Op: Execute with host token provider
        Op->>Provider: getAccessToken(parameters:)
        Provider-->>Op: Token result
        Op->>Op: Check cancellation
        Op->>SDK: Recheck conflicting operations and registration generation
        SDK-->>Op: Mark deletion submitting
        Op->>Op: Validate token metadata
        Op->>Request: Construct authorized request and execute
        Request->>Request: Encode identifiers as Graph path segments
        Request->>Graph: DELETE selected authentication method
        Graph-->>Request: HTTP 204 or 404
        Request->>Request: Validate status
        Request-->>Op: Confirm deletion
        Op-->>SDK: Return successfully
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

The operation requests the delegated `UserAuthenticationMethod.ReadWrite` scope and essential `ngcmfa` claims. It checks that the returned tenant/object IDs match the requested account and validates the HTTPS authority host, token text, expiry, Bearer scheme and delegated scope. A login hint is not identity proof. The request encodes the supplied object and method IDs as separate path segments on the fixed Graph origin; Graph determines whether they identify a resource. Only HTTP 204 or 404 confirms deletion; other responses fail without removing local credentials. The request uses shared HTTP execution without automatic retries or redirects.

Deletion sends no SAS request: network deletion belongs to the Graph request only. `invalidateEndpoints(for:)` is a local adapter cache operation, shown as an SDK self-call; the concrete legacy client removes its exact-URL-keyed endpoint map and prevents older in-flight discovery from refilling it.

Provider errors propagate unchanged through the manager's operation boundary, without wrapping at the public API or logging, and no request is sent. The provider owns any UI/main-actor requirements. Other SDK failures are mapped to `MSALNativeAuthMFAError`; cancellation propagates separately. A factory failure prevents token acquisition, and a thrown send leaves local credentials intact.

While token acquisition is suspended, retrieval and decisions remain available. Another deletion is rejected. Before request submission the manager rejects active enrollment/token-validation state, a token-update loop, or an in-flight decision for the selected registration, then rechecks the registration generation. Once submission begins, target decisions and conflicting registration/token operations are guarded. After confirmed deletion, session operations for that registration remain blocked even if local persistence fails.

The decision reservation is independent of the session context: re-enrollment, context invalidation, or reissuing the same challenge cannot permit deletion while that target decision request is still in flight. Only the decision operation releases its own reservation. Expiration pruning and exact-object retirement remain separate from deletion.

## Confirmed deletion with failed local cleanup

```mermaid
sequenceDiagram
    participant App
    participant SDK as Same MFA Manager
    participant Storage as SDK Keychain storage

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

Cancellation is checked before sending DELETE. Once sent, the manager awaits confirmation even if the caller cancels, and local cleanup deliberately bypasses cancellation checks. A transport failure can leave the remote outcome unknown; there is no automatic retry or rollback. A host-initiated retry may reconcile HTTP 404. The local-cleanup-only retry requires the same manager and a still-stored account; remote-deletion markers are not durable.

Other registrations, recent-session decision history, and the host OAuth cache remain untouched. Removing the last account clears global activated/previous tokens but retains the current in-memory observation; removing one of several accounts preserves the global pair. The concrete legacy client invalidates its endpoint-map entry keyed by the removed account's exact endpoint URL and prevents older in-flight discovery from repopulating that entry.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `deleteAuthMethod`, `deleteRegistration`, `removeDeletedRegistrationLocally`, `ensureRegistrationAvailable`, and `withErrorMapping`.
- [Graph deletion operation](../MSALNativeAuthMFAGraphDeletionOperation.swift): token requirements and metadata validation.
- [Graph deletion request](../network/graph/MSALNativeAuthMFAGraphDeletionRequest.swift): destination validation and HTTP execution.
- [Shared MFA error handler](../network/MSALNativeAuthMFAHttpErrorHandler.swift): maps unexpected callback errors to bounded diagnostics.
- [Shared async send](../../../util/MSIDHttpRequestProtocol+Async.swift): awaits the Common Core callback without changing its response or error.
- [SAS client contract](../network/sas/client/shared/MSALNativeAuthSASClient.swift): `invalidateEndpoints(for:)`.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): deletion, provider-error, local-cleanup retry, and session-race cases.
- [Injected Graph request mock](../../../../test/unit/native_auth/mock/MSALNativeAuthMFAGraphDeletionRequestMock.swift).
