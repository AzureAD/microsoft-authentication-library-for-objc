// ------------------------------------------------------------------------------
//
// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files(the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and / or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions :
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.
//
// ------------------------------------------------------------------------------

import Foundation
@_implementationOnly import MSAL_Private

// swiftlint:disable file_length
/// Registers MFA accounts and responds to pending sign-in requests using the configured SAS client.
///
/// Owns registration state, pending validation, authentication sessions, and duplicate suppression.
/// Protocol-specific endpoint resolution and routing caches belong to the SAS client.
/// Actor isolation protects mutable state; operation and identity guards also protect against interleaving across awaits.
/// Network clients own wire protocols and requests, storage owns persistence, and the host owns UI and notification permissions.
/// Raw notification parsing stays on the caller's actor; only normalized Sendable values enter this actor's workflow state.
///
/// SDK-originated failures use `MSALNativeAuthMFAError` and its six action-oriented classifiers.
/// Token-provider errors propagate unchanged for the host to handle; they are not wrapped, classified or logged by MFA.
/// Swift `CancellationError` propagates separately. Neither failure nor cancellation implies rollback or safe replay.
/// Migrating from the earlier proposal: replace `approve`/`deny` with `respond`, inspect `MSALNativeAuthMFADecision`
/// instead of `wasApproved`, and catch `MSALNativeAuthMFAError` directly rather than as a Native Auth error.
///
/// - Warning: This API is experimental. It may be changed in the future without notice. Do not use in production applications.
// swiftlint:disable:next type_body_length
public actor MSALNativeAuthMFAManager {
    /// Internal failure reasons converted to public MFA errors at the operation boundary.
    private typealias Failure = MSALNativeAuthMFAError.Reason

    /// Successful result of processing a validation push for enrollment or an APNs token update.
    /// Produced after checking the push and completing its required SAS validation/completion request,
    /// not merely when the push arrives. This is not a user's sign-in approval or denial.
    /// `ValidationCompletion` delivers this value, or a failure, to the initiating operation.
    private enum ValidationResult: Sendable {
        /// Enrollment push validation succeeded and returned metadata, its SAS endpoint, and any supplied tenant ID.
        /// The waiting enrollment operation must still reconcile this metadata and confirm activation.
        case enrollment(MSALNativeAuthSASValidationResult, MSALNativeAuthSASValidationNotification)

        /// SAS confirmed the device-token change; the in-memory account was updated and persistence attempted.
        case tokenUpdated
    }

    /// In-memory delivery state shared by enrollment and APNs token-update flows.
    /// Connects the initiating async operation to the result of validation-push processing.
    /// If the caller waits first, transitions pending -> waiting -> completed and resumes the caller.
    /// If validation finishes first, transitions pending -> completed and retains the result for the later wait.
    private enum ValidationCompletion {
        /// No validation result is recorded and the initiating operation has not started waiting yet.
        /// The push may already be undergoing processing; this state does not mean it has not arrived.
        case pending

        /// The caller is suspended without blocking a thread until push processing finishes, not just push delivery.
        /// The continuation resumes it with success or an error. The ID lets cancellation or timeout target
        /// this specific wait without detaching a different waiter.
        case waiting(id: UUID, continuation: CheckedContinuation<ValidationResult, Error>)

        /// Validation finished with success or failure. Retains an early result if the caller has not waited yet,
        /// and records completion before resuming an existing waiter so duplicate callbacks cannot complete it again.
        case completed(Result<ValidationResult, Failure>)
    }

    private enum OperationContext {
        @TaskLocal static var correlationId: UUID?
    }

    internal nonisolated static var currentOperationCorrelationId: UUID? {
        OperationContext.correlationId
    }

    /// Coordinates one enrollment or token-change attempt with its asynchronous validation push.
    /// Lives only in memory; a restart does not resume validation callbacks.
    private struct DeviceTokenValidationState {
        /// Identifies the live operation, not a server correlation value.
        let id: UUID

        /// Encoded APNs token captured when this attempt started, not necessarily the latest token.
        let token: String

        /// Determines whether the callback validates enrollment or completes a token change.
        let scenario: MSALNativeAuthSASValidationScenario

        /// Existing registration for a token change; nil while enrolling a new account.
        let account: MSALNativeAuthMFAAccountRecord?

        /// Routed destination captured before Start, independent of later endpoint-map changes.
        let requestEndpoint: URL?

        /// Delivery to the initiating operation; nil after that operation stops waiting.
        var completion: ValidationCompletion?

        /// Prevents duplicate callbacks from processing this attempt across network suspension points.
        var isProcessingNotification = false

        /// Enrollment accepts new validation pushes only while its activation request is in flight.
        var acceptsEnrollmentNotifications = false

        var initiatingCorrelationId: UUID? = OperationContext.correlationId
    }

    /// Binds an app-facing session to the account and SAS challenge used to submit its decision.
    /// Kept only in memory; callers must return the original session object, not reconstruct one.
    private struct SessionContext {
        /// Exact instance returned to the host, reused for duplicates and checked by identity on response.
        let session: MSALNativeAuthMFAAuthSession

        /// Registration snapshot containing the credentials and routing metadata for this challenge.
        let account: MSALNativeAuthMFAAccountRecord

        /// SAS endpoint used to fetch the challenge and submit its decision.
        let endpoint: URL

        /// Encoded APNs token associated with this challenge, retained for the matching response.
        let token: String

        /// Validated SAS response or enhanced push, including policy and protocol data needed to approve or deny.
        let challenge: MSALNativeAuthSASAuthenticationResult

        /// Registration version at issuance; a replacement must not reuse this session's credentials.
        let registrationGeneration: UUID?
    }

    private enum AuthSessionState {
        case inProgress
        case complete
    }

    private final class WeakSession {
        weak var session: MSALNativeAuthMFAAuthSession?

        init(_ session: MSALNativeAuthMFAAuthSession) {
            self.session = session
        }
    }

    private struct RecentAuthSession {
        let id: UUID
        let registrationId: String
        var state: AuthSessionState
        var completedSession: WeakSession?
    }

    /// Owns SAS protocol operations. Nonisolated access allows push parsing on the caller's actor
    /// before the non-Sendable payload is replaced with a normalized notification.
    private let sasClient: any MSALNativeAuthSASClient

    /// Persists registrations and global activated/previous tokens, never live attempts or decision history.
    private let storage: any MSALNativeAuthMFAStoring

    /// Supplies device metadata for activation. A missing or blank value prevents a new activation request.
    private let deviceNameProvider: @Sendable () -> String?

    private let now: @Sendable () -> Date

    /// One-second grace for validation already accepted before activation returned, not a window for new pushes.
    private let waitForEnrollmentValidationGracePeriod: @Sendable () async throws -> Void

    /// Observes waiter installation so callback and cancellation tests do not depend on timer scheduling.
    private let onValidationWaitStarted: (@Sendable () -> Void)?

    typealias DeletionOperationFactory = @Sendable (MSALNativeAuthMFAAccountRecord, UUID) throws -> MSALNativeAuthMFAGraphDeletionOperation
    private let deletionOperationFactory: DeletionOperationFactory

    /// Loaded snapshot plus accepted changes, including best-effort updates whose writes failed.
    private var cachedState: MSALNativeAuthMFAStoredState?

    /// Latest APNs observation, with a lazy global-activated fallback like Authenticator's host adapter.
    /// Retained when the last registration is deleted; never encoded in the storage snapshot.
    private var currentToken: String?

    /// In-memory validation state shared by the initiating operation and push handling.
    /// An unsettled token-change state can remain after its caller cancels.
    private var deviceTokenValidationState: DeviceTokenValidationState?

    /// Covers the entire sequential token-update loop, including gaps between per-account validations.
    private var isUpdatingDeviceToken = false

    /// Registration reserved for deletion, including time spent acquiring a token. Prevents concurrent deletions.
    private var registrationIdBeingDeleted: String?

    /// Set just before Graph submission and cleared on exit. Unlike token acquisition, this phase
    /// blocks decisions for the selected registration as well as enrollment and token updates.
    private var isSubmittingDeletion = false

    /// In-memory tombstones for confirmed remote deletions, even if local cleanup fails.
    /// Retries skip Graph and finish cleanup; successful reenrollment removes the corresponding tombstone.
    private var remotelyDeletedRegistrationIds: Set<String> = []

    /// Per-registration markers changed on enrollment and confirmed deletion.
    /// Comparing snapshots across awaits rejects responses for a deleted or replaced registration.
    private var registrationGenerations: [String: UUID] = [:]

    /// Active sessions keyed by challenge GUID. Reuses issued objects until completion or invalidation.
    private var sessionContexts: [UUID: SessionContext] = [:]
    // A registration replacement can discard contexts while their service requests are still in flight.
    private var decisionReservations: [UUID: SessionContext] = [:]
    // Recognize expired originals without retaining their objects, credentials or challenge payloads.
    private var expiredSessions: [ObjectIdentifier: WeakSession] = [:]

    /// Authenticator-parity cap for the in-memory recent challenge-ID duplicate-delivery guard.
    private static let recentAuthSessionCapacity = 5

    /// Completion does not refresh order or reinsert evicted entries.
    /// This is not durable replay protection; SAS owns terminal challenge validation.
    private var recentAuthSessions: [RecentAuthSession] = []

    /// Use one shared manager for the hosting app's enrollment, APNs callbacks and session operations.
    /// This coordinates this process only, not other apps or extensions accessing the same storage.
    public static let shared = MSALNativeAuthMFAManager()

    /// Experimental sample opt-in. Retain one manager for the enrolled application's client ID.
    /// Its registrations, APNs state and live sessions are separate from `shared`.
    @_spi(MFA)
    public static func eeid(clientId: UUID) -> MSALNativeAuthMFAManager {
        MSALNativeAuthMFAManager(
            sasClient: MSALNativeAuthSASEEIDClient(clientId: clientId),
            storage: MSALNativeAuthMFAKeychain(eeidClientId: clientId)
        )
    }

    /// Enrollment derives device metadata internally; no device name is supplied by the host.
    private init() {
        sasClient = MSALNativeAuthSASLegacyClient()
        storage = MSALNativeAuthMFAKeychain()
        deviceNameProvider = { MSIDDeviceId.deviceHardwareType() }
        now = { Date() }
        waitForEnrollmentValidationGracePeriod = { try await Task.sleep(for: .seconds(1)) }
        onValidationWaitStarted = nil
        deletionOperationFactory = { account, correlationId in
            try MSALNativeAuthMFAGraphDeletionOperation(account: account, correlationId: correlationId)
        }
    }

    internal init(
        sasClient: any MSALNativeAuthSASClient,
        storage: any MSALNativeAuthMFAStoring,
        deviceNameProvider: (@Sendable () -> String?)? = nil,
        waitForEnrollmentValidationGracePeriod: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(1))
        },
        onValidationWaitStarted: (@Sendable () -> Void)? = nil,
        deletionOperationFactory: @escaping DeletionOperationFactory = { account, correlationId in
            try MSALNativeAuthMFAGraphDeletionOperation(account: account, correlationId: correlationId)
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.sasClient = sasClient
        self.storage = storage
        self.deviceNameProvider = deviceNameProvider ?? { MSIDDeviceId.deviceHardwareType() }
        self.waitForEnrollmentValidationGracePeriod = waitForEnrollmentValidationGracePeriod
        self.onValidationWaitStarted = onValidationWaitStarted
        self.deletionOperationFactory = deletionOperationFactory
        self.now = now
    }

    /// Supplies the latest APNs token and updates the push destination of existing MFA registrations.
    /// Call for every successful APNs registration callback, including when no accounts have been added yet.
    /// Supply raw token bytes and the environment matching the hosting app's signed entitlement.
    /// This does not request notification permission or register a new account.
    /// Remembers the latest observation in memory; after restart, falls back to the global activated token.
    /// With no accounts, advances the global activated/previous pair without a service call.
    /// Updates existing registrations sequentially using V2 validation without reenrolling accounts.
    /// Forward validation pushes through `handlePushNotification`, including while this operation is pending.
    /// After a successful start request, waits for validation without a local deadline; network request timeouts still apply.
    /// A missing validation push can leave this call pending until cancellation. Overlapping updates are rejected,
    /// not queued, even if a newer token arrives; the latest observation does not change the in-flight target.
    /// Confirmed account updates are retained in memory and saved best-effort.
    /// Reported account failures do not stop remaining accounts; the first failure is thrown after processing finishes.
    /// The global pair advances after V2 processing even when some or all accounts report failure.
    /// If an initially empty account token fails V2, global publication is deferred so retries cannot skip validation.
    /// Cancellation stops additional requests without rolling back confirmed accounts.
    /// After reported failures, a later explicit call can retry unconfirmed registrations on the same manager.
    /// After a process restart, supply the latest APNs token again to start fresh updates for unconfirmed registrations.
    /// Live guards bind completion to the captured target and registration.
    /// Confirmed completion is reconciled best-effort even if the initiating task was cancelled.
    /// Keep forwarding validation pushes after cancellation: this manager retains an unsettled
    /// token-change state until its callback settles. Unrelated validation pushes do not fail that attempt.
    /// A locally older token does not prove that the server update failed. SAS must support repeated start requests
    /// and validate completion against the supplied token and server counter; a fresh attempt does not guarantee recovery.
    /// Do not log the token.
    public func updatePushRegistration(
        deviceToken: Data,
        apnsEnvironment: MSALNativeAuthMFAAPNsEnvironment
    ) async throws {
        try await withErrorMapping { manager in
            try await manager.updateDeviceToken(deviceToken, environment: apnsEnvironment)
        }
    }

    /// Registers an account using decoded QR text or a manually entered activation code and URL.
    /// Throws if registration cannot be completed. QR payloads, secret keys, and device tokens are not included in the result.
    /// Both input forms require a current APNs observation or global activated token; absence produces `isPushTokenMissing`.
    /// Await `updatePushRegistration` with the latest token before starting enrollment.
    /// Validates and normalizes activation input, rejecting unsupported or unsafe input.
    /// Forward validation pushes through `handlePushNotification`, even while activation is in flight.
    /// Pending enrollment lives only in memory; only the confirmed registration is persisted.
    /// Accepts new enrollment validation pushes only while activation is in flight, not after its response or failure.
    /// On activation success, gives already accepted validation up to one second to finish; otherwise enrollment fails.
    /// A late push cannot reopen enrollment, including after a process restart.
    /// Validates the expected account, then confirms with the service before saving the registration locally.
    /// Returns only after confirmation and local persistence succeed.
    /// A lost confirmation response or local save failure throws without returning a registration;
    /// the service may already have activated the method. Cancellation does not undo service calls.
    /// No automatic retry, status reconciliation or compensating deletion is provided.
    /// After failure or restart, another call starts a fresh activation rather than resuming the previous attempt.
    /// Already-accepted validation may finish after the caller stops waiting; its result is discarded, not saved or confirmed.
    /// Overlapping enrollment is rejected until the current flow and any accepted validation request finish.
    /// Fresh enrollment does not reconcile an earlier server outcome or guarantee that an activation code can be reused.
    public func registerAuthMethod(
        registrationParameters: MSALNativeAuthMFARegistrationParameters
    ) async throws -> MSALNativeAuthMFARegistrationResult {
        try await withErrorMapping { manager in
            try await manager.enrollAccount(registrationParameters)
        }
    }

    /// Checks for pending sign-in requests, returning at most one actionable session per call.
    /// Equivalent discovery requests are checked once. No accounts means no service calls.
    /// Each pass performs discovery even for active sessions. A matching discovery returns the original
    /// valid session object, including one previously issued by `handlePushNotification`.
    /// Stops after the first positive discovery, including when its details identify an unsupported or expired request.
    /// An empty array means this pass found no actionable session, not that every registration has no pending work.
    /// Recognized no-work discovery responses continue to the next query. Other discovery failures throw.
    /// Protocol-classified expired details and unsupported policy return an empty array; cancellation, transport,
    /// storage, malformed data and identity/endpoint binding failures still throw. No automatic retry is performed.
    /// The host owns presentation and passes the original returned session to `respond`.
    /// Every returned session supports both approval and denial. The manager still validates each submitted action.
    public func pullPendingNotifications() async throws -> [MSALNativeAuthMFAAuthSession] {
        try await withErrorMapping { manager in
            try await manager.fetchPendingSessions()
        }
    }

    /// Submits an explicit approval or denial for the original session object returned by this manager.
    /// This overload supplies no verifier. If `authSession.requiresAppLock` is true, approval fails locally;
    /// use `respond(authSession:action:appLock:)` instead. Denial never requires verification.
    public func respond(
        authSession: MSALNativeAuthMFAAuthSession,
        action: MSALNativeAuthMFAAction
    ) async throws -> MSALNativeAuthMFADecision {
        try await respond(authSession: authSession, action: action, appLock: .init())
    }

    /// Submits an explicit decision with host-owned App Lock protection for this response.
    /// Approval requires fresh verification if either the session or the app requires it. Denial skips verification.
    /// Missing or failed verification sends no decision and permits a new explicit response.
    /// Rejects already-submitted or completed sessions; neither `guid` nor `registrationId` can reconstruct a session.
    /// For number matching, pass `.approve(number:)` with a number in the format required by the service contract.
    /// Missing, empty or malformed required input fails before submission; it never falls back to ordinary approval.
    /// Pass `.approve(number: nil)` only when authoritative policy and backend support permit ordinary approval.
    /// Legacy SAS ordinary approval is used only for a validated session that does not require number matching.
    /// Pass `.deny` without a number. Every returned session supports both actions, subject to service and session validation.
    /// Unsupported policy detected on revalidation fails before submission rather than permitting a deny-only fallback.
    /// Returns `.approved` for acknowledged approval. A confirmed wrong matching number returns `.denied`,
    /// as does an acknowledged explicit denial. A wrong number completes the local session without an extra denial request.
    /// Other service rejections, transport failure and thrown cancellation never become `.denied` as a fallback.
    /// A confirmed response returned by the client wins over task cancellation and is returned to the caller.
    /// A thrown `CancellationError` propagates instead; cancellation alone does not prove the decision was unapplied.
    /// Neither decision means hosted sign-in completed or a token was issued.
    /// Concurrent submissions are rejected. Acknowledged decisions are remembered in a five-entry in-memory cache,
    /// not persisted; eviction or a new manager loses that history. A service-reported closed session is also retired.
    /// Uncertain failures and thrown cancellation leave the session incomplete.
    /// The host may explicitly submit again; the SDK never retries automatically and SAS decides whether it is still valid.
    /// Neither an error nor a cache miss proves that an earlier decision was not applied. Do not retry a confirmed wrong number.
    /// The expected number is never exposed. Do not log the entered number.
    public func respond(
        authSession: MSALNativeAuthMFAAuthSession,
        action: MSALNativeAuthMFAAction,
        appLock: MSALNativeAuthMFAAppLockConfiguration
    ) async throws -> MSALNativeAuthMFADecision {
        try await withErrorMapping { manager in
            try await manager.submitDecision(authSession, action: action, appLock: appLock)
        }
    }

    /// Reads registered account display metadata from SDK-owned Keychain storage.
    /// Returns an empty array when none are stored; pending enrollments are excluded.
    /// Does not contact SAS or detect server-side removal. Storage failures throw.
    public func registeredAuthMethods() async throws -> [MSALNativeAuthMFARegistrationResult] {
        try await withErrorMapping { manager in
            try manager.readRegistrations()
        }
    }

    /// Deletes the registered authentication method through Microsoft Graph, then removes its local credentials and sessions.
    /// Currently supports commercial-cloud registrations only.
    /// The shared provider acquires a delegated Graph token for the supplied account, authority, scopes and claims.
    /// If acquisition throws, propagate that exact error without wrapping, classifying or logging it, and do not send DELETE.
    /// The host handles its provider's errors, including explicit sign-in cancellation, at this call site.
    /// Only SDK-detected failures, including validation of a successfully returned result, use `MSALNativeAuthMFAError`.
    /// The SDK requests essential `ngcmfa`; Graph enforces recent strong authentication.
    /// Native and web-based providers return the same feature-neutral token result.
    /// The SDK checks the returned tenant/object ID, authority host, expiry, Bearer scheme and Graph scope before deletion.
    /// A login hint is not identity proof. Tokens are neither parsed nor stored with MFA registrations.
    /// HTTP 204 or 404 permits local removal; other failures retain the local registration and throw.
    /// Cancellation is checked before submission. Once submitted, DELETE is awaited even if the caller cancels.
    /// A transport failure can leave the remote outcome unknown; a caller-initiated retry reconciles a 404.
    /// After confirmed remote success, sessions stay invalidated even if cancellation or local persistence failure occurs.
    /// Retrying on the same manager finishes pending local cleanup without another token or Graph request.
    /// Retrieval and decisions remain available while token acquisition is pending. A target decision still submitting
    /// prevents Graph deletion; once DELETE is submitted, decisions for that registration are blocked until deletion finishes.
    /// A target decision reservation blocks deletion even if re-enrollment invalidated or reissued its session context.
    /// Conflicting enrollment, token reconciliation or deletion is rejected without automatic retry.
    /// Only the selected method is removed; other registrations and the host OAuth cache remain.
    /// Removing the last registration clears global activated/previous tokens but retains the current in-memory observation.
    /// Token acquisition may present UI; the provider must marshal UI work to the main actor. Never log token requests/results.
    public func deleteAuthMethod(
        registrationId: String,
        tokenProvider: any MSALTokenProvider
    ) async throws {
        let correlationId = UUID()
        try await withErrorMapping(correlationId: correlationId) { manager in
            try await manager.deleteRegistration(
                registrationId: registrationId,
                tokenProvider: tokenProvider,
                correlationId: correlationId
            )
        }
    }

    /// Processes Apple's notification `userInfo` unchanged, with no host-side filtering or dictionary conversion.
    /// Pass `notification.request.content.userInfo`, `response.notification.request.content.userInfo`,
    /// or the remote-notification callback's `userInfo`. Never log the payload.
    /// Extracts and validates supported MFA fields and ignores unrelated fields, including nested `aps` content.
    /// A top-level `type` takes precedence; a `data` wrapper is consulted only when the top-level type is absent.
    /// Arbitrary values are never stringified. Malformed recognized MFA payloads or mismatched context throw.
    /// Leave `isolation` at its default to process the raw payload on the caller's actor.
    /// Authentication notifications retrieve validated sessions associated with stored registrations.
    /// Successful enrollment/token-update validation returns no sessions and lets the pending initiating operation continue.
    /// Missing or unrelated notification types return no sessions without an MFA service call, unless
    /// input, storage or cancellation checks fail first. Every returned session supports both approval and denial.
    /// Unsupported policy throws rather than returning a deny-only session; further validation can still reject either action.
    ///
    /// Complete enhanced pushes can supply session details without a SAS lookup; incomplete or unmatched pushes
    /// fall back to SAS retrieval. Unsupported policy fails rather than exposing a partially actionable session.
    /// Server-provided push expiration is checked before issue, cached reuse and response; no deadline is invented.
    /// Returns an empty array if this manager already issued the active session by push or polling.
    /// Overlapping deliveries return the session only to the call that issued it. Keep the original object
    /// or use `pullPendingNotifications()` to rediscover it. Expired, completed or submitting sessions still throw.
    /// Replacing a registration invalidates its previously issued sessions. Active sessions are never persisted.
    /// The host owns presentation options, completion handlers and iOS background-execution expiration handling.
    /// Calling or awaiting this API does not keep the app running or extend iOS background execution time.
    /// Meet system callback deadlines without waiting for user interaction. Cancellation/interruption does not imply
    /// rollback or safe replay. `actionIdentifier` belongs to `UNNotificationResponse`, not `userInfo`.
    /// The host interprets explicit user actions and calls `respond` with the returned session when permitted.
    /// Delivery or a notification tap alone is not approval; this handler neither presents UI nor submits a decision.
    public func handlePushNotification(
        payload: [AnyHashable: Any],
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> [MSALNativeAuthMFAAuthSession] {
        let parsedNotification = Result {
            try MSALNativeAuthSASNotification.parse(payload, usesEEID: sasClient.usesEEID)
        }

        return try await withErrorMapping { manager in
            try await manager.processNotification(parsedNotification.get())
        }
    }

    /// Lets the sample reconcile a buffered push after enrollment without reviving a replaced session.
    /// This is a snapshot only. `respond` rechecks the session before submitting a decision.
    @_spi(MFA)
    public func isActiveSession(_ session: MSALNativeAuthMFAAuthSession) -> Bool {
        guard let id = UUID(uuidString: session.guid), let context = sessionContexts[id],
              context.session === session, decisionReservations[id] == nil else { return false }
        return (try? validateSessionContext(context)) != nil
    }

    // MARK: - Private

    private func withErrorMapping<Value: Sendable>(
        correlationId: UUID = UUID(),
        _ operation: @Sendable (isolated MSALNativeAuthMFAManager) async throws -> Value
    ) async throws -> Value {
        try await OperationContext.$correlationId.withValue(correlationId) {
            do {
                return try await operation(self)
            } catch let error as MSALNativeAuthMFATokenProviderError {
                throw error.underlying
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw MSALNativeAuthMFAError.from(error, correlationId: correlationId)
            }
        }
    }

    /// Projects locally stored accounts into registration results without contacting a server.
    /// - Returns: The registrations in the current stored-state snapshot.
    /// - Throws: Cancellation or a storage-loading failure.
    private func readRegistrations() throws -> [MSALNativeAuthMFARegistrationResult] {
        try loadState().accounts.map { account in
            MSALNativeAuthMFARegistrationResult(
                registrationId: account.phoneAppDetailId,
                accountName: account.name,
                username: account.username
            )
        }
    }

    /// Deletes a registration remotely, then invalidates its sessions and removes its local state.
    ///
    /// A previously confirmed remote deletion retries only local cleanup. Provider failures are wrapped for
    /// the operation boundary to unwrap; a failed local save does not undo a confirmed remote deletion.
    /// - Parameters:
    ///   - registrationId: Identifier of the locally registered authentication method.
    ///   - tokenProvider: Acquires the delegated token required by the Graph deletion request.
    /// - Throws: Missing or changed registration, conflicting work, token/provider, network, storage, or cancellation errors.
    private func deleteRegistration(
        registrationId: String,
        tokenProvider: any MSALTokenProvider,
        correlationId: UUID
    ) async throws {
        let storedState = try loadState()
        guard registrationIdBeingDeleted == nil else {
            throw Failure.operationInProgress
        }

        guard let account = storedState.accounts.first(where: { $0.phoneAppDetailId == registrationId }) else {
            throw Failure.registrationNotFound
        }

        if remotelyDeletedRegistrationIds.contains(registrationId) {
            try removeDeletedRegistrationLocally(account)
            return
        }

        let operation = try deletionOperationFactory(account, correlationId)
        let registrationGeneration = registrationGenerations[registrationId]
        registrationIdBeingDeleted = registrationId
        defer {
            registrationIdBeingDeleted = nil
            isSubmittingDeletion = false
        }

        try await operation.execute(tokenProvider: tokenProvider, isolation: self) {
            // Token acquisition can present UI and allow other manager operations to run.
            guard deviceTokenValidationState == nil,
                  !isUpdatingDeviceToken,
                  !decisionReservations.values.contains(where: { $0.account.phoneAppDetailId == registrationId }) else {
                throw Failure.operationInProgress
            }

            guard registrationGeneration == registrationGenerations[registrationId] else {
                throw Failure.unknownAccount
            }

            isSubmittingDeletion = true
        }

        // A confirmed remote deletion must invalidate sessions even if the local save fails or the caller cancels.
        remotelyDeletedRegistrationIds.insert(account.phoneAppDetailId)
        registrationGenerations[account.phoneAppDetailId] = UUID()
        try removeDeletedRegistrationLocally(account)
    }

    /// Observes an APNs token and updates registrations sequentially using one immutable target.
    ///
    /// The observation changes before conflict checks. Global history advances unless an initially empty token fails V2;
    /// unsettled validation state can outlive cancellation, but not a reported request failure.
    /// - Parameters:
    ///   - data: Raw APNs device-token bytes.
    ///   - environment: APNs environment used to encode and register the token.
    /// - Throws: Invalid token, conflicting work, the first account failure, storage, or cancellation errors.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func updateDeviceToken(_ data: Data, environment: MSALNativeAuthMFAAPNsEnvironment) async throws {
        let deviceToken = try MSALNativeAuthMFADeviceToken.encode(data, environment: environment)
        currentToken = deviceToken

        guard deviceTokenValidationState == nil, !isUpdatingDeviceToken, !isSubmittingDeletion else {
            throw Failure.operationInProgress
        }

        var storedState = try loadState()
        isUpdatingDeviceToken = true
        defer {
            isUpdatingDeviceToken = false
        }

        let oldActivatedToken = storedState.activatedToken
        let advancesGlobalToken = oldActivatedToken != deviceToken
        if !advancesGlobalToken {
            // Authenticator's sovereign-support branch is enabled by default. Missing historical
            // account values are migrated only when the global token already matches this observation.
            for index in storedState.accounts.indices where storedState.accounts[index].activatedToken.isEmpty {
                storedState.accounts[index].activatedToken = deviceToken
                try saveState(storedState)
            }
        }
        let accountsToUpdate = storedState.accounts.filter {
            advancesGlobalToken || $0.activatedToken != deviceToken
        }

        var firstFailure: Error?
        var hasFailedEmptyAccountToken = false
        // For simplicity, we currently support one account per V2 validation cycle.
        // Unlike this implementation, Authenticator's SDK batches accounts with compatible routing.
        for account in accountsToUpdate {
            try Task.checkCancellation()

            do {
                try await updateDeviceToken(for: account, token: deviceToken, environment: environment)
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw CancellationError()
                }
                if account.activatedToken.isEmpty {
                    hasFailedEmptyAccountToken = true
                }
                if firstFailure == nil {
                    firstFailure = error
                }
            }
        }

        // Retain the global mismatch so a failed empty account cannot become migration-eligible after restart.
        if advancesGlobalToken && !hasFailedEmptyAccountToken {
            // Global publication is a workflow checkpoint, not proof that every account succeeded.
            var updatedState = try (cachedState ?? storage.load())
            updatedState.previousToken = oldActivatedToken
            updatedState.activatedToken = deviceToken
            do {
                try saveState(updatedState)
            } catch {
                if firstFailure == nil { throw error }
                MSALNativeAuthLogger.log(level: .warning, context: nil, format: "MFA global token persistence failed")
            }
        }
        if let firstFailure {
            throw firstFailure
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func updateDeviceToken(
        for account: MSALNativeAuthMFAAccountRecord,
        token: String,
        environment: MSALNativeAuthMFAAPNsEnvironment
    ) async throws {
        try ensureRegistrationAvailable(account.phoneAppDetailId)
        guard !account.phoneAppDetailId.isEmpty else {
            throw Failure.invalidResponse
        }
        guard !account.secret.isEmpty else {
            throw Failure.missingSecretKey
        }

        let requestEndpoint = try await sasClient.resolveEndpoint(for: account)
        try Task.checkCancellation()
        let attemptId = UUID()

        deviceTokenValidationState = DeviceTokenValidationState(
            id: attemptId,
            token: token,
            scenario: .tokenChange,
            account: account,
            requestEndpoint: requestEndpoint,
            completion: .pending
        )
        var preservePendingValidation = false
        defer {
            if deviceTokenValidationState?.id == attemptId {
                if case .completed? = deviceTokenValidationState?.completion {
                    deviceTokenValidationState = nil
                } else if preservePendingValidation {
                    deviceTokenValidationState?.completion = nil
                } else {
                    deviceTokenValidationState = nil
                }
            }
        }

        do {
            do {
                try await sasClient.startDeviceTokenChange(
                    account: account,
                    token: token,
                    environment: environment,
                    endpoint: requestEndpoint
                )
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw CancellationError()
                }
                // An early callback already owns Complete; let it settle before installing the next account's handler.
                if deviceTokenValidationState?.isProcessingNotification == true {
                    _ = try await waitForValidation(attemptId)
                }
                throw error
            }
            _ = try await waitForValidation(attemptId)
        } catch {
            preservePendingValidation = error is CancellationError || Task.isCancelled
            throw error
        }
    }

    /// Activates, validates, confirms, and persists an MFA registration using flow-local pending state.
    ///
    /// Requires a current observation or global activated fallback. Each call starts a new activation.
    /// An in-flight validation callback may outlive its waiter, but cannot confirm or persist an abandoned enrollment.
    /// Server-confirmed enrollment is persisted even if cancellation occurs while confirmation is in flight.
    /// A confirmed replacement invalidates its old sessions and history before saving; failed persistence makes the old account unavailable.
    /// - Parameter parameters: Raw registration input supplied by the app.
    /// - Returns: The confirmed registration projected for the caller.
    /// - Throws: Invalid input, missing push registration, conflicting work, validation, network, storage, or cancellation errors.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func enrollAccount(
        _ parameters: MSALNativeAuthMFARegistrationParameters
    ) async throws -> MSALNativeAuthMFARegistrationResult {
        let (activationCode, activationURL) = try parameters.parseActivation()
        let storedState = try loadState()
        guard let deviceToken = currentDeviceToken(in: storedState) else {
            throw Failure.missingPushRegistration
        }

        guard deviceTokenValidationState == nil, !isUpdatingDeviceToken, !isSubmittingDeletion else {
            throw Failure.operationInProgress
        }

        guard let deviceName = deviceNameProvider(),
              !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.invalidResponse
        }

        let enrollmentId = UUID()
        deviceTokenValidationState = DeviceTokenValidationState(
            id: enrollmentId,
            token: deviceToken,
            scenario: .enrollment,
            account: nil,
            requestEndpoint: nil,
            completion: .pending,
            acceptsEnrollmentNotifications: true
        )
        defer {
            if deviceTokenValidationState?.id == enrollmentId {
                deviceTokenValidationState?.completion = nil
                if deviceTokenValidationState?.isProcessingNotification != true {
                    deviceTokenValidationState = nil
                }
            }
        }

        let activation: MSALNativeAuthSASActivationResult
        do {
            defer { deviceTokenValidationState?.acceptsEnrollmentNotifications = false }
            activation = try await sasClient.activate(
                code: activationCode,
                endpoint: activationURL,
                token: deviceToken,
                deviceName: deviceName
            )
        }

        guard case .enrollment(let validationResponse, let notification) =
                try await waitForValidation(enrollmentId) else {
            throw Failure.unexpectedNotification
        }

        if let validationTenantId = notification.tenantId,
           !MSALNativeAuthSASValidationNotification.matchesTenant(validationTenantId, activation.tenantId) {
            throw Failure.invalidResponse
        }
        guard notification.matchesObjectId(activation.objectId) else {
            throw Failure.invalidResponse
        }

        // SAS can leave the validation username empty; activation remains the identity source.
        guard validationResponse.username.isEmpty ||
              validationResponse.username.caseInsensitiveCompare(activation.username) == .orderedSame else {
            throw Failure.invalidResponse
        }

        try Task.checkCancellation()
        let registrationId = try await sasClient.confirmActivation(
            code: activation.confirmationCode,
            endpoint: activationURL
        )

        let account = MSALNativeAuthMFAAccountRecord(
            phoneAppDetailId: registrationId,
            name: validationResponse.accountName,
            username: activation.username,
            secret: activation.secret,
            groupKey: validationResponse.groupKey,
            tenantId: activation.tenantId,
            objectId: activation.objectId,
            endpoint: notification.endpoint,
            replicationScope: sasClient.usesEEID ? activation.replicationScope ?? "" : "",
            routingHint: sasClient.usesEEID ? activation.routingHint ?? "" : "",
            countryCode: sasClient.usesEEID ? activation.countryCode ?? "" : "",
            activatedToken: deviceToken,
            dosPreventer: validationResponse.dosPreventer
        )

        // Confirmation supersedes old credentials even if persisting their replacement fails.
        registrationGenerations[account.phoneAppDetailId] = UUID()
        sessionContexts = sessionContexts.filter { $0.value.account.phoneAppDetailId != account.phoneAppDetailId }
        recentAuthSessions.removeAll { $0.registrationId == account.phoneAppDetailId }

        // Persist a server-confirmed enrollment even if the UI was cancelled while the response arrived.
        var updatedState = try (cachedState ?? storage.load())
        updatedState.accounts.removeAll { $0.phoneAppDetailId == account.phoneAppDetailId }
        cachedState = updatedState
        updatedState.accounts.append(account)
        // Keep failed empty-token accounts ineligible for local migration on the next token update.
        if updatedState.activatedToken == nil,
           !updatedState.accounts.contains(where: { $0.activatedToken.isEmpty }) {
            updatedState.activatedToken = deviceToken
        }
        try saveState(updatedState)

        remotelyDeletedRegistrationIds.remove(account.phoneAppDetailId)

        return MSALNativeAuthMFARegistrationResult(
            registrationId: account.phoneAppDetailId,
            accountName: account.name,
            username: account.username
        )
    }

    /// Handles a normalized SAS push by projecting/fetching a challenge or settling enrollment/token-change validation.
    ///
    /// Validates callback identity and routing before changing the pending operation. New enrollment validation
    /// requires an active activation request. Token-change callbacks can persist success even without a waiter;
    /// enrollment validation results are retained only for the current flow.
    /// - Parameter notification: Parsed push content, or `nil` for an unrelated notification.
    /// - Returns: One authentication session for a challenge push; otherwise an empty array.
    /// - Throws: Unexpected or untrusted callbacks, validation, challenge, network, storage, or cancellation errors.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func processNotification(
        _ notification: MSALNativeAuthSASNotification?
    ) async throws -> [MSALNativeAuthMFAAuthSession] {
        defer { pruneExpiredSessionContexts() }
        _ = try loadState()
        guard let notification else {
            return []
        }

        let validationNotification: MSALNativeAuthSASValidationNotification
        switch notification {
        case .authentication(let guid, let endpoint, let fields):
            let result = try await fetchAuthSession(guid: guid, endpoint: endpoint, account: nil, counter: nil, fields: fields)
            return result.isNew ? [result.session] : []
        case .validation(let validation):
            validationNotification = validation
        }

        let validationEndpoint = validationNotification.endpoint
        guard let pendingValidation = deviceTokenValidationState else {
            throw Failure.unexpectedNotification
        }
        if pendingValidation.scenario == .enrollment, !pendingValidation.acceptsEnrollmentNotifications {
            throw Failure.unexpectedNotification
        }
        if case .completed? = pendingValidation.completion {
            throw Failure.unexpectedNotification
        }

        defer {
            // Keep unfinished token changes for a later callback, even when their caller stopped waiting.
            if let activeValidation = deviceTokenValidationState,
               activeValidation.id == pendingValidation.id,
               activeValidation.completion == nil,
               !activeValidation.isProcessingNotification,
               activeValidation.scenario == .enrollment {
                deviceTokenValidationState = nil
            }
        }

        let scenario = validationNotification.scenario ?? .enrollment
        guard scenario == pendingValidation.scenario else {
            throw Failure.unexpectedNotification
        }

        if scenario == .tokenChange {
            guard let account = pendingValidation.account else {
                throw Failure.unexpectedNotification
            }
            try validationNotification.validateTokenChange(for: account, startEndpoint: pendingValidation.requestEndpoint)
        }

        guard !pendingValidation.isProcessingNotification else {
            return []
        }

        deviceTokenValidationState?.isProcessingNotification = true
        MSALNativeAuthLogger.log(
            level: .info, correlationId: OperationContext.correlationId,
            format: "MFA validation callback linked to operation %@",
            pendingValidation.initiatingCorrelationId?.uuidString ?? "unavailable"
        )
        defer {
            if deviceTokenValidationState?.id == pendingValidation.id {
                deviceTokenValidationState?.isProcessingNotification = false
            }
        }

        do {
            let validationResult: ValidationResult
            if scenario == .tokenChange,
               let account = pendingValidation.account,
               let counter = validationNotification.counter {
                try await sasClient.completeDeviceTokenChange(
                    account: account,
                    token: pendingValidation.token,
                    counter: counter,
                    endpoint: validationEndpoint
                )
                try persistConfirmedTokenChange(
                    account: account,
                    token: pendingValidation.token,
                    attemptId: pendingValidation.id
                )
                validationResult = .tokenUpdated
            } else {
                guard scenario == .enrollment, pendingValidation.account == nil else {
                    throw Failure.unexpectedNotification
                }

                let validationResponse = try await sasClient.validateDeviceToken(
                    guid: validationNotification.guid,
                    token: pendingValidation.token,
                    endpoint: validationEndpoint
                )
                validationResult = .enrollment(validationResponse, validationNotification)
            }

            guard deviceTokenValidationState?.id == pendingValidation.id else {
                throw Failure.unexpectedNotification
            }

            completeValidation(pendingValidation.id, result: .success(validationResult))
        } catch let error as Failure {
            completeValidation(pendingValidation.id, result: .failure(error))
            throw error
        } catch is CancellationError {
            completeValidation(pendingValidation.id, result: .failure(.validationInterrupted))
            throw CancellationError()
        } catch {
            let reason = (error as? MSALNativeAuthMFAError)?.reason ?? .internalFailure
            completeValidation(pendingValidation.id, result: .failure(reason))
            throw error
        }

        return []
    }

    /// Checks distinct discovery requests until the first positive result, then processes only that result.
    ///
    /// Matches discovery results to registration identity and rechecks availability across suspension points.
    /// - Returns: At most one session, or no session for recognized no-work/unsupported details.
    /// - Throws: Unavailable or mismatched registrations, invalid sessions, routing, network, storage, or cancellation errors.
    // swiftlint:disable:next function_body_length
    private func fetchPendingSessions() async throws -> [MSALNativeAuthMFAAuthSession] {
        defer { pruneExpiredSessionContexts() }
        let storedState = try loadState()
        let activeAccounts = storedState.accounts.filter { !remotelyDeletedRegistrationIds.contains($0.phoneAppDetailId) }
        let requestedGenerations = registrationGenerations
        var checkedQueries: [(account: MSALNativeAuthMFAAccountRecord, endpoint: URL)] = []

        for account in activeAccounts {
            try Task.checkCancellation()
            try ensureRegistrationAvailable(account.phoneAppDetailId)
            let registrationGeneration = requestedGenerations[account.phoneAppDetailId]
            guard registrationGeneration == registrationGenerations[account.phoneAppDetailId] else {
                throw Failure.unknownAccount
            }
            let requestEndpoint = try await sasClient.resolveEndpoint(for: account)
            guard registrationGeneration == registrationGenerations[account.phoneAppDetailId] else {
                throw Failure.unknownAccount
            }
            try ensureRegistrationAvailable(account.phoneAppDetailId)
            let queryAccount = account.pendingQueryAccount(activatedToken: storedState.activatedToken)
            if checkedQueries.contains(where: {
                $0.endpoint == requestEndpoint && queryAccount.hasSamePendingQueryInputs(as: $0.account)
            }) {
                continue
            }
            checkedQueries.append((queryAccount, requestEndpoint))

            let pendingAuthentication = try await sasClient.checkForAuthentication(
                account: queryAccount,
                previousToken: storedState.previousToken,
                endpoint: requestEndpoint
            )
            guard registrationGeneration == registrationGenerations[account.phoneAppDetailId] else {
                throw Failure.unknownAccount
            }
            try ensureRegistrationAvailable(account.phoneAppDetailId)

            guard let pendingAuthentication else {
                continue
            }

            let matchingAccounts = try loadState().accounts.filter { $0.phoneAppDetailId == pendingAuthentication.registrationId }
            guard matchingAccounts.count == 1,
                  let matchingAccount = matchingAccounts.first,
                  activeAccounts.contains(where: { $0.phoneAppDetailId == matchingAccount.phoneAppDetailId }),
                  requestedGenerations[matchingAccount.phoneAppDetailId] == registrationGenerations[matchingAccount.phoneAppDetailId],
                  matchingAccount.username.caseInsensitiveCompare(pendingAuthentication.username) == .orderedSame,
                  matchingAccount.groupKey == pendingAuthentication.groupKey else {
                throw Failure.unknownAccount
            }

            let session: MSALNativeAuthMFAAuthSession
            do {
                session = try await fetchAuthSession(
                    guid: pendingAuthentication.guid,
                    endpoint: pendingAuthentication.endpoint,
                    account: matchingAccount,
                    counter: pendingAuthentication.counter
                ).session
            } catch {
                guard let failure = error as? Failure, failure == .unsupportedPolicy || failure == .expiredAuthenticationChallenge else {
                    throw error
                }
                MSALNativeAuthLogger.log(level: .info, context: nil, format: "MFA polling found no supported active session")
                return []
            }
            return [session]
        }

        return []
    }

    /// Submits approval or denial for a session issued by this manager, validating number matching when required.
    ///
    /// Reserves the live session before submission and remembers acknowledged decisions only in the bounded memory cache.
    /// Reservations survive context invalidation. Only the original context can be retired by its response.
    /// A service-reported completion retires that context; uncertain failures leave explicit retries server-validated.
    /// - Parameters:
    ///   - session: The exact session instance previously returned by this manager.
    ///   - action: Approval with an optional matching number, or denial.
    ///   - appLock: Local approval policy and host verifier for this response.
    /// - Returns: The confirmed approval or denial, including denial for an incorrect matching number.
    /// - Throws: Invalid/completed session, unavailable registration, unsupported policy, invalid number, or operation errors.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func submitDecision(
        _ session: MSALNativeAuthMFAAuthSession,
        action: MSALNativeAuthMFAAction,
        appLock: MSALNativeAuthMFAAppLockConfiguration
    ) async throws -> MSALNativeAuthMFADecision {
        defer { pruneExpiredSessionContexts() }
        _ = try loadState()
        guard let sessionId = UUID(uuidString: session.guid) else {
            throw Failure.invalidSession
        }
        if recentAuthSessions.contains(where: {
            $0.id == sessionId && $0.state == .complete && $0.completedSession?.session === session
        }) {
            throw Failure.completedSession
        }

        if expiredSessions[ObjectIdentifier(session)]?.session === session {
            throw Failure.completedSession
        }
        guard let context = sessionContexts[sessionId], context.session === session else {
            throw Failure.invalidSession
        }

        guard decisionReservations[sessionId] == nil else {
            throw Failure.completedSession
        }
        try validateSessionContext(context)

        let shouldApprove: Bool
        let number: String
        switch action {
        case .approve(let matchingNumber):
            shouldApprove = true
            number = matchingNumber ?? ""
        case .deny:
            shouldApprove = false
            number = ""
        }

        if shouldApprove {
            guard context.challenge.policySupported else {
                throw Failure.unsupportedPolicy
            }

            if context.challenge.requiresNumberMatching {
                guard MSALNativeAuthMFANotification.isEntropyNumber(number) else {
                    throw Failure.invalidNumber
                }
            }
        }

        try Task.checkCancellation()
        decisionReservations[sessionId] = context
        defer {
            if decisionReservations[sessionId]?.session === session {
                decisionReservations.removeValue(forKey: sessionId)
            }
        }

        var evidence = MSALNativeAuthMFAAppLockEvidence.notUsed
        if shouldApprove && (session.requiresAppLock || appLock.requiresAppLock) {
            guard sasClient.appLockEnabled else { throw Failure.unsupportedPolicy }
            guard let verifier = appLock.verifier else { throw Failure.appLockVerificationRequired }
            do {
                try await verifier.verifyAppLock(for: session)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw Failure.appLockVerificationFailed
            }

            try Task.checkCancellation()
            guard sessionContexts[sessionId]?.session === session,
                  decisionReservations[sessionId]?.session === session else {
                throw Failure.invalidSession
            }
            try validateSessionContext(context)
            evidence = .verified(guid: session.guid, registrationId: session.registrationId)
        }

        let decision: MSALNativeAuthMFADecision
        do {
            if shouldApprove && context.challenge.requiresNumberMatching {
                decision = try await sasClient.submitNumberMatchingResponse(
                    challenge: context.challenge,
                    token: context.token,
                    account: context.account,
                    number: number,
                    endpoint: context.endpoint,
                    appLockEvidence: evidence
                )
            } else {
                try await sasClient.authenticationResult(
                    challenge: context.challenge,
                    token: context.token,
                    account: context.account,
                    approved: shouldApprove,
                    endpoint: context.endpoint,
                    appLockEvidence: evidence
                )
                decision = shouldApprove ? .approved : .denied
            }
        } catch Failure.completedSession {
            retireSession(session)
            throw Failure.completedSession
        }

        retireSession(session)
        return decision
    }

    private func retireSession(_ session: MSALNativeAuthMFAAuthSession) {
        guard let sessionId = UUID(uuidString: session.guid), sessionContexts[sessionId]?.session === session else { return }
        if let index = recentAuthSessions.firstIndex(where: { $0.id == sessionId }) {
            recentAuthSessions[index].state = .complete
            recentAuthSessions[index].completedSession = WeakSession(session)
        }
        sessionContexts.removeValue(forKey: sessionId)
    }

    // MARK: - State and validation

    private func currentDeviceToken(in state: MSALNativeAuthMFAStoredState) -> String? {
        if currentToken == nil {
            currentToken = state.activatedToken
        }
        return currentToken
    }

    private func isCompletedAuthSession(_ guid: UUID) -> Bool {
        recentAuthSessions.contains { $0.id == guid && $0.state == .complete }
    }

    /// Refreshes incomplete entries on delivery, but never refreshes completed entries or persists decision history.
    private func rememberAuthSession(_ guid: UUID, registrationId: String) {
        guard !isCompletedAuthSession(guid) else {
            return
        }
        recentAuthSessions.removeAll { $0.id == guid }
        if recentAuthSessions.count == Self.recentAuthSessionCapacity {
            recentAuthSessions.removeFirst()
        }
        recentAuthSessions.append(RecentAuthSession(
            id: guid, registrationId: registrationId, state: .inProgress, completedSession: nil
        ))
    }

    /// Returns cached state or loads it from storage, checking task cancellation before either path.
    /// - Throws: Cancellation or a storage-loading failure.
    private func loadState() throws -> MSALNativeAuthMFAStoredState {
        try Task.checkCancellation()
        if let cachedState {
            return cachedState
        }

        let storedState = try storage.load()
        cachedState = storedState
        return storedState
    }

    /// Persists a complete state snapshot and replaces the in-memory cache only after the save succeeds.
    /// - Throws: The storage write error; the cached state is unchanged on failure.
    private func saveState(_ newState: MSALNativeAuthMFAStoredState) throws {
        try storage.save(newState)
        cachedState = newState
    }

    /// Retains validated metadata in memory even when the reference's best-effort persistence fails.
    private func saveMetadataBestEffort(_ newState: MSALNativeAuthMFAStoredState) {
        do {
            try saveState(newState)
        } catch {
            cachedState = newState
            MSALNativeAuthLogger.log(level: .warning, context: nil, format: "MFA metadata persistence failed")
        }
    }

    /// Invalidates sessions/routing, removes the account and clears global tokens after the last removal.
    /// Like Authenticator's host adapter (not its default store), this retains the current in-memory observation.
    /// Deliberately bypasses cancellation checks so confirmed remote deletion can be reconciled locally.
    /// - Throws: Storage errors; sessions and routing cache remain invalidated if persistence fails.
    private func removeDeletedRegistrationLocally(_ account: MSALNativeAuthMFAAccountRecord) throws {
        sessionContexts = sessionContexts.filter { $0.value.account.phoneAppDetailId != account.phoneAppDetailId }
        sasClient.invalidateEndpoints(for: account)

        var updatedState = try (cachedState ?? storage.load())
        updatedState.accounts.removeAll { $0.phoneAppDetailId == account.phoneAppDetailId }
        if updatedState.accounts.isEmpty {
            updatedState.activatedToken = nil
            updatedState.previousToken = nil
        }
        try saveState(updatedState)
    }

    /// Rejects an identifier whose remote deletion is confirmed or whose deletion request is being submitted.
    /// This checks deletion guards only; it does not establish that the registration exists in storage.
    /// - Throws: `unknownAccount` for confirmed deletion or `operationInProgress` for an in-flight deletion.
    private func ensureRegistrationAvailable(_ registrationId: String) throws {
        guard !remotelyDeletedRegistrationIds.contains(registrationId) else {
            throw Failure.unknownAccount
        }

        guard !isSubmittingDeletion || registrationIdBeingDeleted != registrationId else {
            throw Failure.operationInProgress
        }
    }

    /// Reconciles a confirmed token only for the matching live attempt, retaining it in memory on save failure.
    /// Global history advances at the enclosing workflow boundary, not once per account.
    /// - Throws: `outcomeUnknown` for a missing/mismatched live attempt or registration, or a storage read error.
    private func persistConfirmedTokenChange(
        account: MSALNativeAuthMFAAccountRecord,
        token: String,
        attemptId: UUID
    ) throws {
        // A confirmed server update must survive cancellation of the initiating task.
        var updatedState = try (cachedState ?? storage.load())
        guard let attempt = deviceTokenValidationState,
              attempt.id == attemptId,
              attempt.token == token,
              attempt.account == account,
              let accountIndex = updatedState.accounts.firstIndex(where: {
                  $0.phoneAppDetailId == account.phoneAppDetailId &&
                  $0.tenantId == account.tenantId && $0.objectId == account.objectId && $0.secret == account.secret
              }) else {
            throw Failure.outcomeUnknown
        }

        updatedState.accounts[accountIndex].activatedToken = token
        do {
            try saveState(updatedState)
        } catch {
            cachedState = updatedState
            MSALNativeAuthLogger.log(level: .warning, context: nil, format: "MFA confirmed account token persistence failed")
        }
    }

    /// Suspends until validation completes or the caller cancels. Enrollment gets a one-second post-activation grace.
    /// - Parameter attemptId: The enrollment or token-change attempt being awaited.
    /// - Returns: The successful validation result recorded by notification handling.
    /// - Throws: Cancellation, missing/replaced validation state, the recorded failure, or an enrollment `validationTimedOut`.
    // swiftlint:disable:next function_body_length
    private func waitForValidation(_ attemptId: UUID) async throws -> ValidationResult {
        let waiterId = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            var timeoutTask: Task<Void, Never>?
            defer {
                timeoutTask?.cancel()
            }

            let result: ValidationResult = try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                guard let validationState = deviceTokenValidationState, validationState.id == attemptId else {
                    continuation.resume(throwing: Failure.unexpectedNotification)
                    return
                }

                switch validationState.completion {
                case .pending?:
                    deviceTokenValidationState?.completion = .waiting(id: waiterId, continuation: continuation)
                    if validationState.scenario == .enrollment {
                        timeoutTask = Task {
                            do {
                                try await waitForEnrollmentValidationGracePeriod()
                                stopWaitingForValidation(attemptId, waiterId: waiterId, error: Failure.validationTimedOut)
                            } catch is CancellationError {
                                // The operation settled before its deadline.
                            } catch {
                                stopWaitingForValidation(attemptId, waiterId: waiterId, error: error)
                            }
                        }
                    }
                    onValidationWaitStarted?()
                case .completed(let result)?:
                    continuation.resume(with: result.mapError { $0 as Error })
                case .waiting?, nil:
                    continuation.resume(throwing: Failure.unexpectedNotification)
                }
            }

            try Task.checkCancellation()
            return result
        } onCancel: {
            Task {
                await self.stopWaitingForValidation(attemptId, waiterId: waiterId, error: CancellationError())
            }
        }
    }

    /// Records an early result or resumes the waiter exactly once, after any required token-change persistence.
    private func completeValidation(_ attemptId: UUID, result: Result<ValidationResult, Failure>) {
        guard let validationState = deviceTokenValidationState, validationState.id == attemptId else {
            return
        }

        switch validationState.completion {
        case .pending?:
            deviceTokenValidationState?.completion = .completed(result)
        case .waiting(_, let continuation)?:
            deviceTokenValidationState?.completion = .completed(result)
            continuation.resume(with: result.mapError { $0 as Error })
        case nil:
            deviceTokenValidationState = nil
        case .completed?:
            break
        }
    }

    /// Detaches only this caller, preserving validation state so a delayed push can still finish the update.
    private func stopWaitingForValidation(_ attemptId: UUID, waiterId: UUID, error: Error) {
        guard let validationState = deviceTokenValidationState,
              validationState.id == attemptId,
              case .waiting(let currentWaiterId, let continuation)? = validationState.completion,
              currentWaiterId == waiterId else {
            return
        }

        deviceTokenValidationState?.completion = nil
        continuation.resume(throwing: error)
    }

    /// Reuses an active session, projects a complete enhanced push, or fetches challenge details from SAS.
    ///
    /// Newly fetched challenges update persisted account routing metadata. Registration-generation and recent-completion checks
    /// prevent responses from reviving deleted/replaced registrations or recently completed sessions still in the cache.
    /// - Parameters:
    ///   - guid: Expected challenge identifier; may be empty when the SAS flow supplies an account instead.
    ///   - endpoint: SAS endpoint used to retrieve the challenge.
    ///   - account: Optional expected registration, also checked when reusing a cached session.
    ///   - counter: Optional SAS counter accompanying challenge discovery.
    ///   - fields: Enhanced push fields to project; absent or incomplete data uses SAS retrieval.
    /// - Returns: The bound session and whether this call issued it rather than finding an active session.
    /// - Throws: Invalid/completed challenge, mismatched/unavailable account, missing token, unsupported policy, or operation errors.
    private func fetchAuthSession(
        guid: String,
        endpoint: URL,
        account: MSALNativeAuthMFAAccountRecord?,
        counter: UInt64?,
        fields: [String: String] = [:]
    ) async throws -> (session: MSALNativeAuthMFAAuthSession, isNew: Bool) {
        guard !guid.isEmpty || account != nil else {
            throw Failure.invalidSession
        }

        let storedState = try loadState()
        if let account {
            try ensureRegistrationAvailable(account.phoneAppDetailId)
        }

        let requestedSessionId = UUID(uuidString: guid)
        if let requestedSessionId,
           let session = try reuseCachedAuthSession(sessionId: requestedSessionId, account: account) {
            return (session, false)
        }

        guard let deviceToken = currentDeviceToken(in: storedState) else {
            throw Failure.missingPushRegistration
        }

        let requestedGenerations = registrationGenerations
        let challenge = try await sasClient.resolveAuthenticationChallenge(
            guid: guid, token: deviceToken, account: account, counter: counter, endpoint: endpoint,
            pushFields: fields, accounts: storedState.accounts
        )
        guard let sessionId = UUID(uuidString: challenge.guid), guid.isEmpty || requestedSessionId == sessionId else {
            throw Failure.invalidResponse
        }

        // Deletion, reenrollment or another fetch can finish while authentication is in flight.
        let registrationId = challenge.registrationId
        guard requestedGenerations[registrationId] == registrationGenerations[registrationId] else {
            throw Failure.unknownAccount
        }
        try validateExpiration(challenge)

        if let session = try reuseCachedAuthSession(sessionId: sessionId, account: account, challenge: challenge) {
            return (session, false)
        }
        let session = try issueAuthSession(
            challenge: challenge, sessionId: sessionId, endpoint: endpoint, account: account, deviceToken: deviceToken
        )
        return (session, true)
    }

    private func reuseCachedAuthSession(
        sessionId: UUID,
        account: MSALNativeAuthMFAAccountRecord?,
        challenge: MSALNativeAuthSASAuthenticationResult? = nil
    ) throws -> MSALNativeAuthMFAAuthSession? {
        guard !isCompletedAuthSession(sessionId) else {
            throw Failure.completedSession
        }
        guard let existingContext = sessionContexts[sessionId] else { return nil }
        try validateSessionContext(existingContext)
        guard decisionReservations[sessionId]?.session !== existingContext.session else {
            throw Failure.completedSession
        }

        guard account == nil || account?.phoneAppDetailId == existingContext.account.phoneAppDetailId else {
            throw Failure.unknownAccount
        }
        if let challenge {
            // We assume SAS keeps App Lock consistent for a GUID, so the issued session retains its original requirement.
            guard challenge.registrationId == existingContext.challenge.registrationId,
                  challenge.tenantId == existingContext.challenge.tenantId,
                  challenge.objectId == existingContext.challenge.objectId,
                  challenge.requiresNumberMatching == existingContext.challenge.requiresNumberMatching,
                  challenge.policySupported else {
                throw Failure.invalidResponse
            }
        }

        rememberAuthSession(sessionId, registrationId: existingContext.account.phoneAppDetailId)
        return existingContext.session
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func issueAuthSession(
        challenge: MSALNativeAuthSASAuthenticationResult,
        sessionId: UUID,
        endpoint: URL,
        account: MSALNativeAuthMFAAccountRecord?,
        deviceToken: String
    ) throws -> MSALNativeAuthMFAAuthSession {
        // Reconcile accepted, validated details even if the caller cancelled after delivery.
        var updatedState = try (cachedState ?? storage.load())

        let registrationId = challenge.registrationId
        let tenantId = challenge.tenantId
        let objectId = challenge.objectId
        guard var matchingAccount = updatedState.accounts.first(where: { storedAccount in
            storedAccount.phoneAppDetailId == registrationId && storedAccount.tenantId == tenantId && storedAccount.objectId == objectId
        }) else {
            throw Failure.unknownAccount
        }

        guard account == nil || account?.phoneAppDetailId == matchingAccount.phoneAppDetailId else {
            throw Failure.unknownAccount
        }
        try ensureRegistrationAvailable(matchingAccount.phoneAppDetailId)

        let originalAccount = matchingAccount
        if let name = challenge.accountName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            matchingAccount.name = name
        }
        if !challenge.replicationScope.isEmpty {
            matchingAccount.replicationScope = challenge.replicationScope
        }
        if !challenge.routingHint.isEmpty {
            matchingAccount.routingHint = challenge.routingHint
        }
        if !challenge.countryCode.isEmpty {
            matchingAccount.countryCode = challenge.countryCode
        }
        matchingAccount.endpoint = endpoint
        if !challenge.dosPreventer.isEmpty {
            matchingAccount.dosPreventer = challenge.dosPreventer
        }
        guard challenge.policySupported, sasClient.appLockEnabled || !challenge.requiresAppLock else {
            throw Failure.unsupportedPolicy
        }

        let session = MSALNativeAuthMFAAuthSession(
            guid: challenge.guid,
            registrationId: matchingAccount.phoneAppDetailId,
            accountName: matchingAccount.name,
            username: matchingAccount.username,
            requiresNumberMatching: challenge.requiresNumberMatching,
            requiresAppLock: challenge.requiresAppLock
        )
        guard let accountIndex = updatedState.accounts.firstIndex(where: { $0.phoneAppDetailId == matchingAccount.phoneAppDetailId }) else {
            throw Failure.unknownAccount
        }

        updatedState.accounts[accountIndex] = matchingAccount
        // Authenticator saves nonempty DOS separately even when account metadata is unchanged.
        // Our snapshot store combines those writes without making session availability depend on them.
        if originalAccount != matchingAccount || !challenge.dosPreventer.isEmpty {
            saveMetadataBestEffort(updatedState)
        }

        sessionContexts[sessionId] = SessionContext(
            session: session,
            account: matchingAccount,
            endpoint: endpoint,
            token: deviceToken,
            challenge: challenge,
            registrationGeneration: registrationGenerations[registrationId]
        )
        rememberAuthSession(sessionId, registrationId: matchingAccount.phoneAppDetailId)
        return session
    }

    private func pruneExpiredSessionContexts() {
        let currentDate = now()
        expiredSessions = expiredSessions.filter { $0.value.session != nil }
        sessionContexts = sessionContexts.filter {
            if decisionReservations[$0.key]?.session === $0.value.session { return true }
            guard let expiresAt = $0.value.challenge.expiresAt else { return true }
            guard currentDate >= expiresAt else { return true }
            let session = $0.value.session
            expiredSessions[ObjectIdentifier(session)] = WeakSession(session)
            return false
        }
    }

    private func validateExpiration(_ challenge: MSALNativeAuthSASAuthenticationResult) throws {
        if let expiresAt = challenge.expiresAt, now() >= expiresAt {
            throw Failure.completedSession
        }
    }

    private func validateSessionContext(_ context: SessionContext) throws {
        try ensureRegistrationAvailable(context.account.phoneAppDetailId)
        guard context.registrationGeneration == registrationGenerations[context.account.phoneAppDetailId] else {
            throw Failure.unknownAccount
        }
        try validateExpiration(context.challenge)
    }
}
