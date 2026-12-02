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
/// Owns registration state, pending validation, authentication sessions, replay protection, and endpoint caching.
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
    private typealias Failure = MSALNativeAuthMFAError.Reason

    private enum ValidationResult {
        case enrollment(MSALNativeAuthSASValidationResult, URL)
        case tokenUpdated
    }

    private struct ValidationContext {
        let id: UUID
        let token: String
        let scenario: MSALNativeAuthSASValidationScenario
        let account: MSALNativeAuthMFAAccountRecord?
        var hasWaiter = false
        var isProcessingNotification = false
        var result: Result<ValidationResult, Failure>?
    }

    private struct SessionContext {
        let session: MSALNativeAuthMFAAuthSession
        let account: MSALNativeAuthMFAAccountRecord
        let endpoint: URL
        let token: String
        let challenge: MSALNativeAuthSASAuthenticationResult
        var isSubmittingDecision = false
    }

    private nonisolated let sasClient: any MSALNativeAuthSASClient
    private let storage: any MSALNativeAuthMFAStoring
    private let deviceNameProvider: @Sendable () -> String?
    private let graphRequestFactory: @Sendable (MSALNativeAuthMFAAccountRecord) throws -> MSALNativeAuthMFAGraphDeletionRequest
    private var cachedState: MSALNativeAuthMFAStoredState?
    private var validationContext: ValidationContext?
    private var isUpdatingDeviceToken = false
    private var registrationIdBeingDeleted: String?
    private var isDeletionSubmitted = false
    private var remotelyDeletedRegistrationIds: Set<String> = []
    private var registrationGenerations: [String: UUID] = [:]
    private var sessionContexts: [String: SessionContext] = [:]
    private var endpointMapsByURL: [String: MSALNativeAuthSASEndpoints] = [:]

    /// Use one shared manager for the hosting app's enrollment, APNs callbacks and session operations.
    /// Enrollment derives device metadata internally; no device name is supplied by the host.
    public init() {
        sasClient = MSALNativeAuthSASLegacyClient()
        storage = MSALNativeAuthMFAKeychain()
        deviceNameProvider = { MSIDDeviceId.deviceHardwareType() }
        graphRequestFactory = { try MSALNativeAuthMFAGraphDeletionRequest(account: $0) }
    }

    internal init(
        sasClient: any MSALNativeAuthSASClient,
        storage: any MSALNativeAuthMFAStoring,
        deviceNameProvider: (@Sendable () -> String?)? = nil,
        graphRequestFactory: @escaping @Sendable (MSALNativeAuthMFAAccountRecord) throws -> MSALNativeAuthMFAGraphDeletionRequest = {
            try MSALNativeAuthMFAGraphDeletionRequest(account: $0)
        }
    ) {
        self.sasClient = sasClient
        self.storage = storage
        self.deviceNameProvider = deviceNameProvider ?? { MSIDDeviceId.deviceHardwareType() }
        self.graphRequestFactory = graphRequestFactory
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
    /// Subsequent calls can update accounts not yet attempted or resume updates where the service contract explicitly permits it.
    /// An uncertain submitted update requires service-defined recovery; repeating the call does not authorize replay.
    /// Pending token-change attempts are persisted per registration and block replay across process restarts.
    /// Confirmed completion is persisted by the validation callback even if the initiating task was cancelled.
    /// Keep forwarding validation pushes after cancellation or timeout: this manager retains an unsettled
    /// token-change context until its callback settles. Unrelated validation pushes do not fail that attempt.
    /// A locally older token does not prove that the server update failed. Recovery after a lost validation push,
    /// lost response, partial write or process restart remains a backend-contract dependency, not a guaranteed continuation.
    /// Do not log the token.
    public func updatePushRegistration(
        deviceToken: Data,
        apnsEnvironment: MSALNativeAuthMFAAPNsEnvironment
    ) async throws {
        try await withErrorMapping { manager in try await manager.updateDeviceToken(deviceToken, environment: apnsEnvironment) }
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
        try await withErrorMapping { manager in try await manager.enrollAccount(registrationParameters) }
    }

    /// Retrieves pending sign-in requests. An empty array means there are no pending requests.
    /// Returns sessions deduplicated by GUID. No accounts means no service calls.
    /// Throws if any account check or fetch fails, rather than returning partial results.
    /// The host owns presentation and passes the original returned session to `respond`.
    /// Every returned session supports both approval and denial. Unsupported policy throws rather than returning
    /// a deny-only session or partial results. The manager still validates each submitted action.
    public func pullPendingNotifications() async throws -> [MSALNativeAuthMFAAuthSession] {
        try await withErrorMapping { manager in try await manager.fetchPendingSessions() }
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
        try await withErrorMapping { manager in try await manager.submitDecision(authSession, action: action) }
    }

    /// Reads registered account display metadata from SDK-owned Keychain storage.
    /// Returns an empty array when none are stored; pending enrollments are excluded.
    /// Does not contact SAS or detect server-side removal. Storage failures throw.
    public func registeredAuthMethods() async throws -> [MSALNativeAuthMFARegistrationResult] {
        try await withErrorMapping { manager in try manager.readRegistrations() }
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
        try await withErrorMapping { manager in try await manager.deleteRegistration(registrationId: registrationId, tokenProvider: tokenProvider) }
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
        let parsedNotification = Result { try sasClient.notification(payload) }
        return try await withErrorMapping { manager in try await manager.processNotification(parsedNotification.get()) }
    }

    // MARK: - Operation boundary

    private func withErrorMapping<Value: Sendable>(
        _ operation: @Sendable (isolated MSALNativeAuthMFAManager) async throws -> Value
    ) async throws -> Value {
        let correlationId = UUID()
        do {
            guard sasClient.isImplemented else { throw MSALNativeAuthMFAError.Reason.sasClientUnavailable }
            return try await operation(self)
        } catch let error as MSALNativeAuthMFAProviderFailure {
            throw error.underlying
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MSALNativeAuthMFAError.from(error, correlationId: correlationId)
        }
    }

    // MARK: - Workflows

    /// Projects locally stored accounts into registration results without contacting a server.
    /// - Returns: The registrations in the current stored-state snapshot.
    /// - Throws: Cancellation or a storage-loading failure.
    private func readRegistrations() throws -> [MSALNativeAuthMFARegistrationResult] {
        try loadState().accounts.map {
            MSALNativeAuthMFARegistrationResult(registrationId: $0.id, accountName: $0.name, username: $0.username)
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
    // swiftlint:disable:next function_body_length
    private func deleteRegistration(
        registrationId: String,
        tokenProvider: any MSALTokenProvider
    ) async throws {
        let current = try loadState()
        guard registrationIdBeingDeleted == nil else { throw Failure.operationInProgress }
        guard let account = current.accounts.first(where: { $0.id == registrationId }) else { throw Failure.registrationNotFound }
        if remotelyDeletedRegistrationIds.contains(registrationId) {
            try removeDeletedRegistrationLocally(account)
            return
        }
        let request = try graphRequestFactory(account)
        let generation = registrationGenerations[registrationId]
        registrationIdBeingDeleted = registrationId
        defer {
            registrationIdBeingDeleted = nil
            isDeletionSubmitted = false
        }
        let tokenResult: MSALTokenProviderResult
        do {
            tokenResult = try await tokenProvider.getAccessToken(parameters: request.tokenParameters)
        } catch {
            throw MSALNativeAuthMFAProviderFailure(underlying: error)
        }
        try Task.checkCancellation()
        guard validationContext == nil, !isUpdatingDeviceToken,
              !sessionContexts.values.contains(where: { $0.account.id == registrationId && $0.isSubmittingDecision }) else {
            throw Failure.operationInProgress
        }
        guard generation == registrationGenerations[registrationId] else { throw Failure.unknownAccount }
        isDeletionSubmitted = true
        try await request.send(tokenResult: tokenResult)
        // A confirmed remote deletion must invalidate sessions even if the local save fails or the caller cancels.
        remotelyDeletedRegistrationIds.insert(account.id)
        registrationGenerations[account.id] = UUID()
        try removeDeletedRegistrationLocally(account)
    }

    /// Persists the current APNs token and updates affected registrations sequentially through validation callbacks.
    ///
    /// The token is saved before conflict checks. Durable attempt markers prevent replay after uncertain outcomes;
    /// an unsettled validation context can outlive cancellation or timeout of this call.
    /// - Parameters:
    ///   - data: Raw APNs device-token bytes.
    ///   - environment: APNs environment used to encode and register the token.
    /// - Throws: Invalid token, conflicting work, uncertain prior outcome, validation, network, storage, or cancellation errors.
    private func updateDeviceToken(_ data: Data, environment: MSALNativeAuthMFAAPNsEnvironment) async throws {
        var current = try loadState()
        let token = try sasClient.deviceToken(data, environment: environment)
        current.currentToken = token
        try saveState(current)
        guard validationContext == nil, !isUpdatingDeviceToken, !isDeletionSubmitted else { throw Failure.operationInProgress }
        isUpdatingDeviceToken = true
        defer { isUpdatingDeviceToken = false }
        let accounts = current.accounts.filter { $0.activatedToken != token || current.tokenChangeAttempts?[$0.id] != nil }
        for account in accounts {
            try ensureRegistrationAvailable(account.id)
            var pendingState = try loadState()
            guard pendingState.tokenChangeAttempts?[account.id] == nil else { throw Failure.outcomeUnknown }
            guard pendingState.currentToken == token else { throw Failure.operationInProgress }
            guard !account.id.isEmpty else { throw Failure.invalidResponse }
            guard !account.secret.isEmpty else { throw Failure.missingSecretKey }
            let requestEndpoint = try await resolveEndpoint(account)
            guard try loadState().currentToken == token else { throw Failure.operationInProgress }
            let id = UUID()
            pendingState = try loadState()
            var attempts = pendingState.tokenChangeAttempts ?? [:]
            attempts[account.id] = MSALNativeAuthMFATokenChangeAttempt(id: id, token: token)
            pendingState.tokenChangeAttempts = attempts
            try saveState(pendingState)
            validationContext = ValidationContext(
                id: id, token: token, scenario: .tokenChange, account: account, hasWaiter: true
            )
            defer {
                if validationContext?.id == id {
                    validationContext?.hasWaiter = false
                    if validationContext?.result != nil { validationContext = nil }
                }
            }
            try await sasClient.startDeviceTokenChange(
                account: account, token: token, environment: environment, endpoint: requestEndpoint
            )
            _ = try await waitForValidation(id)
            guard try loadState().currentToken == token else { throw Failure.operationInProgress }
        }
    }

    /// Activates, validates, confirms, and persists an MFA registration, resuming saved enrollment when safe.
    ///
    /// Requires a stored push token and rejects replacement or replay of an enrollment with an uncertain outcome.
    /// An in-flight validation callback outlives its waiter and saves its result for a later enrollment retry.
    /// Server-confirmed enrollment is persisted even if cancellation occurs while confirmation is in flight.
    /// - Parameter parameters: Activation input interpreted by the configured SAS client.
    /// - Returns: The confirmed registration projected for the caller.
    /// - Throws: Invalid input, missing push registration, conflicting work, validation, network, storage, or cancellation errors.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func enrollAccount(_ parameters: MSALNativeAuthMFARegistrationParameters) async throws -> MSALNativeAuthMFARegistrationResult {
        let input = try sasClient.activationInput(parameters)
        var current = try loadState()
        guard let token = current.currentToken else { throw Failure.missingPushRegistration }
        guard validationContext == nil, !isUpdatingDeviceToken, !isDeletionSubmitted else { throw Failure.operationInProgress }
        let inputData = Data((input.endpoint.absoluteString + "\n" + input.code).utf8) as NSData
        guard let hash = inputData.msidSHA256(), let digest = (hash as NSData).msidHexString() else {
            throw Failure.invalidResponse
        }
        let previous = current.pendingEnrollment
        if let previous, previous.inputDigest != digest { throw Failure.outcomeUnknown }
        if let previous, previous.confirming || previous.activation == nil {
            throw Failure.outcomeUnknown
        }
        let id = previous?.id ?? UUID()
        validationContext = ValidationContext(id: id, token: token, scenario: .enrollment, account: nil, hasWaiter: true)
        defer {
            if validationContext?.id == id {
                validationContext?.hasWaiter = false
                if validationContext?.isProcessingNotification != true { validationContext = nil }
            }
        }
        if let previous {
            guard previous.token == token else { throw Failure.outcomeUnknown }
            if let response = previous.validation, let endpoint = previous.validationEndpoint {
                validationContext?.result = .success(.enrollment(response, endpoint))
            }
        }
        let activation: MSALNativeAuthSASActivationResult
        if let saved = previous?.activation {
            activation = saved
        } else {
            guard let deviceName = deviceNameProvider(),
                  !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.invalidResponse
            }
            current.pendingEnrollment = MSALNativeAuthMFAPendingEnrollment(id: id, inputDigest: digest, token: token)
            try saveState(current)
            do {
                activation = try await sasClient.activate(input: input, token: token, deviceName: deviceName)
            } catch Failure.enrollmentRejected(let code) {
                try resetRejectedEnrollment(id: id, activationRejected: true)
                throw Failure.enrollmentRejected(code: code)
            }
            var latest = try (cachedState ?? storage.load())
            latest.pendingEnrollment?.activation = activation
            try saveState(latest)
        }
        guard case .enrollment(let validated, let endpoint) = try await waitForValidation(id) else {
            throw Failure.unexpectedNotification
        }
        // SAS can leave the validation username empty; activation remains the identity source.
        guard validated.username.isEmpty || validated.username.caseInsensitiveCompare(activation.username) == .orderedSame else {
            var latest = try (cachedState ?? storage.load())
            guard latest.pendingEnrollment?.id == id else { throw Failure.unexpectedNotification }
            latest.pendingEnrollment?.validation = nil
            latest.pendingEnrollment?.validationEndpoint = nil
            try saveState(latest)
            throw Failure.invalidResponse
        }
        var pendingState = try loadState()
        pendingState.pendingEnrollment?.confirming = true
        try saveState(pendingState)
        let registrationId: String
        do {
            registrationId = try await sasClient.confirmActivation(code: activation.confirmationCode, endpoint: input.endpoint)
        } catch Failure.enrollmentRejected(let code) {
            try resetRejectedEnrollment(id: id, activationRejected: false)
            throw Failure.enrollmentRejected(code: code)
        }
        let account = MSALNativeAuthMFAAccountRecord(
            id: registrationId, name: validated.accountName, username: activation.username, secret: activation.secret,
            groupKey: validated.groupKey,
            tenantId: activation.tenantId, objectId: activation.objectId,
            endpoint: endpoint, replicationScope: "", routingHint: "", countryCode: "",
            activatedToken: token, dosPreventer: validated.dosPreventer
        )
        // Persist a server-confirmed enrollment even if the UI was cancelled while the response arrived.
        var latest = try (cachedState ?? storage.load())
        latest.accounts.removeAll { $0.id == account.id }
        latest.accounts.append(account)
        latest.pendingEnrollment = nil
        try saveState(latest)
        remotelyDeletedRegistrationIds.remove(account.id)
        registrationGenerations[account.id] = UUID()
        return MSALNativeAuthMFARegistrationResult(registrationId: account.id, accountName: account.name, username: account.username)
    }

    /// Handles a normalized SAS push by fetching a challenge or settling an enrollment/token-change validation.
    ///
    /// Validates callback identity and routing before changing the pending operation. Saved enrollment validation
    /// can be restored. In-flight callbacks retain their context until persistence settles, even without a waiter.
    /// - Parameter notification: Parsed push content, or `nil` for an unrelated notification.
    /// - Returns: One authentication session for a challenge push; otherwise an empty array.
    /// - Throws: Unexpected or untrusted callbacks, validation, challenge, network, storage, or cancellation errors.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func processNotification(_ notification: MSALNativeAuthSASNotification?) async throws -> [MSALNativeAuthMFAAuthSession] {
        _ = try loadState()
        guard let notification else { return [] }
        let push: MSALNativeAuthSASValidationNotification
        switch notification {
        case .authentication(let guid, let endpoint):
            return [try await fetchAuthSession(guid: guid, endpoint: endpoint, account: nil, counter: nil)]
        case .validation(let value):
            push = value
        }
        let endpoint = push.endpoint
        if validationContext == nil, !isUpdatingDeviceToken, let saved = try loadState().pendingEnrollment, !saved.confirming {
            validationContext = ValidationContext(id: saved.id, token: saved.token, scenario: .enrollment, account: nil)
        }
        guard let pending = validationContext, pending.result == nil else { throw Failure.unexpectedNotification }
        defer {
            if let active = validationContext, active.id == pending.id, !active.hasWaiter, !active.isProcessingNotification,
               active.scenario == .enrollment || active.result != nil {
                validationContext = nil
            }
        }
        let scenario = push.scenario ?? pending.scenario
        guard scenario == pending.scenario else { throw Failure.unexpectedNotification }
        if scenario == .tokenChange {
            guard let account = pending.account, push.counter != nil,
                  push.tenantId == account.tenantId else { throw Failure.unexpectedNotification }
        }
        if let account = pending.account, account.endpoint.host != endpoint.host {
            guard let map = endpointMapsByURL[account.endpoint.absoluteString],
                  try sasClient.endpoint(for: account.replicationScope, in: map).host == endpoint.host else {
                throw Failure.untrustedEndpoint
            }
        }
        guard !pending.isProcessingNotification else { return [] }
        validationContext?.isProcessingNotification = true
        defer {
            if validationContext?.id == pending.id { validationContext?.isProcessingNotification = false }
        }
        do {
            let result: ValidationResult
            if scenario == .tokenChange, let account = pending.account, let counter = push.counter {
                try await sasClient.completeDeviceTokenChange(
                    account: account, token: pending.token, counter: counter, endpoint: endpoint
                )
                try persistConfirmedTokenChange(account: account, token: pending.token, attemptId: pending.id)
                result = .tokenUpdated
            } else {
                guard scenario == .enrollment, pending.account == nil else { throw Failure.unexpectedNotification }
                let response = try await sasClient.validateDeviceToken(guid: push.guid, token: pending.token, endpoint: endpoint)
                result = .enrollment(response, endpoint)
            }
            guard validationContext?.id == pending.id else { throw Failure.unexpectedNotification }
            if case .enrollment(let response, let endpoint) = result {
                var latest = try (cachedState ?? storage.load())
                guard latest.pendingEnrollment?.id == pending.id else { throw Failure.unexpectedNotification }
                latest.pendingEnrollment?.validation = response
                latest.pendingEnrollment?.validationEndpoint = endpoint
                try saveState(latest)
            }
            validationContext?.result = .success(result)
        } catch let error as Failure {
            if validationContext?.id == pending.id { validationContext?.result = .failure(error) }
            throw error
        } catch {
            if validationContext?.id == pending.id { validationContext?.result = .failure(.transportFailure) }
            throw error
        }
        return []
    }

    /// Discovers pending challenges across local registrations and fetches their authoritative session details.
    ///
    /// Matches discovery results to registration identity and rechecks availability across suspension points.
    /// - Returns: Sessions deduplicated by challenge identifier; an empty array when no challenges are pending.
    /// - Throws: Unavailable or mismatched registrations, invalid sessions, routing, network, storage, or cancellation errors.
    private func fetchPendingSessions() async throws -> [MSALNativeAuthMFAAuthSession] {
        let current = try loadState()
        var found: [MSALNativeAuthMFAAuthSession] = []
        for account in current.accounts {
            try ensureRegistrationAvailable(account.id)
            let generation = registrationGenerations[account.id]
            let requestEndpoint = try await resolveEndpoint(account)
            try ensureRegistrationAvailable(account.id)
            let response = try await sasClient.checkForAuthentication(
                account: account, previousToken: current.previousToken, endpoint: requestEndpoint
            )
            guard generation == registrationGenerations[account.id] else { throw Failure.unknownAccount }
            try ensureRegistrationAvailable(account.id)
            guard let response else { continue }
            let candidates = try loadState().accounts.filter { $0.id == response.registrationId }
            guard candidates.count == 1, let matched = candidates.first,
                  matched.username.caseInsensitiveCompare(response.username) == .orderedSame,
                  matched.groupKey == response.groupKey else {
                throw Failure.unknownAccount
            }
            let session = try await fetchAuthSession(guid: response.guid, endpoint: response.endpoint, account: matched, counter: response.counter)
            if !found.contains(where: { $0.guid == session.guid }) { found.append(session) }
        }
        for value in found {
            guard let context = sessionContexts[value.guid], !context.isSubmittingDecision else { throw Failure.invalidSession }
            try ensureRegistrationAvailable(context.account.id)
        }
        return found
    }

    /// Submits approval or denial for a session issued by this manager, validating number matching when required.
    ///
    /// Persists the replay guard before submission and removes the in-memory session afterward, including on failure.
    /// An uncertain submission cannot be retried with a different decision.
    /// - Parameters:
    ///   - session: The exact session instance previously returned by this manager.
    ///   - action: Approval with an optional matching number, or denial.
    /// - Returns: The submitted decision after the SAS operation succeeds.
    /// - Throws: Invalid/completed session, unavailable registration, unsupported policy, invalid number, or operation errors.
    private func submitDecision(
        _ session: MSALNativeAuthMFAAuthSession,
        action: MSALNativeAuthMFAAction
    ) async throws -> MSALNativeAuthMFADecision {
        let current = try loadState()
        guard !current.completedSessionIds.contains(session.guid) else { throw Failure.completedSession }
        guard var context = sessionContexts[session.guid], context.session === session else { throw Failure.invalidSession }
        guard !context.isSubmittingDecision else { throw Failure.completedSession }
        try ensureRegistrationAvailable(context.account.id)
        let approve: Bool
        let number: String
        switch action {
        case .approve(let matchingNumber):
            approve = true
            number = matchingNumber ?? ""
        case .deny:
            approve = false
            number = ""
        }
        if approve {
            guard context.challenge.policySupported else { throw Failure.unsupportedPolicy }
            if context.challenge.requiresNumberMatching {
                guard !number.isEmpty, number.utf8.count <= 10, number.utf8.allSatisfy({ (48...57).contains($0) }) else {
                    throw Failure.invalidNumber
                }
            }
        }
        var pendingState = try loadState()
        pendingState.completedSessionIds.insert(session.guid)
        try saveState(pendingState)
        context.isSubmittingDecision = true
        sessionContexts[session.guid] = context
        // Once submitted, an ambiguous transport failure must not enable a second, conflicting decision.
        defer { sessionContexts.removeValue(forKey: session.guid) }
        if approve && context.challenge.requiresNumberMatching {
            try await sasClient.pinValidation(
                challenge: context.challenge, token: context.token, account: context.account, number: number, endpoint: context.endpoint
            )
        } else {
            try await sasClient.authenticationResult(
                challenge: context.challenge, token: context.token, account: context.account, approved: approve, endpoint: context.endpoint
            )
        }
        return approve ? .approved : .denied
    }

    // MARK: - State and validation

    /// Returns cached state or loads it from storage, checking task cancellation before either path.
    /// - Throws: Cancellation or a storage-loading failure.
    private func loadState() throws -> MSALNativeAuthMFAStoredState {
        try Task.checkCancellation()
        if let cachedState { return cachedState }
        let loaded = try storage.load()
        cachedState = loaded
        return loaded
    }

    /// Persists a complete state snapshot and replaces the in-memory cache only after the save succeeds.
    /// - Throws: The storage write error; the cached state is unchanged on failure.
    private func saveState(_ newState: MSALNativeAuthMFAStoredState) throws {
        try storage.save(newState)
        cachedState = newState
    }

    /// Invalidates sessions and routing cache, then removes a remotely deleted account and its token-change marker.
    /// Deliberately bypasses cancellation checks so confirmed remote deletion can be reconciled locally.
    /// - Throws: Storage errors; sessions and routing cache remain invalidated if persistence fails.
    private func removeDeletedRegistrationLocally(_ account: MSALNativeAuthMFAAccountRecord) throws {
        sessionContexts = sessionContexts.filter { $0.value.account.id != account.id }
        endpointMapsByURL.removeValue(forKey: account.endpoint.absoluteString)
        var latest = try (cachedState ?? storage.load())
        latest.accounts.removeAll { $0.id == account.id }
        latest.tokenChangeAttempts?.removeValue(forKey: account.id)
        try saveState(latest)
    }

    /// Rejects an identifier whose remote deletion is confirmed or whose deletion request is being submitted.
    /// This checks deletion guards only; it does not establish that the registration exists in storage.
    /// - Throws: `unknownAccount` for confirmed deletion or `operationInProgress` for an in-flight deletion.
    private func ensureRegistrationAvailable(_ id: String) throws {
        guard !remotelyDeletedRegistrationIds.contains(id) else { throw Failure.unknownAccount }
        guard !isDeletionSubmitted || registrationIdBeingDeleted != id else { throw Failure.operationInProgress }
    }

    /// Commits a confirmed token update only when its registration, attempt identifier, and token match stored state.
    /// Updates the previous-token snapshot and removes the durable attempt marker without checking caller cancellation.
    /// - Throws: `outcomeUnknown` for a missing/mismatched attempt or registration, or a storage error.
    private func persistConfirmedTokenChange(account: MSALNativeAuthMFAAccountRecord, token: String, attemptId: UUID) throws {
        // A confirmed server update must survive cancellation of the initiating task.
        var latest = try (cachedState ?? storage.load())
        guard let attempt = latest.tokenChangeAttempts?[account.id], attempt.id == attemptId, attempt.token == token,
              let index = latest.accounts.firstIndex(where: { $0.id == account.id }) else { throw Failure.outcomeUnknown }
        latest.previousToken = latest.accounts[index].activatedToken
        latest.accounts[index].activatedToken = token
        latest.tokenChangeAttempts?.removeValue(forKey: account.id)
        try saveState(latest)
    }

    /// Clears retry-blocking enrollment state after a definitive SAS rejection, never after an ambiguous outcome.
    /// - Parameters:
    ///   - id: Pending enrollment identifier; a different pending enrollment is left unchanged.
    ///   - activationRejected: Clears the enrollment when `true`; otherwise clears only its confirmation-in-progress marker.
    /// - Throws: A storage error while reading or saving the enrollment state.
    private func resetRejectedEnrollment(id: UUID, activationRejected: Bool) throws {
        // The client must distinguish definitive rejection from an unknown remote outcome.
        var latest = try (cachedState ?? storage.load())
        if latest.pendingEnrollment?.id == id {
            if activationRejected {
                latest.pendingEnrollment = nil
            } else {
                latest.pendingEnrollment?.confirming = false
            }
            try saveState(latest)
        }
    }

    /// Waits up to 120 seconds for the matching validation context to settle, yielding between checks.
    /// - Parameter id: The enrollment or token-change attempt being awaited.
    /// - Returns: The successful validation result recorded by notification handling.
    /// - Throws: Cancellation, a missing/replaced context, the recorded failure, or `validationTimedOut`.
    private func waitForValidation(_ id: UUID) async throws -> ValidationResult {
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard let validationContext, validationContext.id == id else { throw Failure.unexpectedNotification }
            if let result = validationContext.result { return try result.get() }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure.validationTimedOut
    }

    /// Reuses an active session or fetches an authoritative challenge, validates its account, and caches the resulting session.
    ///
    /// Newly fetched challenges update persisted account routing metadata. Registration-generation and replay checks
    /// prevent responses from reviving deleted/replaced registrations or completed sessions.
    /// - Parameters:
    ///   - guid: Expected challenge identifier; may be empty when the SAS flow supplies an account instead.
    ///   - endpoint: SAS endpoint used to retrieve the challenge.
    ///   - account: Optional expected registration, also checked when reusing a cached session.
    ///   - counter: Optional SAS counter accompanying challenge discovery.
    /// - Returns: The existing or newly created session bound to the matched registration.
    /// - Throws: Invalid/completed challenge, mismatched/unavailable account, missing token, unsupported policy, or operation errors.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func fetchAuthSession(guid: String, endpoint: URL, account: MSALNativeAuthMFAAccountRecord?,
                       counter: UInt64?) async throws -> MSALNativeAuthMFAAuthSession {
        guard !guid.isEmpty || account != nil else { throw Failure.invalidSession }
        let current = try loadState()
        if let account { try ensureRegistrationAvailable(account.id) }
        guard !current.completedSessionIds.contains(guid) else { throw Failure.completedSession }
        if let existing = sessionContexts[guid] {
            try ensureRegistrationAvailable(existing.account.id)
            guard !existing.isSubmittingDecision else { throw Failure.completedSession }
            guard account == nil || account?.id == existing.account.id else { throw Failure.unknownAccount }
            return existing.session
        }
        guard let token = current.currentToken else { throw Failure.missingPushRegistration }
        let generations = registrationGenerations
        let response = try await sasClient.authentication(guid: guid, token: token, account: account, counter: counter, endpoint: endpoint)
        let id = response.guid
        guard UUID(uuidString: id) != nil, guid.isEmpty || guid == id else { throw Failure.invalidResponse }
        let registrationId = response.registrationId
        guard generations[registrationId] == registrationGenerations[registrationId] else { throw Failure.unknownAccount }
        var latest = try loadState()
        guard !latest.completedSessionIds.contains(id) else { throw Failure.completedSession }
        if let existing = sessionContexts[id] {
            try ensureRegistrationAvailable(existing.account.id)
            guard !existing.isSubmittingDecision else { throw Failure.completedSession }
            guard account == nil || account?.id == existing.account.id else { throw Failure.unknownAccount }
            return existing.session
        }
        let tenant = response.tenantId
        let object = response.objectId
        guard var matched = latest.accounts.first(where: { $0.id == registrationId && $0.tenantId == tenant && $0.objectId == object }) else {
            throw Failure.unknownAccount
        }
        guard account == nil || account?.id == matched.id else { throw Failure.unknownAccount }
        try ensureRegistrationAvailable(matched.id)
        matched.replicationScope = response.replicationScope
        matched.routingHint = response.routingHint
        matched.countryCode = response.countryCode
        matched.endpoint = endpoint
        matched.dosPreventer = response.dosPreventer
        guard response.policySupported else { throw Failure.unsupportedPolicy }
        let session = MSALNativeAuthMFAAuthSession(
            guid: id, registrationId: matched.id, accountName: matched.name, username: matched.username,
            requiresNumberMatching: response.requiresNumberMatching
        )
        guard let index = latest.accounts.firstIndex(where: { $0.id == matched.id }) else { throw Failure.unknownAccount }
        latest.accounts[index] = matched
        try saveState(latest)
        sessionContexts[id] = SessionContext(
            session: session, account: matched, endpoint: endpoint, token: token,
            challenge: response
        )
        return session
    }

    /// Selects a SAS endpoint from the cached map or discovers and caches a map for the account's replication scope.
    /// Without a cached map or replication scope, returns the account's existing endpoint without discovery.
    /// - Returns: The endpoint selected and validated by the SAS client, or the account endpoint on the no-scope path.
    /// - Throws: Endpoint-selection or discovery errors; a newly discovered map is cached only after selection succeeds.
    private func resolveEndpoint(_ account: MSALNativeAuthMFAAccountRecord) async throws -> URL {
        let key = account.endpoint.absoluteString
        if let map = endpointMapsByURL[key] {
            return try sasClient.endpoint(for: account.replicationScope, in: map)
        }
        guard !account.replicationScope.isEmpty else { return account.endpoint }
        let map = try await sasClient.getEndpoints(endpoint: account.endpoint)
        let endpoint = try sasClient.endpoint(for: account.replicationScope, in: map)
        endpointMapsByURL[key] = map
        return endpoint
    }
}
