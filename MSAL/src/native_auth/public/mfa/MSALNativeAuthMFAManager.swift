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
/// Experimental MFA manager foundation with local registration reads.
///
/// `registeredAuthMethods` projects and caches the injected storage snapshot, ignoring legacy enrollment checkpoints.
/// Use `shared` instead of public construction. Its concrete storage and SAS dependencies remain fail-closed placeholders.
/// All other operations still throw `MSALNativeAuthMFAError` with `isGeneralError == true`
/// and "MFA API is not implemented." Their documentation describes intended contracts, not implemented behavior.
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
        /// Enrollment push validation succeeded and returned metadata plus its SAS endpoint.
        /// The waiting enrollment operation must still reconcile this metadata and confirm activation.
        case enrollment(MSALNativeAuthSASValidationResult, URL)

        /// SAS confirmed the APNs token change and the manager saved the updated account token locally.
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

    /// Coordinates one enrollment or token-change attempt with its asynchronous validation push.
    /// Lives in memory; only token-change attempt markers are stored separately.
    private struct DeviceTokenValidationState {
        /// Identifies the live operation and, for token changes, its persisted attempt marker.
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

        /// Set before sending a decision; blocks concurrent reuse even if the recent-session cache evicts this ID.
        var isSubmittingDecision = false
    }

    private enum AuthSessionState {
        case inProgress
        case complete
    }

    /// Owns SAS protocol operations. Nonisolated access allows push parsing on the caller's actor
    /// before the non-Sendable payload is replaced with a normalized notification.
    private nonisolated let sasClient: any MSALNativeAuthSASClient

    /// Persists registrations, APNs tokens, and pending token-change attempts, never decision history.
    private let storage: any MSALNativeAuthMFAStoring

    /// Supplies device metadata for activation. A missing or blank value prevents a new activation request.
    private let deviceNameProvider: @Sendable () -> String?

    /// Internal rollout gate; disabling the fast path retains SAS details retrieval.
    private let enhancedPushEnabled: Bool
    private let pendingNotificationParityEnabled: Bool

    private let now: @Sendable () -> Date

    /// One-second grace for validation already accepted before activation returned, not a window for new pushes.
    private let waitForEnrollmentValidationGracePeriod: @Sendable () async throws -> Void

    /// Observes waiter installation so callback and cancellation tests do not depend on timer scheduling.
    private let onValidationWaitStarted: (@Sendable () -> Void)?

    /// Creates an account-specific Graph deletion request and its token requirements before invoking the host provider.
    private let graphRequestFactory: @Sendable (MSALNativeAuthMFAAccountRecord) throws -> MSALNativeAuthMFAGraphDeletionRequest

    /// Latest loaded or successfully saved snapshot; nil until storage is first read or written successfully.
    private var cachedState: MSALNativeAuthMFAStoredState?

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

    /// Active sessions keyed by challenge GUID. Reuses issued objects and tracks in-flight decisions.
    private var sessionContexts: [String: SessionContext] = [:]

    /// Authenticator-style five-entry memory cache. Completion does not refresh order or reinsert evicted entries.
    /// This is not durable replay protection; SAS owns terminal challenge validation.
    private var recentAuthSessions: [(id: String, state: AuthSessionState)] = []

    /// Use one shared manager for the hosting app's enrollment, APNs callbacks and session operations.
    /// This coordinates this process only, not other apps or extensions accessing the same storage.
    public static let shared = MSALNativeAuthMFAManager()

    /// Enrollment derives device metadata internally; no device name is supplied by the host.
    private init() {
        sasClient = MSALNativeAuthSASLegacyClient()
        storage = MSALNativeAuthMFAKeychain()
        deviceNameProvider = { MSIDDeviceId.deviceHardwareType() }
        enhancedPushEnabled = true
        pendingNotificationParityEnabled = true
        now = { Date() }
        waitForEnrollmentValidationGracePeriod = { try await Task.sleep(for: .seconds(1)) }
        onValidationWaitStarted = nil
        graphRequestFactory = { try MSALNativeAuthMFAGraphDeletionRequest(account: $0) }
    }

    internal init(
        sasClient: any MSALNativeAuthSASClient,
        storage: any MSALNativeAuthMFAStoring,
        deviceNameProvider: (@Sendable () -> String?)? = nil,
        waitForEnrollmentValidationGracePeriod: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(1))
        },
        onValidationWaitStarted: (@Sendable () -> Void)? = nil,
        graphRequestFactory: @escaping @Sendable (MSALNativeAuthMFAAccountRecord) throws -> MSALNativeAuthMFAGraphDeletionRequest = {
            try MSALNativeAuthMFAGraphDeletionRequest(account: $0)
        },
        enhancedPushEnabled: Bool = true,
        pendingNotificationParityEnabled: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.sasClient = sasClient
        self.storage = storage
        self.deviceNameProvider = deviceNameProvider ?? { MSIDDeviceId.deviceHardwareType() }
        self.waitForEnrollmentValidationGracePeriod = waitForEnrollmentValidationGracePeriod
        self.onValidationWaitStarted = onValidationWaitStarted
        self.graphRequestFactory = graphRequestFactory
        self.enhancedPushEnabled = enhancedPushEnabled
        self.pendingNotificationParityEnabled = pendingNotificationParityEnabled
        self.now = now
    }

    /// Supplies the latest APNs token and updates the push destination of existing MFA registrations.
    /// Call for every successful APNs registration callback, including when no accounts have been added yet.
    /// Supply raw token bytes and the environment matching the hosting app's signed entitlement.
    /// This does not request notification permission or register a new account.
    /// Persists the latest token; with no accounts needing an update, returns without a service call.
    /// Updates existing registrations sequentially using V2 validation without reenrolling accounts.
    /// Forward validation pushes through `handlePushNotification`, including while this operation is pending.
    /// Success requires validation and local persistence for every account needing an update.
    /// Failure or cancellation stops remaining work without rolling back completed accounts; the token may already be stored.
    /// After a process restart, supply the latest APNs token again to start fresh updates for unconfirmed registrations.
    /// A fresh update replaces the persisted attempt marker; it does not resume the previous validation callback.
    /// The marker binds local completion to the current attempt rather than blocking retries across process restarts.
    /// Confirmed completion is persisted by the validation callback even if the initiating task was cancelled.
    /// Keep forwarding validation pushes after cancellation or timeout: this manager retains an unsettled
    /// token-change state until its callback settles. Unrelated validation pushes do not fail that attempt.
    /// A locally older token does not prove that the server update failed. SAS must support repeated start requests
    /// and validate completion against the supplied token and server counter; a fresh attempt does not guarantee recovery.
    /// Do not log the token.
    public func updatePushRegistration(
        deviceToken: Data,
        apnsEnvironment: MSALNativeAuthMFAAPNsEnvironment
    ) async throws {
        throw MSALNativeAuthMFAError(
            type: .generalError, errorDescription: "MFA API is not implemented.", correlationId: UUID()
        )
    }

    /// Registers an account using decoded QR text or a manually entered activation code and URL.
    /// Throws if registration cannot be completed. QR payloads, secret keys, and device tokens are not included in the result.
    /// Both input forms require a persisted APNs token; its absence produces `isPushTokenMissing`.
    /// Await `updatePushRegistration` with the latest token before starting enrollment.
    /// Validates and normalizes activation input, rejecting unsupported or unsafe input.
    /// Forward validation pushes through `handlePushNotification`, even while activation is in flight.
    /// This legacy POC persists pending enrollment context while activation and push validation complete.
    /// Validates the expected account, then confirms with the service before saving the registration locally.
    /// Returns only after confirmation and local persistence succeed.
    /// A lost confirmation response or local save failure throws without returning a registration;
    /// the service may already have activated the method. Cancellation does not undo service calls.
    /// No automatic retry, status reconciliation or compensating deletion is provided.
    /// Retrying the same activation input can resume a saved activation/validation; an unresolved activation or
    /// confirmation outcome blocks replay. A fresh activation input is not recovery of the previous attempt.
    /// A different activation input cannot replace a pending enrollment.
    public func registerAuthMethod(
        registrationParameters: MSALNativeAuthMFARegistrationParameters
    ) async throws -> MSALNativeAuthMFARegistrationResult {
        throw MSALNativeAuthMFAError(
            type: .generalError, errorDescription: "MFA API is not implemented.", correlationId: UUID()
        )
    }

    /// Retrieves pending sign-in requests. An empty array means there are no pending requests.
    /// Returns sessions deduplicated by GUID. No accounts means no service calls.
    /// Throws if any account check or fetch fails, rather than returning partial results.
    /// The host owns presentation and passes the original returned session to `respond`.
    /// Every returned session supports both approval and denial. Unsupported policy throws rather than returning
    /// a deny-only session or partial results. The manager still validates each submitted action.
    public func pullPendingNotifications() async throws -> [MSALNativeAuthMFAAuthSession] {
        throw MSALNativeAuthMFAError(
            type: .generalError, errorDescription: "MFA API is not implemented.", correlationId: UUID()
        )
    }

    /// Submits an explicit approval or denial for the original session object returned by this manager.
    /// Rejects already-submitted or completed sessions; neither `guid` nor `registrationId` can reconstruct a session.
    /// For number matching, pass `.approve(number:)` with a number in the format required by the service contract.
    /// Missing, empty or malformed required input fails before submission; it never falls back to ordinary approval.
    /// Pass `.approve(number: nil)` only when authoritative policy and backend support permit ordinary approval.
    /// Legacy SAS ordinary approval is used only for a validated session that does not require number matching.
    /// Pass `.deny` without a number. Every returned session supports both actions, subject to service and session validation.
    /// Unsupported policy detected on revalidation fails before submission rather than permitting a deny-only fallback.
    /// Returns `.approved` or `.denied` only after acknowledgment of that action, not sign-in completion or token issuance.
    /// Wrong numbers, service rejection, transport failure and cancellation throw, never return `.denied` as a fallback.
    /// Persists replay protection before submission. Subsequent failure or cancellation does not permit automatic retry,
    /// switching actions or changing approval mode. Server wrong-number continuation is not assumed.
    /// The expected number is never exposed. Do not log the entered number.
    public func respond(
        authSession: MSALNativeAuthMFAAuthSession,
        action: MSALNativeAuthMFAAction
    ) async throws -> MSALNativeAuthMFADecision {
        throw MSALNativeAuthMFAError(
            type: .generalError, errorDescription: "MFA API is not implemented.", correlationId: UUID()
        )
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
    /// A transport failure or cancellation can leave the remote outcome unknown; a caller-initiated retry reconciles a 404.
    /// After confirmed remote success, sessions stay invalidated even if cancellation or local persistence failure occurs.
    /// Retrying on the same manager finishes pending local cleanup without another token or Graph request.
    /// Retrieval and decisions remain available while token acquisition is pending. A target decision still submitting
    /// prevents Graph deletion; once DELETE is submitted, decisions for that registration are blocked until deletion finishes.
    /// Conflicting enrollment, token reconciliation or deletion is rejected without automatic retry.
    /// Only the selected method is removed; other registrations, APNs state, replay records and the host OAuth cache remain.
    /// Token acquisition may present UI; the provider must marshal UI work to the main actor. Never log token requests/results.
    public func deleteAuthMethod(
        registrationId: String,
        tokenProvider: any MSALTokenProvider
    ) async throws {
        throw MSALNativeAuthMFAError(
            type: .generalError, errorDescription: "MFA API is not implemented.", correlationId: UUID()
        )
    }

    /// Processes Apple's notification `userInfo` unchanged, with no host-side filtering or dictionary conversion.
    /// Pass `notification.request.content.userInfo`, `response.notification.request.content.userInfo`,
    /// or the remote-notification callback's `userInfo`. Never log the payload.
    /// Extracts and validates supported MFA fields and ignores unrelated fields, including nested `aps` content.
    /// Arbitrary values are never stringified. Malformed recognized MFA payloads or mismatched context throw.
    /// Leave `isolation` at its default to process the raw payload on the caller's actor.
    /// Authentication notifications retrieve validated sessions associated with stored registrations.
    /// Successful enrollment/token-update validation returns no sessions and lets the pending initiating operation continue.
    /// Missing or unrelated notification types return no sessions without an MFA service call, unless
    /// input, storage or cancellation checks fail first. Every returned session supports both approval and denial.
    /// Unsupported policy throws rather than returning a deny-only session; further validation can still reject either action.
    ///
    /// The host owns presentation options, completion handlers, background-execution requests and expiration handling.
    /// Calling or awaiting this API does not keep the app running or extend iOS background execution time.
    /// Meet system callback deadlines without waiting for user interaction. Cancellation/interruption does not imply
    /// rollback or safe replay. `actionIdentifier` belongs to `UNNotificationResponse`, not `userInfo`.
    /// The host interprets explicit user actions and calls `respond` with the returned session when permitted.
    /// Delivery or a notification tap alone is not approval; this handler neither presents UI nor submits a decision.
    public func handlePushNotification(
        payload: [AnyHashable: Any],
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> [MSALNativeAuthMFAAuthSession] {
        throw MSALNativeAuthMFAError(
            type: .generalError, errorDescription: "MFA API is not implemented.", correlationId: UUID()
        )
    }

    // MARK: - Private

    private func withErrorMapping<Value: Sendable>(
        _ operation: @Sendable (isolated MSALNativeAuthMFAManager) async throws -> Value
    ) async throws -> Value {
        let correlationId = UUID()

        return try await OperationContext.$correlationId.withValue(correlationId) {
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

    /// Returns cached state or loads it from storage, checking task cancellation before either path.
    /// - Throws: Cancellation or a storage-loading failure.
    private func loadState() throws -> MSALNativeAuthMFAStoredState {
        try Task.checkCancellation()
        if let cachedState {
            return cachedState
        }

        var storedState = try storage.load()
        storedState.pendingEnrollment = nil
        cachedState = storedState
        return storedState
    }

    /// Persists a complete state snapshot and replaces the in-memory cache only after the save succeeds.
    /// - Throws: The storage write error; the cached state is unchanged on failure.
    private func saveState(_ newState: MSALNativeAuthMFAStoredState) throws {
        var persistedState = newState
        // Retire legacy enrollment checkpoints on the next write without resuming their server operations.
        persistedState.pendingEnrollment = nil
        try storage.save(persistedState)
        cachedState = persistedState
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
}
