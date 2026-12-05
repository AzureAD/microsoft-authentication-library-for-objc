# MFA manager sequence diagrams

These diagrams describe `MSALNativeAuthMFAManager` orchestration, including host-facing SDK calls and SAS operations:

- [V2 push-token updates](token-update.md): callback-driven waiting, reported-failure recovery, cancellation, and overlapping updates.
- [QR/manual enrollment](enrollment.md): validation before activation returns, the one-second grace period, and late pushes.

GitHub renders the Mermaid blocks. Xcode displays the Markdown source under the MFA `diagrams` group; these files have no target membership and are not framework resources.

## Scope and conventions

- The host forwards APNs notifications using `handlePushNotification(payload:)`. The SDK does not receive APNs notifications directly.
- SAS arrows identify service operations behind the [SAS client contract](../network/sas/client/MSALNativeAuthSASClient.swift). This manager layer contains fail-closed dependency placeholders; concrete clients, networking, and storage are supplied in later implementation layers.
- The diagrams describe source behavior, not evidence of live service success or an APNs delivery guarantee.
- HTTP timeouts still apply. A validation-wait policy does not extend an individual network request's timeout.
- Storage failures and unrelated error paths are omitted from the main sequences. Registration changes require local persistence; decisions do not write history.
- Concurrent public calls can resume in either order; the arrows do not promise completion ordering or a particular callback queue.

Keep these documents synchronized with the [manager implementation](../../public/mfa/MSALNativeAuthMFAManager.swift) and its [regression tests](../../../../test/unit/native_auth/public/mfa/MSALNativeAuthMFAManagerTests.swift).

## Authentication decision lifetime

The shared manager follows Authenticator's five-entry, memory-only recent-session cache. Retrieving a session records it as in progress; duplicate delivery refreshes an in-progress entry's order. A confirmed approval or denial, including a wrong matching number, marks an existing entry complete without refreshing its order. New entries evict the oldest regardless of state, and completing an already-evicted entry does not reinsert it.

```mermaid
sequenceDiagram
    participant App
    participant SDK as MFA Manager
    participant SAS

    App->>SDK: respond(session, action)
    SDK->>SDK: Reject cached completion or concurrent submission
    SDK->>SDK: Reserve live session (memory only)
    SDK->>SAS: Submit decision
    alt Confirmed approval, explicit denial, or wrong number
        SAS-->>SDK: Decision outcome
        SDK->>SDK: Mark existing cache entry complete; release session
        SDK-->>App: approved or denied
    else Error or cancellation
        SAS-->>SDK: Error
        SDK->>SDK: Release in-flight guard; retain incomplete session
        SDK-->>App: Throw; no automatic retry
    end
```

The number-matching client returns approved for SAS result `6` and denied for the confirmed wrong-number result `7`. Result `5` (no active challenge), other rejections, malformed responses and transport errors still throw. A wrong number never causes a second explicit denial request. EEID keeps `authenticate=no`; legacy keeps `authenticate=yes`.

This intentionally broadens the experimental `.denied` result: it now includes a rejected number-matching approval, not only an acknowledged explicit denial. Hosts must not treat it as proof that the user tapped Deny. The sample shows an incorrect-number denial message and does not reopen that prompt. Local format errors still permit correction before submission.

The host can explicitly submit again after a thrown failure, but not a confirmed wrong-number denial still retained by the cache. This does not establish that SAS accepts a retry or a changed answer. An error can still hide an applied decision, so SAS remains responsible for rejecting invalid or already-terminal decisions.

Decision history is never written to Keychain. A new manager starts with an empty cache. Older snapshots' `completedSessionIds` are ignored on decode and disappear on the next successful state write; there is no eager migration write. Registration credentials and token-change markers remain persisted.

The five-entry limit applies to duplicate metadata, not active session contexts. Existing object-identity and in-flight guards remain separate, so eviction never permits concurrent submission of a live session. Use one shared manager; this cache is not a cross-manager or cross-process lock. Host UI presentation deduplication remains the host's responsibility.

## Remote-first Graph deletion and cancellation

Deletion accepts only Graph HTTP 204 or 404 after response validation. The shared HTTP operation arbitrates its serialized completion callback and task cancellation under one lock, delivering at most one completion. If the validated success callback wins, Graph preserves that result through later cancellation. The manager records remote deletion, invalidates sessions and attempts local cleanup without a further cancellation check. SAS retains its post-response cancellation check.

If cancellation wins before the callback, a later response cannot turn it into success. Local state remains, and the remote outcome may be unknown; sending DELETE alone is not confirmation. A caller-initiated retry can reconcile a 404. If accepted deletion is followed by a local storage failure, the same manager retains its in-memory deletion guard and retries only cleanup, without acquiring another token or sending another Graph request. No durable deletion marker or automatic retry is introduced.
