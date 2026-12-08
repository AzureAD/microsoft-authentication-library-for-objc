# Delete a registered authentication method

`deleteAuthMethod(registrationId:tokenProvider:)` deletes through Microsoft Graph before removing SDK-owned local state. It currently supports commercial-cloud registrations only. The host supplies an `MSALTokenProvider`; the SDK does not store its returned OAuth token with MFA credentials.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant Provider as Host token provider
    participant Graph as Microsoft Graph
    participant Storage as SDK Keychain storage

    App->>SDK: deleteAuthMethod(registrationId, tokenProvider)
    SDK->>SDK: Load account and reject missing registration or another deletion
    alt Remote deletion already confirmed on this manager
        Note over SDK,Graph: Retry local cleanup without token acquisition or DELETE
    else Remote deletion not yet confirmed
        SDK->>SDK: Create Graph request and delegated token requirements
        SDK->>SDK: Reserve deletion while allowing session operations during token acquisition
        SDK->>Provider: getAccessToken(parameters:)
        Provider-->>SDK: Token result
        SDK->>SDK: Check cancellation, validation/token-update guards and target decision reservations
        SDK->>SDK: Recheck registration generation and mark deletion submitting
        SDK->>SDK: Graph request validates token metadata and destination
        SDK->>Graph: DELETE the selected authentication method
        Graph-->>SDK: HTTP 204 or 404
        SDK->>SDK: Graph request validates status and accepts the response if it wins cancellation arbitration
        SDK->>SDK: Remember remote deletion and change registration generation
    end
    SDK->>SDK: Remove sessions for the registration
    SDK->>SDK: invalidateEndpoints(for: account), local cache invalidation only
    SDK->>SDK: Remove account and clear global token pair if no accounts remain
    SDK->>Storage: Save updated snapshot
    alt Save succeeds
        Storage-->>SDK: Saved
        SDK-->>App: Return successfully
    else Save fails
        Storage-->>SDK: Storage error
        SDK-->>App: Throw while retaining remote-deletion marker and invalidated sessions
    end
```

The main sequence assumes successful prerequisites and a validated Graph response. Provider errors propagate unchanged, without wrapping or logging, and send no DELETE. The provider owns any UI/main-actor requirements. SDK validation failures, other Graph responses and transport errors throw without removing local credentials.

Deletion sends no SAS request. `invalidateEndpoints(for:)` only invalidates the legacy adapter's local endpoint cache and is a no-op in EEID.

While token acquisition is suspended, retrieval and decisions can proceed. Before Graph dispatch the manager rejects an in-flight target decision, enrollment or token update and rechecks registration generation. Once submission begins, decisions for that registration are blocked. A login hint is not identity proof: the request validates tenant/object ID, authority, expiry, Bearer scheme and delegated Graph scope.

The decision reservation is independent of the session context: re-enrollment, context invalidation, or reissuing the same challenge cannot permit deletion while that target decision request is still in flight. Only the decision operation releases its own reservation. Expiration pruning and exact-object retirement remain separate from deletion.

## Confirmed deletion with failed local cleanup

```mermaid
sequenceDiagram
    participant App
    participant SDK as Same MFA Manager
    participant Storage as SDK Keychain storage

    Note over App,SDK: Graph deletion was confirmed but the local save failed
    App->>SDK: deleteAuthMethod(same registrationId, tokenProvider)
    SDK->>SDK: Find in-memory remote-deletion marker
    SDK->>SDK: Keep sessions/routing invalidated and remove local account
    SDK->>Storage: Retry snapshot save only
    Storage-->>SDK: Saved
    SDK-->>App: Return successfully
```

Confirmed remote success is reconciled locally even if cancellation arrives later. If cancellation wins before the response, the remote outcome can be unknown; there is no automatic retry or rollback. A host-initiated retry may reconcile HTTP 404. The local-cleanup-only retry requires the same manager; deletion markers are not durable.

Other registrations and the host OAuth cache remain untouched. Removing the last account clears persisted global activated/previous tokens, but retains the manager's current in-memory APNs observation.

## Source references

- [Manager](../../public/mfa/MSALNativeAuthMFAManager.swift): `deleteAuthMethod`, `deleteRegistration`, `removeDeletedRegistrationLocally`, `ensureRegistrationAvailable`.
- [Graph deletion request](../network/graph/MSALNativeAuthMFAGraphDeletionRequest.swift): token requirements, validation and HTTP execution.
- [Regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift): `testDeleteAuthMethod` and deletion/session race cases.
