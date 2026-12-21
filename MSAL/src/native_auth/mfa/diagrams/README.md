# MFA manager sequence diagrams

These diagrams cover the `MSALNativeAuthMFAManager` foundation, token-update, enrollment, session discovery, push, decision, and deletion orchestration implemented in this layer:

| Public API | Sequence diagram |
|---|---|
| `shared` | [Shared manager access](#shared-manager-access) |
| `registeredAuthMethods()` | [Local registration reads](registered-methods.md) |
| `updatePushRegistration(deviceToken:apnsEnvironment:)` | [V2 push-token updates](token-update.md) |
| `registerAuthMethod(registrationParameters:)` | [QR/manual enrollment](enrollment.md) |
| `pullPendingNotifications()` | [Pending-session discovery](pending-notifications.md) |
| `handlePushNotification(payload:isolation:)` | [Push routing and authentication sessions](push-notification.md) |
| `respond(authSession:action:)`, `respond(authSession:action:appLock:)` | [Approval, App Lock and denial](decision.md) |
| `deleteAuthMethod(registrationId:tokenProvider:)` | [Remote-first deletion and local cleanup](deletion.md) |

GitHub renders the Mermaid blocks. Xcode displays the Markdown source under the MFA `diagrams` group; these files have no target membership and are not framework resources.

## Shared manager access

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager

    App->>SDK: MSALNativeAuthMFAManager.shared
    opt First access in this process
        SDK->>SDK: Initialize concrete legacy SAS client and Keychain storage
    end
    SDK-->>App: Same shared actor instance
    Note over App,SDK: Use this instance for all manager operations and APNs callbacks
```

There is no public initializer or public adapter-selection API. This singleton coordinates one process, not other apps or extensions. Tests retain internal dependency injection.

## Scope and conventions

- `registeredAuthMethods` reads and caches the injected storage snapshot, checks cancellation and maps SDK failures through the operation error boundary. It does not contact a server or write storage.
- The shared instance uses the concrete legacy SAS client and Keychain snapshot storage. Accessing `shared` does not load storage. A missing Keychain item yields an empty snapshot; access or decoding failures throw rather than fabricating an empty result.
- `updatePushRegistration` remembers the latest observation in memory and updates registrations sequentially through V2 validation before advancing global token history, deferring global publication if an initially empty account token fails V2. Confirmed account updates are retained in memory and saved best-effort; see [token storage boundaries](token-update.md#token-lifetime-and-migration). `handlePushNotification` handles token/enrollment-validation callbacks, authentication notifications, and unrelated notifications.
- `registerAuthMethod` uses the current APNs observation or global activated fallback and seeds the global activated token only if missing and no stored account still has an empty token after replacing or adding the confirmed registration. This preserves V2 validation on retry for unconfirmed empty-token accounts. It keeps activation and validation in memory, accepts new enrollment validation only while activation is in flight, and gives already-accepted validation a one-second grace period after activation returns. It confirms with the service before persisting the registration; late pushes cannot reopen enrollment.
- `pullPendingNotifications` discovers sessions through the injected SAS contract. `respond` submits approval or denial for an original session object and keeps completion history only in memory.
- `deleteAuthMethod` uses the concrete Graph deletion request to validate provider token metadata and accept only HTTP 204 or 404, then invalidates sessions and removes local account state. Confirmed remote deletion permits local-cleanup-only retries on the same manager. Keychain persistence and shared HTTP execution are implemented here; tests retain request injection.
- Removing the last registration clears global activated/previous token history while retaining the current in-memory observation. Removing one of several registrations preserves the global pair; token-change attempt markers are not persisted.
- Validation callbacks retain their own operation correlation ID and log a link to the initiating operation. Callback cancellation becomes validation interruption for a still-active waiter, not an invented network failure. Unknown callback failures use a bounded internal category; provider errors remain untouched and unlogged.
- Each HTTP send checks task cancellation before dispatch. Once submitted, the request awaits the Common Core callback and processes its response or error even if the caller cancels.
- The host forwards APNs notifications using `handlePushNotification(payload:)`. The SDK does not receive APNs notifications directly.
- SAS arrows identify service operations behind the [SAS client contract](../network/sas/client/shared/MSALNativeAuthSASClient.swift). The [base client](../network/sas/client/shared/MSALNativeAuthSASBaseClient.swift) sends each shared operation using the concrete client's routes, request types and response parsers. [Shared requests](../network/sas/request/shared/) assemble fields in wire order. [Legacy](../network/sas/request/legacy/) and [EEID](../network/sas/request/eeid/) subclasses supply the differences for activation, token changes and decisions. The shared [SAS XML request](../network/sas/request/shared/MSALNativeAuthMFASASRequest.swift) validates the destination before constructing the POST and its XML body.
- Both clients require trusted HTTPS destinations and preserve communicator routing parameters without interpreting their names or values. [Legacy](../network/sas/request/legacy/MSALNativeAuthSASLegacyEndpointValidator.swift) defaults a bare host to `/pad` only for notification and polling inputs. [EEID](../network/sas/request/eeid/MSALNativeAuthSASEEIDRoute.swift) pins the gateway and operation path.
- Both clients send `SOAPAction` for `ActivateNew` and `ConfirmActivation` using the Legacy namespace and operation name. This follows Authenticator while the EEID binding remains unspecified. PhoneApp requests use `x-ms-mac-action` instead. Both clients omit empty routing headers and reject control characters in header values.
- Requests use the [encoding extension](../network/sas/xml/MSALNativeAuthMFAXMLElement+Encoding.swift) to serialize the [XML element tree](../network/sas/xml/MSALNativeAuthMFAXMLElement.swift). The [response serializer](../network/sas/response_serializer/MSALNativeAuthMFASASResponseSerializer.swift) requires HTTP 200 and passes the body to the [XML parser](../network/sas/xml/MSALNativeAuthMFAXMLParser.swift). For Authenticator parity, both clients parse XML regardless of response `Content-Type`, intentionally differing from the EEID reference.
- The client selects the [SOAP](../network/sas/response/shared/MSALNativeAuthSASActivationResponse.swift) or [PhoneApp](../network/sas/response/shared/MSALNativeAuthSASPhoneAppResponse.swift) envelope parser. Operation-specific [Legacy](../network/sas/response/legacy/) and [EEID](../network/sas/response/eeid/) parsers interpret the result and return shared models. Only Legacy stores routing maps in the [endpoint cache](../network/sas/client/legacy/MSALNativeAuthSASLegacyEndpointCache.swift). Graph uses a DELETE request and status serializer. Both send through `sendMFARequest`. The host supplies the [App Lock verifier](../../public/mfa/MSALNativeAuthMFAAppLock.swift).
- Arrows to `SAS` use exact wire-operation names, not abbreviated SDK method names, including the `Request` suffix on V2 token-change operations.
- Within Mermaid labels, use words or commas instead of literal semicolons: Mermaid treats semicolons as statement separators.
- The diagrams describe source behavior, not evidence of live service success or an APNs delivery guarantee.
- HTTP timeouts still apply. A validation-wait policy does not extend an individual network request's timeout.
- Storage failures and unrelated error paths are omitted from the main sequences. Enrollment/deletion and global-token writes remain explicit; confirmed V2 account-token saves are best-effort. Decisions do not write history.
- Concurrent public calls can resume in either order; the arrows do not promise completion ordering or a particular callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).

## SAS operation names

These names come from the [shared operation names](../network/sas/request/shared/) and [Legacy discovery request](../network/sas/request/legacy/). Activation uses the SOAP operation name; PhoneApp requests use the exact `x-ms-mac-action` value. The SDK participant includes the adapter, so parsing, enhanced-challenge projection, pending-query account projection and endpoint invalidation are local self-calls.

| SDK client method | SAS wire operation |
|---|---|
| `activate` | `ActivateNew` |
| `confirmActivation` | `ConfirmActivation` |
| `validateDeviceToken` | `PhoneAppValidateDeviceToken` |
| `startDeviceTokenChange` | `PhoneAppStartDeviceTokenChangeV2Request` |
| `completeDeviceTokenChange` | `PhoneAppCompleteDeviceTokenChangeV2Request` |
| `getEndpoints` | `PhoneAppGetEndpoints` |
| `checkForAuthentication` | `PhoneAppCheckForAuthentication` |
| `resolveAuthenticationChallenge` | `PhoneAppAuthentication` when a lookup is needed |
| `submitNumberMatchingResponse` | `PhoneAppPinValidation` |
| `authenticationResult` | `PhoneAppAuthenticationResult` |

Legacy endpoint discovery sends `PhoneAppGetEndpoints` only on a cache miss with a nonempty replication scope. The [EEID client](../network/sas/client/eeid/MSALNativeAuthSASEEIDClient.swift) uses its validated communicator URL directly.

### Experimental EEID sample

The iOS MFA sample starts in Legacy mode. To enable the Accounts selector, set `MSAL_MFA_EEID_CLIENT_ID` to the enrolled customer application's Entra client ID and sign the app with its registered bundle ID and matching APNs environment. Do not substitute a user object ID or the legacy sample client ID. Switching is unavailable during active work or a pending prompt. Only the selected client receives callbacks. Each client has its own manager, registration storage, token state and UI model.

EEID enrollment uses the activation URL for SOAP and the validated callback URL for PhoneApp requests. The SDK preserves the original identifier strings for hashing and requests. Both V2 rotation operations carry the same `customerAppId`. Completion uses the same account proof as Legacy, without `groupKey` or `username`. Polling uses the discovery counter proof and an empty GUID. An ambiguous device lookup failure is not treated as an empty inbox. Approval requires standard mode and any required App Lock verification. A successful denial acknowledges processing, not approval.

## Pending-notification polling

An on-demand polling pass shares queries only at the same resolved destination with equivalent routing headers, effective activated token and DOS preventer. The previous token is common to the pass. Polling stops at the first positive discovery.

Polling uses the persisted global activated token when nonempty and otherwise keeps the registration token. This affects only the query; challenge binding uses the original stored registration.

Recognized no-work discovery results continue to the next query. A positive discovery whose details are protocol-classified as expired or use unsupported policy ends the pass with no session. This does not mean every account has no pending request. Other service errors, transport failures, cancellation, malformed responses, account/endpoint mismatches and storage failures remain errors. These polling-only rules do not suppress push or decision failures, add retries, or migrate usernames.

Polling always groups equivalent queries and stops after the first positive discovery.

## Endpoint resolution

Challenge metadata refresh follows Authenticator: nonempty changed display/routing values update the account, while empty values preserve it. Nonempty DOS values are retained on every refresh. The snapshot store combines account/DOS persistence best-effort; a failed write logs a sanitized warning and preserves the validated in-memory session. This does not make enrollment or deletion persistence best-effort.

The manager asks its SAS client to resolve a destination for each new polling query or token-change start. Discovery, selection and derived routing caches belong to that client, not the manager. Local removal notifies the client to invalidate associated routing state. Active authentication sessions and token-change attempts retain their captured destinations independently.

The concrete legacy client caches endpoint maps by the account endpoint's exact URL string. On a cache miss it discovers endpoints when a replication scope is present; without a map or scope it uses the account endpoint. Local removal invalidates that key and prevents older in-flight discovery from repopulating it. No cache lock spans a request, and no endpoint map is persisted or refreshed by version. EEID uses a separate Keychain service scoped to the configured client ID.

## Enhanced authentication pushes

Complete Authenticator-shaped enhanced pushes can provide challenge details without an initial SAS `PhoneAppAuthentication` request. The shared SAS client validates the route, matches a local registration and checks supported policy. Incomplete data or an unmatched account falls back to the existing SAS lookup; unsupported policy does not silently become a weaker challenge. Polling still retrieves details from SAS.

Both Legacy and EEID treat a complete push as a snapshot, not proof that the request is still pending or approved. `PhoneAppAuthentication` reads the stored challenge, not the latest directory policy. SAS checks server-side state when the app submits its decision.

For both enhanced pushes and fetched `PhoneAppAuthentication` responses, three valid values in `firstEntropyChallenge`, `secondEntropyChallenge` and `thirdEntropyChallenge` require number matching. The user enters a number rather than choosing from those values. Empty values allow ordinary approval unless `userCredentialPolicy` explicitly requires number matching. Both clients reject partial or malformed numbers. Fetched `phoneAppInfo` must explicitly set `returnLocationData` and `isSilent` to `no`.

Neither client requires `sasSessionId`. Both submit the challenge GUID and current device `oathCounter` to the endpoint retained by the manager. The discovery counter is used separately for polling proof.

New challenge retrieval uses the current APNs observation, with a lazy global activated fallback when no observation exists. A restarted manager has no prior in-memory observation and falls back to persisted global history.

Push `expiration` is a Unix-seconds deadline, checked at issuance, duplicate reuse and response (`now >= expiration` is expired). SAS responses without an expiration retain an unknown deadline; the SDK invents no TTL, countdown or timer. Decisions are still server-validated, even before a known deadline.

The SAS challenge determines App Lock at issuance. A complete enhanced push supplies the requirement directly. When details are fetched, only the `PhoneAppAuthentication` response supplies it. Duplicate pushes for an active session return `[]` without refreshing policy, endpoint, credentials or deadline. Polling still performs discovery and returns the original object on a match. Contexts are tied to their registration's in-memory generation and discarded when that registration is replaced. A concurrent details response with conflicting identity or number-matching policy is rejected without replacing the already-issued context.

Session contexts, decision reservations and recent-session history use parsed UUID keys, so GUID letter casing does not create another session or permit a concurrent decision. SAS requests and public session objects retain their original GUID text; an empty polling GUID remains a lookup sentinel, not a session key.

After notification processing, a polling pass, or any decision attempt, contexts whose supplied deadlines have elapsed are released unless they own an in-flight decision reservation. This includes a decision rejected by local expiry validation before submission. Reserved contexts remain until the response is reconciled. Unknown deadlines receive no invented lifetime. This cleanup does not mark sessions complete or change the recent-session cache.

Confirmed same-ID reenrollment invalidates the old generation and sessions before saving the replacement. If that save fails, this manager removes the superseded account from its accepted in-memory snapshot, so duplicate and new challenges cannot acquire it. The storage error still propagates; a fresh successful enrollment restores availability.

No active session or expiry is stored on disk. After restart, a complete push can create a new session locally; other requests fetch details again. An object issued by another manager remains invalid.

## Authentication decision lifetime

The shared manager follows Authenticator's five-entry, memory-only recent-session cache. Retrieving a session records it as in progress; duplicate delivery refreshes an in-progress entry's order. A confirmed approval or denial, including a wrong matching number, marks an existing entry complete without refreshing its order. Completed entries retain only a weak reference to the issued object: `respond` recognizes completion for that exact object, while discovery suppresses duplicates by UUID even after the object is released. Reconstructed or superseded objects do not acquire completion identity from a matching UUID. New entries evict the oldest regardless of state, and completing an already-evicted entry does not reinsert it.

Each cache entry records its registration ID. Confirmed re-enrollment clears only that registration's history before saving the replacement, including completions that settled before enrollment confirmation. This prevents the early UUID completion lookup from suppressing a reissued challenge. Unrelated history keeps its order and five-entry bound. Live reservations remain separate: a decision settling after replacement cannot retire the replacement or restore stale history.

See [approval and denial](decision.md) for successful and failed submission sequences.

The legacy number-matching client returns `.approved` for result `6` and `.denied` for result `7`, preserving `authenticate=yes`. Result `5` reports a completed session; other rejections, malformed responses and transport failures throw. A wrong number never causes a second explicit denial request.

This intentionally broadens the experimental `.denied` result: it now includes a rejected number-matching approval, not only an acknowledged explicit denial. Hosts must not treat it as proof that the user tapped Deny. The sample shows an incorrect-number denial message and does not reopen that prompt. Local format errors still permit correction before submission.

The host can explicitly submit again after an uncertain failure while the session remains valid, but not after a service-reported completion or a confirmed wrong-number denial still retained by the cache. A confirmed outcome wins over task cancellation when the client returns it; thrown cancellation still propagates. Neither an error nor cancellation proves that the earlier decision was unapplied.

Decision reservations are separate from replaceable contexts and remain until the client call settles, even across re-enrollment. A new context with the same ID cannot submit concurrently, and the original response cannot complete or remove it. Expiry cleanup retains the original reserved context until reconciliation, then removes expired contexts. Weak identity-only records recognize exact expired originals afterward without retaining sessions, credentials or challenge payloads; reconstructed objects remain invalid sessions. Sample navigation cancels polling and dismisses prompts, but lets submitted decisions settle. The sample records a confirmed wrong-number denial even while the QR scanner is open, then requires acknowledgment before presenting another prompt or starting an ordinary refresh. Enrollment recovery can queue validated sessions behind this presentation gate without clearing the feedback.

The sample keys received/submitted prompts by registration, its local enrollment generation, and GUID. Successful enrollment invalidates only that registration's old prompt keys and queued prompts. A pending old decision retains its captured key and cannot suppress a same-GUID replacement prompt when it settles. Polling discards results for registrations whose generation changed during the request; unrelated registrations and pending wrong-number feedback are preserved.

All sample app delegate push paths call `model.processPush`, which forwards immediately to the SDK, including validation callbacks. During enrollment, the sample buffers up to 16 authentication payloads and their original sessions in memory. After clearing stale prompts for the confirmed registration, it replays the affected pushes through the SDK. A push suspended across the local generation transition also gets one replay. If duplicate suppression returns no session, the sample uses the MFA SPI to check that the exact original object is still active before requeuing it. Matching registration IDs and GUIDs alone cannot distinguish a replaced session. Validation callbacks and decisions are never replayed. Unrelated registrations keep their prompts, and recovered prompts still wait for wrong-number acknowledgment.

Buffering closes when enrollment takes its single recovery snapshot. Replays and new validated sessions still enter the prompt queue, but cannot refill the closed buffer. The buffer is cleared on completion, failure or cancellation; recovery uses a bounded local snapshot, not persistent payload storage or background replay tasks. Overflow, failed revalidation, or another generation change during recovery surfaces the existing push failure message instead of retrying indefinitely. Deletion retains its separate revision guard.

After an owned, uncancelled enrollment confirms, the sample also performs one fresh pending-session discovery. An overlapping SDK details lookup can fail before returning any session, so recovery does not depend on classifying that error or replaying its unclassified payload. Discovery results are checked against registration generations and queued through the same acknowledgment gate. This is best-effort recovery, not an APNs delivery guarantee: the SDK's first-positive discovery behavior does not enumerate every account.

Confirmed enrollment updates the registration list and invalidates stale prompt generations even after navigation cancellation, unless a newer confirmed request or a deletion change for that same registration has superseded the result. Deleting an unrelated registration does not discard the confirmation; push recovery still uses the global deletion revision. Request ordering is tracked independently of view ownership: starting a newer request that later fails does not discard an older confirmation. After late reconciliation clears an old prompt, the next queued prompt is offered through the existing visibility, busy-state and acknowledgment guards. Push replay, fresh discovery and success navigation remain gated on operation ownership and task cancellation, including after their final await. An abandoned view cannot undo confirmed state or report success navigation.

The sample's `MSALMfaSampleModelTests` target is included in the `MSALMfaSdkSample` scheme in `MSAL.xcworkspace`. Continuation-gated regressions cover a failed overlapping push on either side of confirmation, buffer closure while new pushes arrive, cancelled confirmation with wrong-number feedback, both confirmation orderings, a failed newer attempt, cancellation during final discovery, same/unrelated deletion success and failure, and queued-prompt presentation after late reconciliation. The replay-gate waiter fails and exits on timeout before delivering further pushes. Tests use injected SDK operations, not live APNs or backend calls. This change was verified statically only; the tests and sample UI have not been executed.

Decision history is never written to Keychain. A new manager starts with an empty cache. Registration credentials and the global activated/previous pair remain persisted; token-change attempts do not.

The five-entry limit applies to duplicate metadata, not active session contexts. Existing object-identity and in-flight guards remain separate, so eviction never permits concurrent submission of a live session. Use one shared manager; this cache is not a cross-manager or cross-process lock. Host UI presentation deduplication remains the host's responsibility.

## Legacy pending-discovery interpretation

Legacy authentication details project the optional `phoneAppAccountName` scalar as display metadata only. Missing, empty, or whitespace-only values preserve the stored name. Other names are used verbatim for the session and saved account; username remains unchanged. Enhanced pushes do not infer an account name from unverified fields.

For pending lookup only, legacy SAS substitutes a nonempty global activated token into a copy of the account used for query comparison and transmission. Missing or empty global values retain the account token. The existing previous-token field carries the global previous token; identity and authentication-detail processing retain the original account.

Legacy queries can share a result only when their actual routing headers, activated token and DOS preventer match; the manager also requires identical resolved endpoints. CheckForAuthentication results `100` and `101` mean continue searching, with a nonsecret diagnostic for invalid DOS (`100`). Other result codes still fail. Only a successfully parsed auth-details response with explicit empty identity fields is classified as expired for polling suppression; transport, malformed response and account-binding failures are not suppressed. Push handling still reports that expiry.

## Remote-first Graph deletion and cancellation

The legacy client owns its endpoint map in memory, keyed by the account endpoint's exact URL string. It preserves cached selection, the no-scope bypass, and existing discovery/default selection. Invalidation removes only that key and prevents an older in-flight discovery from filling it again. No cache lock spans a request, and no endpoint map is persisted or refreshed by version.

Transport diagnostics retain only bounded internal categories: recognized URL-loading timeouts, whitelisted DNS/offline/connection failures, or an unknown transport failure. All remain general public errors. Raw descriptions, URLs and underlying error metadata are discarded; URL-loading cancellation alone does not imply that the calling task was cancelled. No automatic retry follows these categories.

Deletion accepts only Graph HTTP 204 or 404 after response validation. The manager records confirmed remote deletion, invalidates sessions and attempts local cleanup without a further cancellation check.

The MFA deletion operation is single-use even when cancelled before token acquisition; a later attempt starts a new operation.

SAS also processes the callback for a submitted request, including HTTP failures. Receiving bytes does not establish success: protocol, identity, endpoint and policy validation still apply. Cancellation prevents the next send, not reconciliation of a confirmed effect.

If transport fails before confirmation, local state remains and the remote outcome may be unknown. A caller-initiated retry can reconcile a 404. If accepted deletion is followed by a local storage failure, the same manager retains its in-memory deletion guard and retries only cleanup, without acquiring another token or sending another Graph request. No durable deletion marker or automatic retry is introduced.
