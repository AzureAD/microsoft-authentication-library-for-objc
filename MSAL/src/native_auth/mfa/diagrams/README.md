# MFA manager sequence diagrams

These diagrams cover every public `MSALNativeAuthMFAManager` method and access to its shared instance:

| Public API | Sequence diagram |
|---|---|
| `shared` | [Shared manager access](#shared-manager-access) |
| `updatePushRegistration(deviceToken:apnsEnvironment:)` | [V2 push-token updates](token-update.md) |
| `registerAuthMethod(registrationParameters:)` | [QR/manual enrollment](enrollment.md) |
| `pullPendingNotifications()` | [Pending sign-in requests](pending-notifications.md) |
| `respond(authSession:action:appLock:)` | [Approval and denial](decision.md) |
| `registeredAuthMethods()` | [Local registration reads](registered-methods.md) |
| `deleteAuthMethod(registrationId:tokenProvider:)` | [Remote-first deletion](deletion.md) |
| `handlePushNotification(payload:isolation:)` | [Push routing and authentication sessions](push-notification.md) |

GitHub renders the Mermaid blocks. Xcode displays the Markdown source under the MFA `diagrams` group; these files have no target membership and are not framework resources.

## Shared manager access

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager

    App->>SDK: MSALNativeAuthMFAManager.shared
    opt First access in this process
        SDK->>SDK: Initialize legacy SAS and legacy storage dependencies
    end
    SDK-->>App: Same shared actor instance
    Note over App,SDK: Use this instance for all manager operations and APNs callbacks
```

There is no public initializer or public adapter-selection API. The shared instance uses legacy SAS/storage; EEID-specific behavior below describes the internal adapter path, not a different default. This singleton coordinates one process, not other apps or extensions.

## Scope and conventions

- `registeredAuthMethods` reads and caches the injected storage snapshot, checks cancellation and maps SDK failures through the operation error boundary. It does not contact a server or write storage.
- The shared instance uses the concrete legacy SAS client and Keychain snapshot storage. Accessing `shared` does not load storage. A missing Keychain item yields an empty snapshot; access or decoding failures throw rather than fabricating an empty result.
- `updatePushRegistration` remembers the latest observation in memory and updates registrations sequentially through V2 validation before advancing global token history, deferring global publication if an initially empty account token fails V2. Confirmed account updates are retained in memory and saved best-effort; see [token storage boundaries](token-update.md#token-lifetime-and-migration). `handlePushNotification` handles token/enrollment-validation callbacks, authentication notifications, and unrelated notifications.
- `registerAuthMethod` uses the current APNs observation or global activated fallback and seeds the global activated token only if missing and no stored account still has an empty token after replacing or adding the confirmed registration. This preserves V2 validation on retry for unconfirmed empty-token accounts. It keeps activation and validation in memory, accepts new enrollment validation only while activation is in flight, and gives already-accepted validation a one-second grace period after activation returns. It confirms with the service before persisting the registration; late pushes cannot reopen enrollment.
- `pullPendingNotifications` discovers sessions through the injected SAS contract. `respond` submits approval or denial for an original session object and keeps completion history only in memory.
- `deleteAuthMethod` uses the concrete Graph deletion request to validate provider token metadata and accept only HTTP 204 or 404, then invalidates sessions and removes local account state. Confirmed remote deletion permits local-cleanup-only retries on the same manager. Keychain persistence and shared HTTP execution are implemented here; tests retain request injection.
- Removing the last registration clears global activated/previous token history while retaining the current in-memory observation. Removing one of several registrations preserves the global pair; token-change attempt markers are not persisted.
- Validation callbacks retain their own operation correlation ID and log a link to the initiating operation. Callback cancellation becomes validation interruption for a still-active waiter, not an invented network failure. Unknown callback failures use a bounded internal category; provider errors remain untouched and unlogged.
- Use `MSALNativeAuthMFAManager.shared` in production; public direct construction is no longer available. The singleton coordinates only one process. Tests retain internal dependency injection.
- Response delivery and cancellation are arbitrated in the transport. A response winner is validated and its confirmed effects reconciled despite later cancellation; every subsequent network request still checks cancellation before dispatch. Invalid responses never establish success.
- The host forwards APNs notifications using `handlePushNotification(payload:)`. The SDK does not receive APNs notifications directly.
- Arrows to `SAS` use exact wire-operation names, not abbreviated SDK method names. The `SDK` participant includes the SAS adapter; parsing, enhanced-push projection and cache invalidation are local self-calls.
- The diagrams describe source behavior, not evidence of live service success or an APNs delivery guarantee.
- HTTP timeouts still apply. A validation-wait policy does not extend an individual network request's timeout.
- Storage failures and unrelated error paths are omitted from the main sequences. Enrollment/deletion and global-token writes remain explicit; confirmed V2 account-token saves are best-effort. Decisions do not write history.
- Concurrent public calls can resume in either order; the arrows do not promise completion ordering or a particular callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).

## SAS operation names

These names come from the [legacy](../network/sas/client/MSALNativeAuthSASLegacyClient.swift) and [EEID](../network/sas/client/MSALNativeAuthSASEEIDClient.swift) clients. Activation uses the SOAP operation name; PhoneApp requests use the exact `x-ms-mac-action` value, including the `Request` suffix on V2 token-change operations.

| SDK client method | SAS wire operation |
|---|---|
| `activate` | `ActivateNew` |
| `confirmActivation` | `ConfirmActivation` |
| `validateDeviceToken` | `PhoneAppValidateDeviceToken` |
| `startDeviceTokenChange` | `PhoneAppStartDeviceTokenChangeV2Request` |
| `completeDeviceTokenChange` | `PhoneAppCompleteDeviceTokenChangeV2Request` |
| `getEndpoints` | `PhoneAppGetEndpoints` (legacy only) |
| `checkForAuthentication` | `PhoneAppCheckForAuthentication` |
| `fetchAuthenticationChallenge` | `PhoneAppAuthentication` |
| `submitNumberMatchingResponse` | `PhoneAppPinValidation` |
| `authenticationResult` | `PhoneAppAuthenticationResult` |

Legacy endpoint discovery occurs only on a cache miss with a nonempty replication scope; EEID endpoint resolution makes no discovery request. Ordinary approval through `PhoneAppAuthenticationResult` is legacy-only; EEID uses `PhoneAppPinValidation` for approval and `PhoneAppAuthenticationResult` for denial.

Within Mermaid labels, use words or commas instead of literal semicolons: Mermaid treats semicolons as statement separators.

## Pending-notification polling

An on-demand polling pass checks equivalent wire queries once and finishes after the first positive discovery. It returns at most one session; it does not continue checking other accounts after finding that result. The SAS client determines request equivalence, and the manager also requires exact destination equality.

Before grouping or discovery, `pendingAuthenticationAccount(_:activatedToken:)` projects protocol-specific token inputs. Legacy substitutes the persisted global activated token (empty when absent) and receives the global predecessor. The default projection leaves the account unchanged for EEID's per-account wire contract. The stored account remains authoritative for identity, credentials, and details retrieval; polling never writes the projection back.

Recognized no-work discovery results continue to the next query. A positive discovery whose details are protocol-classified as expired or use unsupported policy ends the pass with no session. This does not mean every account has no pending request. Other service errors, transport failures, cancellation, malformed responses, account/endpoint mismatches and storage failures remain errors. These polling-only rules do not suppress push or decision failures, add retries, or migrate usernames.

Polling always groups equivalent queries and stops after the first positive discovery.

## Endpoint resolution

Challenge metadata refresh follows Authenticator: nonempty changed display/routing values update the account, while empty values preserve it. Nonempty DOS values are retained on every refresh. The snapshot store combines account/DOS persistence best-effort; a failed write logs a sanitized warning and preserves the validated in-memory session. This does not make enrollment or deletion persistence best-effort.

The manager asks its SAS client to resolve a destination for each new polling query or token-change start. Discovery, selection and derived routing caches belong to that client, not the manager. Local removal notifies the client to invalidate associated routing state. Active authentication sessions and token-change attempts retain their captured destinations independently.

Legacy SAS retains an exact-URL-keyed memory map and discovers on a cache miss when a replication scope is present. Without a map or scope it uses the validated account destination. Discovery failures still propagate; no durable cache, version refresh, new fallback or retry is added by this ownership refactor. EEID validates and returns its gateway directly without network discovery or a map cache.

## Enhanced authentication pushes

Complete Authenticator-shaped enhanced pushes can provide challenge details without an initial SAS `PhoneAppAuthentication` request. The SAS client validates the route, matches a local registration, checks supported policy and constructs any protocol-specific decision context. Incomplete data or an unmatched account falls back to the existing SAS lookup; unsupported policy does not silently become a weaker challenge. Polling still retrieves details from SAS.

EEID additionally requires a nonblank `sasSessionId` to bind decisions; if it is absent, the client fetches the challenge instead. Complete EEID pushes retain the existing number-matching requirement, registration/bundle/token binding and decision-response identity checks. They do not change `authenticate=no` or infer any additional authentication evidence.

EEID projects the explicit `isAppLockRequired` requirement (`yes`/`no` in fetched XML, `true`/`false` in enhanced pushes). Approval uses the manager's session-bound host verifier evidence to serialize `isAppLockUsed=yes`; absent or mismatched evidence cannot satisfy a required check. Denial skips verification and sends `no`. The default-enabled internal App Lock gate fails closed when disabled. Other unsupported policy restrictions and `authenticate=no` remain unchanged.

Nonempty enhanced-push fields always attempt projection. Clients without enhanced-push support return no projection and use the same SAS retrieval fallback as incomplete data or absent fields.

New challenge retrieval uses the current APNs observation, with a lazy global activated fallback when no observation exists. A restarted manager has no prior in-memory observation and falls back to persisted global history.

Push `expiration` is a Unix-seconds deadline, checked at issuance, duplicate reuse and response (`now >= expiration` is expired). SAS responses without an expiration retain an unknown deadline; the SDK invents no TTL, countdown or timer. Decisions are still server-validated, even before a known deadline.

Duplicate delivery reuses the exact original object and never refreshes its endpoint, credentials or deadline. Contexts are tied to their registration's in-memory generation and discarded when that registration is replaced. A concurrent details response with conflicting identity or supported policy is rejected without replacing the already-issued context.

Session contexts, decision reservations and recent-session history use parsed UUID keys, so GUID letter casing does not create another session or permit a concurrent decision. SAS requests and public session objects retain their original GUID text; an empty polling GUID remains a lookup sentinel, not a session key.

After notification processing, a polling pass, or any decision attempt, contexts whose supplied deadlines have elapsed are released unless they own an in-flight decision reservation. This includes a decision rejected by local expiry validation before submission. Reserved contexts remain until the response is reconciled. Unknown deadlines receive no invented lifetime. This cleanup does not mark sessions complete or change the recent-session cache.

Confirmed same-ID reenrollment invalidates the old generation and sessions before saving the replacement. If that save fails, this manager removes the superseded account from its accepted in-memory snapshot, so duplicate and new challenges cannot acquire it. The storage error still propagates; a fresh successful enrollment restores availability.

No active session or expiry is stored on disk. After restart, a complete push can create a new session locally; other requests fetch details again. An object issued by another manager remains invalid.

## EEID pending discovery

Endpoint resolution belongs to the SAS adapter. EEID validates and returns the account's gateway, preserving its permitted routing query. It performs no endpoint-discovery request, holds no endpoint cache and treats invalidation as a no-op; no disk cache, version refresh or fallback is introduced.

EEID shares pending queries only when their effective headers, activated token and DOS preventer match, after registration binding validation; the manager also compares resolved endpoints. Discovery results `100` and `101` mean no pending session, with a nonsecret warning for an invalid DOS preventer. Other failures remain errors.

A positive discovery may omit its GUID. Only the subsequent account-and-counter-bound lookup may send an empty GUID; every actionable response must supply a valid GUID and match the selected registration, tenant and object ID before constructing the existing decision context. The manager matches discovery registration/group/username to a local account, without username migration. An explicit empty group/username detail response is classified as expired and may contain an empty GUID; malformed supplied identifiers, missing required elements, mismatched binding/trust and unrelated service errors are not suppressed.

## Authentication decision lifetime

The shared manager follows Authenticator's five-entry, memory-only recent-session cache. Retrieving a session records it as in progress; duplicate delivery refreshes an in-progress entry's order. A confirmed approval or denial, including a wrong matching number, marks an existing entry complete without refreshing its order. Completed entries retain only a weak reference to the issued object: `respond` recognizes completion for that exact object, while discovery suppresses duplicates by UUID even after the object is released. Reconstructed or superseded objects do not acquire completion identity from a matching UUID. New entries evict the oldest regardless of state, and completing an already-evicted entry does not reinsert it.

Each cache entry records its registration ID. Confirmed re-enrollment clears only that registration's history before saving the replacement, including completions that settled before enrollment confirmation. This prevents the early UUID completion lookup from suppressing a reissued challenge. Unrelated history keeps its order and five-entry bound. Live reservations remain separate: a decision settling after replacement cannot retire the replacement or restore stale history.

See [approval and denial](decision.md) for the full public-API sequence, including App Lock, number matching and failed submission.

The number-matching client returns approved for SAS result `6` and denied for the confirmed wrong-number result `7`. Result `5` (no active challenge), other rejections, malformed responses and transport errors still throw. A wrong number never causes a second explicit denial request. EEID keeps `authenticate=no`; legacy keeps `authenticate=yes`.

This intentionally broadens the experimental `.denied` result: it now includes a rejected number-matching approval, not only an acknowledged explicit denial. Hosts must not treat it as proof that the user tapped Deny. The sample shows an incorrect-number denial message and does not reopen that prompt. Local format errors still permit correction before submission.

The host can explicitly submit again after an uncertain failure while the session remains valid, but not after a service-reported completion or a confirmed wrong-number denial still retained by the cache. A confirmed outcome wins over task cancellation when the client returns it; thrown cancellation still propagates. Neither an error nor cancellation proves that the earlier decision was unapplied.

Decision reservations are separate from replaceable contexts and remain until the client call settles, even across re-enrollment. A new context with the same ID cannot submit concurrently, and the original response cannot complete or remove it. Expiry cleanup retains the original reserved context until reconciliation, then removes expired contexts. Weak identity-only records recognize exact expired originals afterward without retaining sessions, credentials or challenge payloads; reconstructed objects remain invalid sessions. Sample navigation cancels polling and dismisses prompts, but lets submitted decisions settle. The sample records a confirmed wrong-number denial even while the QR scanner is open, then requires acknowledgment before presenting another prompt or starting an ordinary refresh. Enrollment recovery can queue validated sessions behind this presentation gate without clearing the feedback.

The sample keys received/submitted prompts by registration, its local enrollment generation, and GUID. Successful enrollment invalidates only that registration's old prompt keys and queued prompts. A pending old decision retains its captured key and cannot suppress a same-GUID replacement prompt when it settles. Polling discards results for registrations whose generation changed during the request; unrelated registrations and pending wrong-number feedback are preserved.

All sample app delegate push paths call `model.processPush`, which forwards immediately to the SDK, including validation callbacks. During enrollment, only payloads that returned authentication sessions are retained in a memory-only buffer of at most 16 entries. After clearing stale prompts for the confirmed registration, the sample reprocesses its buffered authentication pushes through the SDK; it never trusts the old session objects. A push suspended across the local generation transition also gets one SDK revalidation for affected registrations. Validation callbacks are neither buffered nor replayed, and decisions are never replayed. Unrelated registrations keep their prompts, and recovered prompts still wait for wrong-number acknowledgment.

Buffering closes when enrollment takes its single recovery snapshot. Replays and new validated sessions still enter the prompt queue, but cannot refill the closed buffer. The buffer is cleared on completion, failure or cancellation; recovery uses a bounded local snapshot, not persistent payload storage or background replay tasks. Overflow, failed revalidation, or another generation change during recovery surfaces the existing push failure message instead of retrying indefinitely. Deletion retains its separate revision guard.

After an owned, uncancelled enrollment confirms, the sample also performs one fresh pending-session discovery. An overlapping SDK details lookup can fail before returning any session, so recovery does not depend on classifying that error or replaying its unclassified payload. Discovery results are checked against registration generations and queued through the same acknowledgment gate. This is best-effort recovery, not an APNs delivery guarantee: the SDK's first-positive discovery behavior does not enumerate every account.

Confirmed enrollment updates the registration list and invalidates stale prompt generations even after navigation cancellation, unless a newer confirmed request or a deletion change for that same registration has superseded the result. Deleting an unrelated registration does not discard the confirmation; push recovery still uses the global deletion revision. Request ordering is tracked independently of view ownership: starting a newer request that later fails does not discard an older confirmation. After late reconciliation clears an old prompt, the next queued prompt is offered through the existing visibility, busy-state and acknowledgment guards. Push replay, fresh discovery and success navigation remain gated on operation ownership and task cancellation, including after their final await. An abandoned view cannot undo confirmed state or report success navigation.

The sample's `MSALMfaSampleModelTests` target is included in the `MSALMfaSdkSample` scheme in `MSAL.xcworkspace`. Continuation-gated regressions cover a failed overlapping push on either side of confirmation, buffer closure while new pushes arrive, cancelled confirmation with wrong-number feedback, both confirmation orderings, a failed newer attempt, cancellation during final discovery, same/unrelated deletion success and failure, and queued-prompt presentation after late reconciliation. The replay-gate waiter fails and exits on timeout before delivering further pushes. Tests use injected SDK operations, not live APNs or backend calls. This change was verified statically only; the tests and sample UI have not been executed.

Decision history is never written to Keychain. A new manager starts with an empty cache. Registration credentials and the global activated/previous pair remain persisted; token-change attempts do not.

The five-entry limit applies to duplicate metadata, not active session contexts. Existing object-identity and in-flight guards remain separate, so eviction never permits concurrent submission of a live session. Use one shared manager; this cache is not a cross-manager or cross-process lock. Host UI presentation deduplication remains the host's responsibility.

## App Lock and host lifecycle

App Lock does not move UI into the manager. Pass `MSALNativeAuthMFAAppLockConfiguration` to `respond`, with a host-owned `MSALNativeAuthMFAAppLockVerifying` implementation. Its `verifyAppLock(for:)` async throwing method receives the exact SDK-issued session and must return only after fresh biometric or device-passcode verification. Hosts must not cache a prior success or implement the verifier as a reusable Boolean assertion. The SDK trusts the host's local-authentication implementation; this is not hardware attestation.

`session.requiresAppLock` is an immutable projection of the SAS requirement. Configuration `requiresAppLock` adds an app-owned requirement; false never overrides SAS. Merely supplying a verifier does not prompt when neither requirement applies. Denial never invokes it. The sample always supplies a `LocalAuthentication` verifier using `.deviceOwnerAuthentication` and offers a local toggle, off by default. Missing passcode/biometrics, unavailable foreground UI, failure or cancellation prevents approval.

The manager reserves the session before awaiting the host, rejecting concurrent and reentrant responses. After verification, it rechecks task cancellation, exact session identity, reservation, registration generation and known expiration before dispatch. The host should cooperate with cancellation and finish its prompt; the reservation remains until its verifier returns. Missing/failed verification sends no server decision, fabricates no denial, leaves no terminal marker and triggers no automatic retry. Non-cancellation verifier errors become sanitized general MFA errors without retaining host error details.

Internal `MSALNativeAuthMFAAppLockEvidence` is `.notUsed` or `.verified(guid:registrationId:)`, minted only after successful verification and revalidation. SAS adapters validate it with `validatedUsage(for:approving:)` before dispatch. Legacy XML sends `isAppLockUsed=yes` only for verified approval; ordinary unprotected approval and denial send `no`. Both number matching and ordinary approval support it. The evidence remains in memory for that submission and does not alter opaque server context. Already-won, validated SAS responses still complete the session despite later cancellation.

The experimental internal `appLockEnabled` gates on manager and legacy adapter default to enabled. Disable both for rollback: required policies and requested local verification fail closed, and legacy omits the new evidence field. Third-party apps do not depend on broker-only `MSIDFlightManager`; the sample's local preference is configuration, not a rollout flight. Existing CocoaPods source globs include the new Swift API; Xcode source membership is explicit. Generated binary SPM packaging is unchanged.

Legacy details recognize `isAppLockRequired=yes/no` (absent retains the existing legacy `no` default); enhanced notifications use `true/false`. Unknown values remain unsupported. The shared enhanced projector requires explicit `allowsAppLock: true` opt-in. Location collection, MFA PIN, silent authentication and unsupported credential-policy features remain rejected. EEID integration belongs to the next layer: project its documented `phoneAppInfo.isAppLockRequired`, validate evidence, retain context binding and `authenticate=no`, and report actual usage without guessing policy fields. Deployed EEID `yes` behavior and its policy triggers remain unverified.

The sample retains the latest successful APNs callback token and schedules synchronization only when `UIApplication` is active **and** registered for remote notifications. Lifecycle/APNs events resume readiness continuations; no polling or sleep is used for readiness. After a previous update settles, queued work rechecks readiness and skips superseded tokens. A pending update is not displayed as completed, and enrollment awaits synchronization. Background transitions neither cancel nor replay dispatched work; validation notifications continue through the existing app-delegate forwarding path. SDK token storage remains memory-only observation, global activated/previous history and best-effort confirmed per-account saves, without durable attempts.

Focused manager and legacy regressions cover verification, missing/failing verifiers, denial, reentrancy, cancellation, expiry, registration replacement, rollout gates and wire evidence. They are authored but not executed. The sample has no dedicated unit-test target in the current harness; its lifecycle/LocalAuthentication behavior still needs device validation when authorized: background a queued token update, deliver a newer callback, foreground while registered/unregistered, and confirm only the latest ready token starts after prior work settles. Also exercise local toggle off/on, server-required protection with toggle off, failed/cancelled biometrics/passcode, and validation delivery after backgrounding. No sample scheme changes are required.

## Legacy pending-discovery interpretation

Legacy authentication details project the optional `phoneAppAccountName` scalar as display metadata only. Missing or blank values do not request identity migration; username remains unchanged. Enhanced pushes do not infer an account name from unverified fields.

For pending lookup only, legacy SAS substitutes a nonempty global activated token into a copy of the account used for query comparison and transmission. Missing or empty global values retain the account token. The existing previous-token field carries the global previous token; identity and authentication-detail processing retain the original account.

Legacy queries can share a result only when their actual routing headers, activated token and DOS preventer match; the manager also requires identical resolved endpoints. CheckForAuthentication results `100` and `101` mean continue searching, with a nonsecret diagnostic for invalid DOS (`100`). Other result codes still fail. Only a successfully parsed auth-details response with explicit empty identity fields is classified as expired for polling suppression; transport, malformed response and account-binding failures are not suppressed. Push handling still reports that expiry.

## Remote-first Graph deletion and cancellation

The legacy client owns its endpoint map in memory, keyed by the account endpoint's exact URL string. It preserves cached selection, the no-scope bypass, and existing discovery/default selection. Invalidation removes only that key and prevents an older in-flight discovery from filling it again. No cache lock spans a request, and no endpoint map is persisted or refreshed by version.

Transport diagnostics retain only bounded internal categories: recognized URL-loading timeouts, whitelisted DNS/offline/connection failures, or an unknown transport failure. All remain general public errors. Raw descriptions, URLs and underlying error metadata are discarded; URL-loading cancellation alone does not imply that the calling task was cancelled. No automatic retry follows these categories.

Deletion accepts only Graph HTTP 204 or 404 after response validation. The shared HTTP operation arbitrates its serialized completion callback and task cancellation under one lock, delivering at most one completion. If the validated success callback wins, Graph preserves that result through later cancellation. The manager records remote deletion, invalidates sessions and attempts local cleanup without a further cancellation check.

SAS also preserves a winning callback through later cancellation, including validated HTTP failures. Receiving bytes does not establish success: protocol, identity, endpoint and policy validation still apply before confirmed effects are reconciled. Cancellation winning first remains cancellation with an unknown remote outcome. Every subsequent HTTP send checks cancellation before dispatch; this does not authorize extra requests or automatic retries.

If cancellation wins before the callback, a later response cannot turn it into success. Local state remains, and the remote outcome may be unknown; sending DELETE alone is not confirmation. A caller-initiated retry can reconcile a 404. If accepted deletion is followed by a local storage failure, the same manager retains its in-memory deletion guard and retries only cleanup, without acquiring another token or sending another Graph request. No durable deletion marker or automatic retry is introduced.
