//------------------------------------------------------------------------------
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
//------------------------------------------------------------------------------

import Foundation
import Combine
@_spi(MFA) import MSAL
import LocalAuthentication
import UIKit

@MainActor
private final class MSALMfaSampleAppLockVerifier: MSALNativeAuthMFAAppLockVerifying
{
    private enum Failure: Error { case unavailable, verificationFailed }
    private let authenticate: @MainActor (LAContext) async throws -> Void
    private var pendingContext: LAContext?
    private(set) var didFail = false

    init(authenticate: @escaping @MainActor (LAContext) async throws -> Void)
    {
        self.authenticate = authenticate
    }

    func verifyAppLock(for session: MSALNativeAuthMFAAuthSession) async throws
    {
        do
        {
            try Task.checkCancellation()
            let context = LAContext()
            pendingContext = context
            defer { invalidate() }
            try await withTaskCancellationHandler {
                try await authenticate(context)
            } onCancel: {
                Task { @MainActor in self.invalidate() }
            }
            try Task.checkCancellation()
            // Backgrounding can invalidate a success already queued for delivery.
            guard pendingContext === context else { throw CancellationError() }
        }
        catch
        {
            // Only an error from this attempt's verifier proves no decision was dispatched.
            didFail = true
            throw error
        }
    }

    func invalidate()
    {
        pendingContext?.invalidate()
        pendingContext = nil
    }

    static func verifyDeviceOwner(_ context: LAContext) async throws
    {
        guard UIApplication.shared.applicationState == .active else { throw Failure.unavailable }
        let verified = try await context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: String(localized: "Verify your identity to approve this sign-in.")
        )
        guard verified else { throw Failure.verificationFailed }
    }
}

struct MSALMfaSampleRegistration: Identifiable
{
    enum Source: Equatable
    {
        case qrCode
        case manualEntry
    }

    let id: String
    let name: String
    let username: String
    let source: Source
}

@MainActor
private final class MSALMfaSampleDeletionTokenProvider: MSALTokenProvider
{
    weak var model: MSALMfaSampleModel?
    private let provider: any MSALTokenProvider

    init(provider: any MSALTokenProvider)
    {
        self.provider = provider
    }

    func getAccessToken(parameters: MSALTokenProviderParameters) async throws -> MSALTokenProviderResult
    {
        guard let model else { throw CancellationError() }
        return try await model.acquireDeletionToken {
            try await self.provider.getAccessToken(parameters: parameters)
        }
    }
}

@MainActor
final class MSALMfaSampleModel: ObservableObject
{
    enum ValidationError: Error, Equatable
    {
        case missingName
        case missingSecret
        case missingQRCode
        case registrationFailed
        case mfaFailure(String)
        case pushRegistration(MSALMfaSamplePushRegistration.Failure)
        case unexpectedResult
    }

    struct ChallengeKey: Hashable
    {
        let registrationId: String
        let generation: UUID?
        let guid: String
    }

    struct ChallengePrompt: Identifiable
    {
        let id = UUID()
        let session: MSALNativeAuthMFAAuthSession
        let key: ChallengeKey
    }

    enum ChallengeStatus: Equatable
    {
        case noPendingChallenge
        case approved
        case denied
        case incorrectNumber
        case invalidNumber
        case requestFailed
        case decisionFailed(String)
        case unexpectedResult
    }

    @Published private(set) var registrations: [MSALMfaSampleRegistration] = []
    @Published private(set) var hasRestoredRegistrations = false
    @Published private(set) var isRegistering = false
    @Published private(set) var validationError: ValidationError?
    @Published private(set) var challengePrompt: ChallengePrompt?
    @Published private(set) var isLoadingChallenge = false
    @Published private(set) var isRespondingToChallenge = false
    @Published private(set) var challengeStatus: ChallengeStatus?
    @Published private(set) var serviceFailure: String?
    @Published private(set) var deletingRegistrationId: String?
    @Published private(set) var deletionFailure: String?
    @Published private(set) var isAcquiringDeletionToken = false
    @Published var requiresAppLock = false
    @Published private var outstandingOperations = 0

    var canSwitchClient: Bool
    {
        outstandingOperations == 0 && canDeleteRegistration && queuedSessions.isEmpty && accountsRefresh == nil
    }

    private(set) var registrationRevision = 0
    private let deleteRegistrationRequest: (String) async throws -> Void
    private var isApplicationActive = false
    private var isAccountsVisible = true
    private var queuedSessions: [ChallengePrompt] = []
    private var receivedSessions: Set<ChallengeKey> = []
    private var submittedSessions: Set<ChallengeKey> = []
    private var registrationGenerations: [String: UUID] = [:]
    private var registrationRequestSequence = 0
    private var confirmedRegistrationRequests: [String: Int] = [:]
    private var enrollmentPushes: [(payload: [AnyHashable: Any], sessions: [MSALNativeAuthMFAAuthSession])] = []
    private var enrollmentPushBufferOwner: UUID?
    private var deletionRevision = 0
    private var registrationDeletionRevisions: [String: Int] = [:]
    private let handlePush: @MainActor ([AnyHashable: Any]) async throws -> [MSALNativeAuthMFAAuthSession]
    private let isActiveSession: @MainActor (MSALNativeAuthMFAAuthSession) async -> Bool
    private let loadRegistrations: () async throws -> [MSALNativeAuthMFARegistrationResult]
    private var activeOperation: UUID?
    private var challengeOperation: UUID?
    @Published private var accountsRefresh: (id: UUID, task: Task<Void, Never>)?
    private var challengeResponse: (id: UUID, task: Task<Void, Never>)?
    private var deletionChallengeRefresh: (id: UUID, task: Task<Void, Never>)?
    private let waitForDeletionRefresh: @MainActor () async throws -> Void
    private let registerForPush: @MainActor () async throws -> MSALMfaSamplePushRegistration.Registration
    private let loadChallenges: () async throws -> [MSALNativeAuthMFAAuthSession]
    typealias Respond = @MainActor (
        MSALNativeAuthMFAAuthSession, MSALNativeAuthMFAAction, MSALNativeAuthMFAAppLockConfiguration
    ) async throws -> MSALNativeAuthMFADecision
    private let respond: Respond
    private let authenticate: @MainActor (LAContext) async throws -> Void
    private weak var appLockVerifier: MSALMfaSampleAppLockVerifier?
    private var backgroundObserver: AnyCancellable?
    private let activate: (MSALNativeAuthMFARegistrationParameters) async throws -> MSALNativeAuthMFARegistrationResult

    convenience init(
        sdk: MSALNativeAuthMFAManager,
        registerForPush: @escaping @MainActor () async throws -> MSALMfaSamplePushRegistration.Registration,
        tokenProvider: any MSALTokenProvider
    )
    {
        let deletionProvider = MSALMfaSampleDeletionTokenProvider(provider: tokenProvider)
        self.init(
            registerForPush: registerForPush,
            loadChallenges: { try await sdk.pullPendingNotifications() },
            handlePush: { try await sdk.handlePushNotification(payload: $0) },
            isActiveSession: { await sdk.isActiveSession($0) },
            respond: { try await sdk.respond(authSession: $0, action: $1, appLock: $2) },
            activate: { try await sdk.registerAuthMethod(registrationParameters: $0) },
            loadRegistrations: { try await sdk.registeredAuthMethods() },
            deleteRegistration: { try await sdk.deleteAuthMethod(registrationId: $0, tokenProvider: deletionProvider) }
        )
        deletionProvider.model = self
    }

    init(
        registerForPush: @escaping @MainActor () async throws -> MSALMfaSamplePushRegistration.Registration,
        loadChallenges: @escaping () async throws -> [MSALNativeAuthMFAAuthSession],
        handlePush: @escaping @MainActor ([AnyHashable: Any]) async throws -> [MSALNativeAuthMFAAuthSession] = { _ in
            throw MSALMfaSampleWebTokenProvider.Failure.notConfigured
        },
        isActiveSession: @escaping @MainActor (MSALNativeAuthMFAAuthSession) async -> Bool,
        respond: @escaping Respond,
        authenticate: @escaping @MainActor (LAContext) async throws -> Void = MSALMfaSampleAppLockVerifier.verifyDeviceOwner,
        notifications: NotificationCenter = .default,
        activate: @escaping (MSALNativeAuthMFARegistrationParameters) async throws -> MSALNativeAuthMFARegistrationResult,
        loadRegistrations: @escaping () async throws -> [MSALNativeAuthMFARegistrationResult] = { [] },
        deleteRegistration: @escaping (String) async throws -> Void = { _ in
            throw MSALMfaSampleWebTokenProvider.Failure.notConfigured
        },
        waitForDeletionRefresh: @escaping @MainActor () async throws -> Void = {
            try await Task.sleep(for: .seconds(3))
        }
    )
    {
        self.registerForPush = registerForPush
        self.loadChallenges = loadChallenges
        self.handlePush = handlePush
        self.isActiveSession = isActiveSession
        self.respond = respond
        self.authenticate = authenticate
        self.activate = activate
        self.loadRegistrations = loadRegistrations
        self.deleteRegistrationRequest = deleteRegistration
        self.waitForDeletionRefresh = waitForDeletionRefresh
        backgroundObserver = notifications.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            self?.appLockVerifier?.invalidate()
        }
    }

    func restoreRegistrations() async
    {
        guard deletingRegistrationId == nil else { return }
        hasRestoredRegistrations = false
        outstandingOperations += 1
        defer { outstandingOperations -= 1 }
        let revision = registrationRevision
        do
        {
            let saved = try await loadRegistrations()
            guard deletingRegistrationId == nil, revision == registrationRevision, !Task.isCancelled else { return }
            registrations = saved.map { result in
                MSALMfaSampleRegistration(id: result.registrationId, name: result.accountName, username: result.username,
                    source: registrations.first(where: { $0.id == result.registrationId })?.source ?? .qrCode)
            }
            serviceFailure = nil
            hasRestoredRegistrations = true
        }
        catch
        {
            guard deletingRegistrationId == nil, revision == registrationRevision, !Task.isCancelled else { return }
            serviceFailure = (error as? MSALNativeAuthMFAError)?.errorDescription
                ?? String(localized: "Unable to load saved accounts.")
        }
    }

    var canStartRegistration: Bool
    {
        deletingRegistrationId == nil && !isRegistering
    }

    var canDeleteRegistration: Bool
    {
        canStartRegistration && !isLoadingChallenge
            && !isRespondingToChallenge && challengePrompt == nil && challengeStatus != .incorrectNumber
    }

    func deleteRegistration(id: String) async
    {
        guard canDeleteRegistration, registrations.contains(where: { $0.id == id }), !Task.isCancelled else { return }
        deletingRegistrationId = id
        deletionFailure = nil
        registrationRevision += 1
        deletionRevision += 1
        registrationDeletionRevisions[id] = deletionRevision
        defer
        {
            deletingRegistrationId = nil
            registrationRevision += 1
            deletionRevision += 1
            registrationDeletionRevisions[id] = deletionRevision
            // Even a failed save can follow remote success. Clear this registration's stale prompts and keys only.
            invalidateRegistrationChallenges(id)
            presentNextPush()
        }
        do
        {
            try await deleteRegistrationRequest(id)
            registrations.removeAll { $0.id == id }
            // Deletion invalidates any foreground restore that cleared the ready flag.
            hasRestoredRegistrations = true
            if challengeStatus != .incorrectNumber { challengeStatus = nil }
        }
        catch is CancellationError
        {
            deletionFailure = "Deletion cancelled. The server may already have processed it; retry to reconcile this account."
        }
        catch MSALMfaSampleWebTokenProvider.Failure.notConfigured
        {
            deletionFailure = "Set MSAL_MFA_CLIENT_ID and register this app's redirect URI before deleting a registration."
        }
        catch MSALMfaSampleWebTokenProvider.Failure.userCancelled
        {
            deletionFailure = "Sign-in cancelled. The registration was not deleted."
        }
        catch MSALMfaSampleWebTokenProvider.Failure.accountMismatch
        {
            deletionFailure = "Sign in with the account being deleted. No deletion request was sent."
        }
        catch let error as MSALNativeAuthMFAError
        {
            if error.isUserSignedInWithMismatchedAccount
            {
                deletionFailure = "Sign in with the account being deleted. No deletion request was sent."
            }
            else
            {
                deletionFailure = error.errorDescription
            }
        }
        catch
        {
            deletionFailure = "Unable to finish deletion. Check sign-in, Graph permissions, and connectivity, then retry. "
                + "The server may already have removed the method."
        }
    }

    func acquireDeletionToken(
        using provider: () async throws -> MSALTokenProviderResult
    ) async throws -> MSALTokenProviderResult
    {
        guard deletingRegistrationId != nil, !isAcquiringDeletionToken else
        {
            throw NSError(domain: MSALErrorDomain, code: MSALError.internal.rawValue, userInfo: [
                MSALErrorDescriptionKey: "Deletion token acquisition is not available in the current UI state."
            ])
        }
        try Task.checkCancellation()
        isAcquiringDeletionToken = true
        presentNextPush()
        startDeletionChallengeRefresh()
        let result: MSALTokenProviderResult
        do
        {
            result = try await provider()
        }
        catch
        {
            await finishDeletionTokenAcquisition()
            throw error
        }
        await finishDeletionTokenAcquisition()
        try Task.checkCancellation()
        return result
    }

    private func finishDeletionTokenAcquisition() async
    {
        isAcquiringDeletionToken = false
        stopDeletionChallengeRefresh()
        if let prompt = challengePrompt,
           prompt.key.registrationId != deletingRegistrationId,
           !submittedSessions.contains(prompt.key),
           !queuedSessions.contains(where: { $0.key == prompt.key })
        {
            queuedSessions.insert(prompt, at: 0)
        }
        challengePrompt = nil
        // The token response can arrive before the approval HTTP response. Do not start deletion until both finish.
        if let response = challengeResponse { await response.task.value }
        cancelChallengeFlow()
        if let deletingRegistrationId { invalidateRegistrationChallenges(deletingRegistrationId) }
    }

    private func startDeletionChallengeRefresh()
    {
        guard isAcquiringDeletionToken, isApplicationActive, deletionChallengeRefresh == nil else { return }
        let id = UUID()
        let task = Task { @MainActor [weak self, waitForDeletionRefresh] in
            defer
            {
                if self?.deletionChallengeRefresh?.id == id { self?.deletionChallengeRefresh = nil }
            }
            do
            {
                while !Task.isCancelled
                {
                    try await waitForDeletionRefresh()
                    try Task.checkCancellation()
                    guard let self, self.isAcquiringDeletionToken, self.isApplicationActive else { return }
                    await self.refreshChallenge(automatically: true)
                }
            }
            catch is CancellationError {}
            catch
            {
                guard !Task.isCancelled, self?.isAcquiringDeletionToken == true else { return }
                self?.serviceFailure = "Unable to refresh MFA requests during sign-in. Cancel sign-in and try again."
            }
        }
        deletionChallengeRefresh = (id, task)
    }

    private func stopDeletionChallengeRefresh()
    {
        deletionChallengeRefresh?.task.cancel()
        deletionChallengeRefresh = nil
    }

    private var canHandleChallenges: Bool
    {
        deletingRegistrationId == nil || isAcquiringDeletionToken
    }

    func reportPushFailure()
    {
        serviceFailure = "Unable to process the notification. Open Accounts and refresh to retrieve the request."
    }

    func setApplicationActive(_ active: Bool)
    {
        isApplicationActive = active
        if active { startDeletionChallengeRefresh() }
        else { stopDeletionChallengeRefresh() }
        presentNextPush()
    }

    func setAccountsVisible(_ visible: Bool)
    {
        isAccountsVisible = visible
        presentNextPush()
    }

    func receivePushSessions(_ sessions: [MSALNativeAuthMFAAuthSession])
    {
        for session in sessions
        {
            let key = challengeKey(session)
            if !submittedSessions.contains(key) && receivedSessions.insert(key).inserted
            {
                queuedSessions.append(ChallengePrompt(session: session, key: key))
            }
        }
        presentNextPush()
    }

    func processPush(_ payload: [AnyHashable: Any]) async -> Bool
    {
        guard !Task.isCancelled else { return false }
        outstandingOperations += 1
        defer { outstandingOperations -= 1 }
        let generations = registrationGenerations
        let revision = deletionRevision
        do
        {
            // Validation callbacks must reach the SDK immediately, even during enrollment.
            let sessions = try await handlePush(payload)
            guard !Task.isCancelled else { return false }
            guard revision == deletionRevision else { return true }
            let affected = sessions.filter {
                generations[$0.registrationId] != registrationGenerations[$0.registrationId]
            }
            receiveAuthenticatedPush(sessions.filter {
                generations[$0.registrationId] == registrationGenerations[$0.registrationId]
            }, payload: payload)
            if !affected.isEmpty
            {
                return await revalidatePush(payload, originals: affected)
            }
            return true
        }
        catch is CancellationError { return false }
        catch
        {
            guard !Task.isCancelled else { return false }
            if revision == deletionRevision { reportPushFailure() }
            return false
        }
    }

    private func receiveAuthenticatedPush(_ sessions: [MSALNativeAuthMFAAuthSession], payload: [AnyHashable: Any])
    {
        // Only nonempty SDK results identify authentication pushes; never retain or replay validation callbacks.
        if let owner = enrollmentPushBufferOwner, owner == activeOperation, !sessions.isEmpty
        {
            if enrollmentPushes.count == 16
            {
                enrollmentPushes.removeFirst()
                reportPushFailure()
            }
            enrollmentPushes.append((payload, sessions))
        }
        receivePushSessions(sessions)
    }

    private func revalidatePush(
        _ payload: [AnyHashable: Any], originals: [MSALNativeAuthMFAAuthSession], operation: UUID? = nil
    ) async -> Bool
    {
        guard !Task.isCancelled, operation == nil || activeOperation == operation else { return false }
        let generations = registrationGenerations
        let revision = deletionRevision
        do
        {
            var sessions = try await handlePush(payload)
            // Duplicate delivery returns no session. Only the SDK can distinguish the original
            // object from one invalidated by replacement, even when both have the same GUID.
            if sessions.isEmpty
            {
                for original in originals
                {
                    if await isActiveSession(original) { sessions.append(original) }
                }
            }
            guard !Task.isCancelled, operation == nil || activeOperation == operation else { return false }
            guard revision == deletionRevision else { return true }
            let registrationIds = Set(originals.map(\.registrationId))
            let affected = sessions.filter { registrationIds.contains($0.registrationId) }
            let current = affected.filter { generations[$0.registrationId] == registrationGenerations[$0.registrationId] }
            receiveAuthenticatedPush(current, payload: payload)
            // Replay only once, rather than retrying through repeated enrollment changes.
            if current.count != affected.count
            {
                reportPushFailure()
                return false
            }
            return true
        }
        catch is CancellationError { return false }
        catch
        {
            guard !Task.isCancelled, operation == nil || activeOperation == operation else { return false }
            if revision == deletionRevision { reportPushFailure() }
            return false
        }
    }

    private func challengeKey(_ session: MSALNativeAuthMFAAuthSession) -> ChallengeKey
    {
        ChallengeKey(
            registrationId: session.registrationId,
            generation: registrationGenerations[session.registrationId],
            guid: session.guid.lowercased()
        )
    }

    private func discoverAfterEnrollment(operation: UUID) async
    {
        guard activeOperation == operation, !Task.isCancelled else { return }
        let generations = registrationGenerations
        let revision = deletionRevision
        do
        {
            // An overlapping SDK details lookup can fail before classifying its push.
            // Discover once from current state instead of replaying an unclassified payload.
            let sessions = try await loadChallenges()
            guard activeOperation == operation, !Task.isCancelled, revision == deletionRevision else { return }
            receivePushSessions(sessions.filter {
                generations[$0.registrationId] == registrationGenerations[$0.registrationId]
            })
        }
        catch is CancellationError
        {
            // Enrollment is already confirmed; cancelling follow-up discovery is not an enrollment failure.
            return
        }
        catch
        {
            guard activeOperation == operation, !Task.isCancelled, revision == deletionRevision else { return }
            reportPushFailure()
        }
    }

    private func invalidateRegistrationChallenges(_ registrationId: String)
    {
        registrationGenerations[registrationId] = UUID()
        receivedSessions = receivedSessions.filter { $0.registrationId != registrationId }
        submittedSessions = submittedSessions.filter { $0.registrationId != registrationId }
        queuedSessions.removeAll { $0.key.registrationId == registrationId }
        if challengePrompt?.key.registrationId == registrationId { challengePrompt = nil }
    }

    private func presentNextPush()
    {
        queuedSessions.removeAll { submittedSessions.contains($0.key) }
        guard isApplicationActive, isAccountsVisible, canHandleChallenges, !isRegistering, !isLoadingChallenge,
              !isRespondingToChallenge, challengePrompt == nil, challengeStatus != .incorrectNumber,
              !queuedSessions.isEmpty else { return }
        challengeStatus = nil
        challengePrompt = queuedSessions.removeFirst()
    }

    static func isValidChallengeNumber(_ number: String) -> Bool
    {
        let value = number.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.utf8.count <= 10 && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    func refreshChallengeFromAccounts() async
    {
        if let refresh = accountsRefresh
        {
            await refresh.task.value
            return
        }
        // SwiftUI's refresh task lifetime must not determine whether a challenge is shown.
        // Own the request separately; navigation cancels it through cancelChallengeFlow().
        let id = UUID()
        let task = Task { @MainActor in await self.refreshChallenge() }
        accountsRefresh = (id, task)
        await task.value
        if accountsRefresh?.id == id
        {
            accountsRefresh = nil
        }
    }

    func refreshChallenge(automatically: Bool = false) async
    {
        guard canHandleChallenges, !isLoadingChallenge, !isRespondingToChallenge,
              challengePrompt == nil, challengeStatus != .incorrectNumber, !Task.isCancelled else { return }
        outstandingOperations += 1
        defer { outstandingOperations -= 1 }
        let operation = UUID()
        let requestedGenerations = registrationGenerations
        challengeOperation = operation
        isLoadingChallenge = true
        challengeStatus = nil
        defer
        {
            if challengeOperation == operation
            {
                challengeOperation = nil
                isLoadingChallenge = false
                presentNextPush()
            }
        }
        do
        {
            let retrieved = try await loadChallenges()
            guard challengeOperation == operation, !Task.isCancelled else { return }
            let sessions = retrieved.filter {
                requestedGenerations[$0.registrationId] == registrationGenerations[$0.registrationId]
                    && !submittedSessions.contains(challengeKey($0))
            }
            if automatically
            {
                receivePushSessions(sessions)
                if sessions.isEmpty { challengeStatus = .noPendingChallenge }
                return
            }
            guard let session = sessions.first else
            {
                challengeStatus = .noPendingChallenge
                return
            }
            let key = challengeKey(session)
            queuedSessions.removeAll { $0.key == key }
            challengePrompt = ChallengePrompt(session: session, key: key)
            receivedSessions.insert(key)
            for pending in sessions.dropFirst()
            {
                let pendingKey = challengeKey(pending)
                if receivedSessions.insert(pendingKey).inserted
                {
                    queuedSessions.append(ChallengePrompt(session: pending, key: pendingKey))
                }
            }
        }
        catch
        {
            guard challengeOperation == operation, !Task.isCancelled else { return }
            challengeStatus = .requestFailed
        }
    }

    func dismissChallenge()
    {
        challengePrompt = nil
        presentNextPush()
    }

    func acknowledgeIncorrectNumber()
    {
        guard challengeStatus == .incorrectNumber else { return }
        challengeStatus = nil
        presentNextPush()
    }

    func cancelAccountsRefresh()
    {
        // SwiftUI can dismantle the controller during a view update. Let the task publish cleanup when it returns.
        accountsRefresh?.task.cancel()
    }

    func cancelChallengeFlow()
    {
        cancelAccountsRefresh()
        accountsRefresh = nil
        challengePrompt = nil
        isLoadingChallenge = false
        // Navigation cancels discovery, not a submitted decision whose confirmed result still needs to be shown.
        if !isRespondingToChallenge
        {
            challengeOperation = nil
            if challengeStatus != .incorrectNumber { challengeStatus = nil }
        }
    }

    // Consume the prompt before scheduling work so dismissal and repeated taps cannot submit it twice.
    @discardableResult
    func respondToChallenge(id: UUID, approve: Bool, number: String) -> Task<Void, Never>?
    {
        guard canHandleChallenges, let prompt = challengePrompt, prompt.id == id, !isRespondingToChallenge else { return nil }
        guard !approve || !prompt.session.requiresNumberMatching || Self.isValidChallengeNumber(number) else
        {
            challengeStatus = .invalidNumber
            return nil
        }
        let submittedNumber = approve && prompt.session.requiresNumberMatching
            ? number.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let operation = UUID()
        challengeOperation = operation
        challengePrompt = nil
        challengeStatus = nil
        isRespondingToChallenge = true
        let requiresAppLock = self.requiresAppLock
        let task = Task { @MainActor in
            defer
            {
                if self.challengeResponse?.id == operation { self.challengeResponse = nil }
                if self.challengeOperation == operation
                {
                    self.challengeOperation = nil
                    self.isRespondingToChallenge = false
                    self.presentNextPush()
                }
            }
            guard self.challengeOperation == operation, !Task.isCancelled else { return }
            let verifier = MSALMfaSampleAppLockVerifier(authenticate: self.authenticate)
            self.appLockVerifier = verifier
            do
            {
                self.submittedSessions.insert(prompt.key)
                let result = try await self.respond(
                    prompt.session, approve ? .approve(number: submittedNumber) : .deny,
                    .init(requiresAppLock: requiresAppLock, verifier: verifier)
                )
                guard self.challengeOperation == operation else { return }
                switch result
                {
                case .approved:
                    self.challengeStatus = approve ? .approved : .unexpectedResult
                case .denied:
                    if approve
                    {
                        self.challengeStatus = prompt.session.requiresNumberMatching ? .incorrectNumber : .unexpectedResult
                    }
                    else
                    {
                        self.challengeStatus = .denied
                    }
                }
            }
            catch _ where verifier.didFail
            {
                guard self.challengeOperation == operation, prompt.key == self.challengeKey(prompt.session) else { return }
                self.submittedSessions.remove(prompt.key)
                self.queuedSessions.insert(ChallengePrompt(session: prompt.session, key: prompt.key), at: 0)
            }
            catch let error as MSALNativeAuthMFAError
            {
                guard self.challengeOperation == operation, !Task.isCancelled else { return }
                if error.isInvalidCode && prompt.key == self.challengeKey(prompt.session)
                {
                    // Retry the same SDK session with a fresh alert presentation identity.
                    self.challengePrompt = ChallengePrompt(session: prompt.session, key: prompt.key)
                    self.challengeStatus = .invalidNumber
                    return
                }
                self.challengeStatus = .decisionFailed(
                    error.errorDescription ?? String(localized: "Unable to confirm your response.")
                )
            }
            catch
            {
                guard self.challengeOperation == operation, !Task.isCancelled else { return }
                self.challengeStatus = .decisionFailed(String(localized: "Unable to confirm your response."))
            }
        }
        challengeResponse = (operation, task)
        return task
    }

    static func canFinish(name: String, secret: String) -> Bool
    {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func registerQRCode(_ qrCode: String) async -> Bool
    {
        guard canStartRegistration else { return false }
        guard !qrCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else
        {
            validationError = .missingQRCode
            return false
        }
        return await register(source: .qrCode)
        {
            let operation = self.activeOperation
            _ = try await self.registerForPush()
            guard self.activeOperation == operation, !Task.isCancelled else { throw CancellationError() }
            return try await self.activate(
                MSALNativeAuthMFARegistrationParameters(qrCode: qrCode)
            )
        }
    }

    func finishManualEntry(name: String, secret: String) async -> Bool
    {
        guard canStartRegistration else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else
        {
            validationError = .missingName
            return false
        }
        guard !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else
        {
            validationError = .missingSecret
            return false
        }
        return await register(source: .manualEntry)
        {
            let operation = self.activeOperation
            _ = try await self.registerForPush()
            guard self.activeOperation == operation, !Task.isCancelled else { throw CancellationError() }
            return try await self.activate(
                MSALNativeAuthMFARegistrationParameters(activationCode: secret, activationURL: name)
            )
        }
    }

    func cancelRegistration()
    {
        activeOperation = nil
        isRegistering = false
        enrollmentPushBufferOwner = nil
        enrollmentPushes.removeAll()
        validationError = nil
    }

    private func register(
        source: MSALMfaSampleRegistration.Source,
        request: () async throws -> MSALNativeAuthMFARegistrationResult
    ) async -> Bool
    {
        guard !isRegistering, !Task.isCancelled else { return false }
        outstandingOperations += 1
        defer { outstandingOperations -= 1 }
        let operation = UUID()
        registrationRequestSequence += 1
        let requestSequence = registrationRequestSequence
        let requestedDeletionRevisions = registrationDeletionRevisions
        activeOperation = operation
        isRegistering = true
        enrollmentPushBufferOwner = operation
        enrollmentPushes.removeAll()
        validationError = nil

        defer
        {
            if activeOperation == operation
            {
                activeOperation = nil
                isRegistering = false
                enrollmentPushBufferOwner = nil
                enrollmentPushes.removeAll()
                presentNextPush()
            }
        }
        do
        {
            let result = try await request()
            // A newer attempt alone does not supersede confirmed state; it may still fail.
            guard requestedDeletionRevisions[result.registrationId] == registrationDeletionRevisions[result.registrationId],
                  requestSequence > (confirmedRegistrationRequests[result.registrationId] ?? 0) else { return false }
            guard !result.registrationId.isEmpty, !result.accountName.isEmpty else
            {
                if activeOperation == operation, !Task.isCancelled { validationError = .unexpectedResult }
                return false
            }
            let registration = MSALMfaSampleRegistration(
                id: result.registrationId, name: result.accountName, username: result.username, source: source
            )
            confirmedRegistrationRequests[result.registrationId] = requestSequence
            invalidateRegistrationChallenges(result.registrationId)
            registrationRevision += 1
            if let index = registrations.firstIndex(where: { $0.id == result.registrationId })
            {
                registrations[index] = registration
            }
            else
            {
                registrations.append(registration)
            }
            guard activeOperation == operation, !Task.isCancelled else
            {
                presentNextPush()
                return false
            }
            enrollmentPushBufferOwner = nil
            let pushes = enrollmentPushes
            enrollmentPushes.removeAll()
            for push in pushes
            {
                guard activeOperation == operation, !Task.isCancelled else { return false }
                let originals = push.sessions.filter { $0.registrationId == result.registrationId }
                guard !originals.isEmpty else { continue }
                _ = await revalidatePush(push.payload, originals: originals, operation: operation)
            }
            await discoverAfterEnrollment(operation: operation)
            return activeOperation == operation && !Task.isCancelled
        }
        catch
        {
            guard activeOperation == operation, !Task.isCancelled else { return false }
            if let failure = error as? MSALMfaSamplePushRegistration.Failure
            {
                validationError = .pushRegistration(failure)
            }
            else if let failure = error as? MSALNativeAuthMFAError
            {
                validationError = .mfaFailure(
                    failure.errorDescription ?? String(localized: "Unable to confirm enrollment. Check the account state before trying again.")
                )
            }
            else
            {
                validationError = .registrationFailed
            }
            return false
        }
    }
}
