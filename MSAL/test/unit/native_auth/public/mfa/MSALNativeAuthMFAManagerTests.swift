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
// furnished to do so, subject to the following conditions:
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

import XCTest
@testable import MSAL

private func captureMFAOperationError<Value: Sendable>(
    _ operation: @Sendable () async throws -> Value
) async -> Error? {
    do {
        _ = try await operation()
        return nil
    } catch {
        return error
    }
}

final class MSALNativeAuthMFAManagerTests: XCTestCase {
    private typealias Failure = MSALNativeAuthMFAError.Reason

    func testRegisteredAuthMethods_whenStored_shouldProjectMetadataAndCacheSnapshot() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.storage.state.withValue {
            $0.stored.pendingEnrollment = MSALNativeAuthMFAPendingEnrollment(id: UUID(), inputDigest: "pending", token: fixture.token)
        }
        let sut = fixture.makeManager()

        // Act
        let registrations = try await sut.registeredAuthMethods()
        let repeated = try await sut.registeredAuthMethods()

        // Assert
        XCTAssertEqual(registrations.count, 1)
        XCTAssertEqual(registrations.first?.registrationId, fixture.account.id)
        XCTAssertEqual(registrations.first?.accountName, fixture.account.name)
        XCTAssertEqual(registrations.first?.username, fixture.account.username)
        XCTAssertEqual(repeated.count, 1)
        XCTAssertEqual(fixture.storage.state.snapshot.loadCount, 1)
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertTrue(fixture.sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(fixture.graph.state.snapshot.accounts.isEmpty)
        XCTAssertEqual(fixture.device.snapshot.calls, 0)
    }

    func testRegisteredAuthMethods_whenClientUnavailable_shouldFailBeforeDependencyCalls() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.sas.state.withValue { $0.isImplemented = false }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError { try await sut.registeredAuthMethods() }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertTrue(failure.isGeneralError)
        XCTAssertEqual(failure.reason, .sasClientUnavailable)
        XCTAssertEqual(fixture.storage.state.snapshot.loadCount, 0)
        XCTAssertTrue(fixture.sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(fixture.graph.state.snapshot.accounts.isEmpty)
        XCTAssertTrue(fixture.provider.state.snapshot.requests.isEmpty)
    }

    func testRegisteredAuthMethods_whenStorageThrowsUnknownError_shouldSanitizeAndCorrelateFailures() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.storage.state.withValue {
            $0.loadError = NSError(domain: "unit-test-private-domain", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "unit-test-sensitive-details"
            ])
        }
        let sut = fixture.makeManager()

        // Act
        let first = await captureMFAOperationError { try await sut.registeredAuthMethods() }
        let second = await captureMFAOperationError { try await sut.registeredAuthMethods() }

        // Assert
        let firstError = try XCTUnwrap(first as? MSALNativeAuthMFAError)
        let secondError = try XCTUnwrap(second as? MSALNativeAuthMFAError)
        XCTAssertTrue(firstError.isGeneralError)
        XCTAssertNil(firstError.reason)
        XCTAssertEqual(firstError.errorDescription, "Unable to complete the MFA operation.")
        XCTAssertNotEqual(firstError.correlationId, secondError.correlationId)
        XCTAssertEqual(fixture.storage.state.snapshot.loadCount, 2)
        XCTAssertTrue(fixture.sas.state.snapshot.calls.isEmpty)
    }

    func testRegisteredAuthMethods_whenTaskCancelled_shouldPropagateCancellationBeforeStorage() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()

        // Act
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await captureMFAOperationError { try await sut.registeredAuthMethods() }
        }
        let error = await operation.value

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(fixture.storage.state.snapshot.loadCount, 0)
        XCTAssertTrue(fixture.sas.state.snapshot.calls.isEmpty)
    }

    func testUpdatePushRegistration_whenNoAccounts_shouldPersistEncodedTokenWithoutNetwork() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.storage.state.withValue { $0.stored.accounts = [] }
        fixture.sas.state.withValue { $0.token = .success("replacement-token") }
        let data = Data([0x01, 0x02])
        let sut = fixture.makeManager()

        // Act
        try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual(fixture.storage.state.snapshot.stored.currentToken, "replacement-token")
        XCTAssertEqual(fixture.storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [.deviceToken(data, .sandbox)])
    }

    func testUpdatePushRegistration_whenTokenInvalid_shouldNotChangeStoredState() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.sas.state.withValue { $0.token = .failure(Failure.invalidDeviceToken) }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data(), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidDeviceToken)
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(fixture.storage.state.snapshot.stored.currentToken, fixture.token)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [.deviceToken(Data(), .production)])
    }

    func testUpdatePushRegistration_whenValidationArrives_shouldCompleteAccountsSequentially() async throws {
        // Arrange
        let fixture = try makeFixture()
        var second = fixture.account
        second.id = "registration-two"
        fixture.storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = fixture.makeManager()
        let statesAtStart = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAStoredState]>([])
        fixture.sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(fixture.validationPush(scenario: .tokenChange))
            $0.onStartTokenChange = { _ in
                let saved = fixture.storage.state.snapshot.stored
                statesAtStart.withValue { $0.append(saved) }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }
        let data = Data([0x03])

        // Act
        try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .production)

        // Assert
        let saved = fixture.storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.map(\.activatedToken), ["replacement-token", "replacement-token"])
        XCTAssertEqual(saved.previousToken, fixture.token)
        XCTAssertTrue(saved.tokenChangeAttempts?.isEmpty == true)
        let checkpoints = statesAtStart.snapshot
        XCTAssertEqual(checkpoints.count, 2)
        XCTAssertEqual(checkpoints.first?.tokenChangeAttempts?[fixture.account.id]?.token, "replacement-token")
        XCTAssertEqual(checkpoints.first?.accounts.first?.activatedToken, fixture.token)
        XCTAssertEqual(checkpoints.last?.tokenChangeAttempts?[second.id]?.token, "replacement-token")
        XCTAssertEqual(checkpoints.last?.accounts.last?.activatedToken, fixture.token)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .deviceToken(data, .production),
            .startTokenChange(fixture.account.id, "replacement-token", .production, fixture.endpoint),
            .notification,
            .completeTokenChange(fixture.account.id, "replacement-token", 7, fixture.endpoint),
            .startTokenChange(second.id, "replacement-token", .production, fixture.endpoint),
            .notification,
            .completeTokenChange(second.id, "replacement-token", 7, fixture.endpoint)
        ])
    }

    func testUpdatePushRegistration_whenOutcomeUnknown_shouldPersistMarkerAndBlockReplayAfterRestart() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .failure(Failure.transportFailure)
        }
        let sut = fixture.makeManager()

        // Act
        let first = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let restarted = fixture.makeManager()
        let retry = await captureMFAOperationError {
            try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual((retry as? MSALNativeAuthMFAError)?.reason, .outcomeUnknown)
        let saved = fixture.storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.first?.activatedToken, fixture.token)
        XCTAssertEqual(saved.tokenChangeAttempts?[fixture.account.id]?.token, "replacement-token")
        XCTAssertEqual(fixture.sas.state.snapshot.calls.filter {
            if case .startTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenCancelled_shouldAcceptDelayedValidationWithoutWaiter() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .failure(CancellationError())
            $0.completeTokenChange = .success(())
            $0.notification = .success(fixture.validationPush(scenario: .tokenChange))
        }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let sessions = try await sut.handlePushNotification(payload: [:])

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(fixture.storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertTrue(fixture.storage.state.snapshot.stored.tokenChangeAttempts?.isEmpty == true)
    }

    func testRegisterAuthMethod_whenPushTokenMissing_shouldFailWithoutActivation() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.storage.state.withValue { $0.stored.currentToken = nil }
        fixture.sas.state.withValue { $0.input = .success(fixture.activation) }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: MSALNativeAuthMFARegistrationParameters(qrCode: "test-qr"))
        }

        // Assert
        XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isPushTokenMissing == true)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [.activationInput])
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(fixture.device.snapshot.calls, 0)
    }

    func testRegisterAuthMethod_whenValidationArrivesDuringActivation_shouldConfirmAndPersistRegistration() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.configureEnrollment()
        let sut = fixture.makeManager()
        let activationCheckpoint = MSALNativeAuthMFAMockState<MSALNativeAuthMFAPendingEnrollment?>(nil)
        fixture.sas.state.withValue {
            $0.onActivate = {
                let pending = fixture.storage.state.snapshot.stored.pendingEnrollment
                activationCheckpoint.withValue { $0 = pending }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }

        // Act
        let result = try await sut.registerAuthMethod(
            registrationParameters: MSALNativeAuthMFARegistrationParameters(qrCode: "test-qr")
        )

        // Assert
        XCTAssertEqual(result.registrationId, fixture.account.id)
        XCTAssertEqual(result.username, fixture.account.username)
        XCTAssertEqual(fixture.device.snapshot.calls, 1)
        XCTAssertNotNil(activationCheckpoint.snapshot)
        XCTAssertNil(activationCheckpoint.snapshot?.activation)
        XCTAssertEqual(fixture.sas.state.snapshot.registrationInputs.first?.qrCode, "test-qr")
        let saved = fixture.storage.state.snapshot
        XCTAssertNil(saved.stored.pendingEnrollment)
        XCTAssertEqual(saved.stored.accounts.first?.secret, fixture.account.secret)
        XCTAssertEqual(saved.stored.accounts.first?.activatedToken, fixture.token)
        XCTAssertTrue(saved.saveAttempts.contains { $0.pendingEnrollment?.confirming == true })
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .activationInput, .activate(fixture.activation, fixture.token, "Unit Test Device"), .notification,
            .validate(fixture.guid, fixture.token, fixture.endpoint), .confirm("unit-test-confirmation", fixture.endpoint)
        ])
    }

    func testRegisterAuthMethod_whenActivationRejected_shouldRemovePendingEnrollment() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.configureEnrollment()
        fixture.sas.state.withValue { $0.activation = .failure(Failure.enrollmentRejected(code: "Rejected")) }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: MSALNativeAuthMFARegistrationParameters(qrCode: "test-qr"))
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .enrollmentRejected(code: "Rejected"))
        XCTAssertNil(fixture.storage.state.snapshot.stored.pendingEnrollment)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .activationInput, .activate(fixture.activation, fixture.token, "Unit Test Device")
        ])
    }

    func testRegisterAuthMethod_whenConfirmationOutcomeUnknown_shouldBlockRetryWithoutReactivation() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.configureEnrollment()
        let sut = fixture.makeManager()
        fixture.sas.state.withValue {
            $0.confirmation = .failure(Failure.transportFailure)
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: [:]) }
        }
        let parameters = MSALNativeAuthMFARegistrationParameters(qrCode: "test-qr")

        // Act
        let first = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: parameters) }
        let restarted = fixture.makeManager()
        let retry = await captureMFAOperationError { try await restarted.registerAuthMethod(registrationParameters: parameters) }

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual((retry as? MSALNativeAuthMFAError)?.reason, .outcomeUnknown)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.pendingEnrollment?.confirming == true)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.filter {
            if case .confirm = $0 { return true }
            return false
        }.count, 1)
        XCTAssertEqual(fixture.device.snapshot.calls, 1)
    }

    func testRegisterAuthMethod_whenConfirmationRejected_shouldResumeSavedValidationOnRetry() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.configureEnrollment()
        let sut = fixture.makeManager()
        fixture.sas.state.withValue {
            $0.confirmation = .failure(Failure.enrollmentRejected(code: "Rejected"))
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: [:]) }
        }
        let parameters = MSALNativeAuthMFARegistrationParameters(qrCode: "test-qr")

        // Act
        let first = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: parameters) }
        let pending = fixture.storage.state.snapshot.stored.pendingEnrollment
        fixture.sas.state.withValue { $0.confirmation = .success(fixture.account.id) }
        let restarted = fixture.makeManager()
        let result = try await restarted.registerAuthMethod(registrationParameters: parameters)

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .enrollmentRejected(code: "Rejected"))
        XCTAssertFalse(try XCTUnwrap(pending).confirming)
        XCTAssertNotNil(pending?.validation)
        XCTAssertEqual(result.registrationId, fixture.account.id)
        XCTAssertNil(fixture.storage.state.snapshot.stored.pendingEnrollment)
        XCTAssertEqual(fixture.device.snapshot.calls, 1)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.filter {
            if case .activate = $0 { return true }
            return false
        }.count, 1)
    }

    @MainActor
    func testHandlePushNotification_whenUnrelated_shouldReturnNoSessionsWithoutNetworkOrWrites() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.sas.state.withValue { $0.notification = .success(nil) }
        let sut = fixture.makeManager()
        let marker = NSObject()
        let payload: [AnyHashable: Any] = ["unrelated": marker]

        // Act
        let sessions = try await sut.handlePushNotification(payload: payload)

        // Assert
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertTrue(payload["unrelated"] as? NSObject === marker)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [.notification])
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testHandlePushNotification_whenChallengeValid_shouldPersistRoutingAndReuseSession() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.sas.state.withValue {
            $0.notification = .success(.authentication(guid: fixture.guid, endpoint: fixture.endpoint))
            $0.authentications = [.success(fixture.challenge())]
        }
        let sut = fixture.makeManager()

        // Act
        let first = try await sut.handlePushNotification(payload: [:])
        let second = try await sut.handlePushNotification(payload: [:])

        // Assert
        let session = try XCTUnwrap(first.first)
        XCTAssertTrue(session === second.first)
        XCTAssertEqual(session.registrationId, fixture.account.id)
        let saved = try XCTUnwrap(fixture.storage.state.snapshot.stored.accounts.first)
        XCTAssertEqual(saved.replicationScope, "test-scope")
        XCTAssertEqual(saved.routingHint, "test-route")
        XCTAssertEqual(saved.countryCode, "US")
        XCTAssertEqual(saved.dosPreventer, "updated-test-dos")
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .notification, .authentication(fixture.guid, fixture.token, nil, nil, fixture.endpoint), .notification
        ])
    }

    func testHandlePushNotification_whenIdentityOrPolicyInvalid_shouldNotPersistOrExposeSession() async throws {
        // Arrange
        let fixture = try makeFixture()
        let cases: [(MSALNativeAuthSASAuthenticationResult, Failure)] = [
            (fixture.challenge(tenantId: "different-tenant"), .unknownAccount),
            (fixture.challenge(policySupported: false), .unsupportedPolicy),
            (fixture.challenge(guid: "different-guid"), .invalidResponse)
        ]
        fixture.sas.state.withValue {
            $0.notification = .success(.authentication(guid: fixture.guid, endpoint: fixture.endpoint))
            $0.authentications = cases.map { .success($0.0) }
        }
        let sut = fixture.makeManager()

        // Act
        var errors: [Error?] = []
        for _ in cases {
            errors.append(await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) })
        }

        // Assert
        XCTAssertEqual(errors.compactMap { ($0 as? MSALNativeAuthMFAError)?.reason }, cases.map { $0.1 })
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(fixture.storage.state.snapshot.stored.accounts.first?.replicationScope, "")
    }

    func testPullPendingNotifications_whenDuplicateDiscovery_shouldFetchOnceAndDeduplicateSessions() async throws {
        // Arrange
        let fixture = try makeFixture()
        var second = fixture.account
        second.id = "registration-two"
        fixture.storage.state.withValue {
            $0.stored.accounts.append(second)
            $0.stored.previousToken = "previous-token"
        }
        fixture.sas.state.withValue {
            $0.discoveries = [.success(fixture.pending), .success(fixture.pending)]
            $0.authentications = [.success(fixture.challenge())]
        }
        let sut = fixture.makeManager()

        // Act
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sessions.map(\.guid), [fixture.guid])
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .discover(fixture.account.id, "previous-token", fixture.endpoint),
            .authentication(fixture.guid, fixture.token, fixture.account.id, 7, fixture.endpoint),
            .discover(second.id, "previous-token", fixture.endpoint)
        ])
    }

    func testPullPendingNotifications_whenLaterAccountFails_shouldThrowInsteadOfReturningPartialResults() async throws {
        // Arrange
        let fixture = try makeFixture()
        var second = fixture.account
        second.id = "registration-two"
        fixture.storage.state.withValue { $0.stored.accounts.append(second) }
        fixture.sas.state.withValue {
            $0.discoveries = [.success(fixture.pending), .failure(Failure.transportFailure)]
            $0.authentications = [.success(fixture.challenge())]
        }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.last, .discover(second.id, nil, fixture.endpoint))
    }

    func testRespond_whenApproved_shouldPersistReplayGuardBeforeSendingAndRejectSecondDecision() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut)
        let replayGuardAtSend = MSALNativeAuthMFAMockState(false)
        fixture.sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                let blocked = fixture.storage.state.snapshot.stored.completedSessionIds.contains(fixture.guid)
                replayGuardAtSend.withValue { $0 = blocked }
            }
        }

        // Act
        let decision = try await sut.respond(authSession: session, action: .approve(number: nil))
        let retry = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }

        // Assert
        XCTAssertEqual(decision, .approved)
        XCTAssertTrue(replayGuardAtSend.snapshot)
        XCTAssertTrue((retry as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.last, .decision(fixture.guid, true, fixture.serverContext))
        XCTAssertEqual(fixture.storage.state.snapshot.stored.completedSessionIds, [fixture.guid])
    }

    func testRespond_whenMatchingNumberMalformed_shouldAllowCorrectionWithoutSubmittingInvalidInput() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut, requiresNumberMatching: true)
        fixture.sas.state.withValue { $0.pin = .success(()) }
        let invalid: [String?] = [nil, "", "1a", "12345678901", "\u{FF11}\u{FF12}"]

        // Act
        var errors: [Error?] = []
        for number in invalid {
            errors.append(await captureMFAOperationError {
                try await sut.respond(authSession: session, action: .approve(number: number))
            })
        }
        let decision = try await sut.respond(authSession: session, action: .approve(number: "42"))

        // Assert
        XCTAssertEqual(errors.count, invalid.count)
        XCTAssertTrue(errors.allSatisfy { ($0 as? MSALNativeAuthMFAError)?.isInvalidCode == true })
        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .notification, .authentication(fixture.guid, fixture.token, nil, nil, fixture.endpoint),
            .pin(fixture.guid, "42", fixture.serverContext)
        ])
    }

    func testRespond_whenDenyingNumberMatchingChallenge_shouldSendDenialWithoutPinValidation() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut, requiresNumberMatching: true)
        fixture.sas.state.withValue { $0.decision = .success(()) }

        // Act
        let decision = try await sut.respond(authSession: session, action: .deny)

        // Assert
        XCTAssertEqual(decision, .denied)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.last, .decision(fixture.guid, false, fixture.serverContext))
        XCTAssertFalse(fixture.sas.state.snapshot.calls.contains {
            if case .pin = $0 { return true }
            return false
        })
    }

    func testRespond_whenSessionReconstructed_shouldRejectItWithoutSending() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()
        let original = try await fixture.makeSession(manager: sut)
        let reconstructed = MSALNativeAuthMFAAuthSession(
            guid: original.guid, registrationId: original.registrationId,
            accountName: original.accountName, username: original.username, requiresNumberMatching: original.requiresNumberMatching
        )
        let callCount = fixture.sas.state.snapshot.calls.count

        // Act
        let error = await captureMFAOperationError { try await sut.respond(authSession: reconstructed, action: .deny) }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.count, callCount)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.completedSessionIds.isEmpty)
    }

    func testRespond_whenTransportFails_shouldKeepReplayProtectionAfterRestart() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut)
        fixture.sas.state.withValue { $0.decision = .failure(Failure.transportFailure) }

        // Act
        let submission = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        let restarted = fixture.makeManager()
        let replay = await captureMFAOperationError { try await restarted.handlePushNotification(payload: [:]) }

        // Assert
        XCTAssertEqual((submission as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertTrue((replay as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.completedSessionIds.contains(fixture.guid))
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .notification, .authentication(fixture.guid, fixture.token, nil, nil, fixture.endpoint),
            .decision(fixture.guid, false, fixture.serverContext), .notification
        ])
    }

    func testRespond_whenReplayGuardSaveFails_shouldNotSendAndShouldRetainUsableSession() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut)
        fixture.storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }
        fixture.sas.state.withValue { $0.decision = .success(()) }

        // Act
        let first = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        let callsAfterFailure = fixture.sas.state.snapshot.calls
        fixture.storage.state.withValue { $0.saveError = nil }
        let retry = try await sut.respond(authSession: session, action: .deny)

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual(callsAfterFailure, [
            .notification, .authentication(fixture.guid, fixture.token, nil, nil, fixture.endpoint)
        ])
        XCTAssertEqual(retry, .denied)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.last, .decision(fixture.guid, false, fixture.serverContext))
    }

    func testDeleteAuthMethod_whenSuccessful_shouldForwardProviderResultAndRemoveOnlySelectedRegistration() async throws {
        // Arrange
        let fixture = try makeFixture()
        let tokenResult = fixture.configureDeletion()
        var second = fixture.account
        second.id = "registration-two"
        fixture.storage.state.withValue {
            $0.stored.accounts.append(second)
            $0.stored.completedSessionIds = ["already-completed"]
            $0.stored.tokenChangeAttempts = [
                fixture.account.id: MSALNativeAuthMFATokenChangeAttempt(id: UUID(), token: "pending-one"),
                second.id: MSALNativeAuthMFATokenChangeAttempt(id: UUID(), token: "pending-two")
            ]
        }
        let sut = fixture.makeManager()

        // Act
        try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)

        // Assert
        let saved = fixture.storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.map(\.id), [second.id])
        XCTAssertEqual(saved.currentToken, fixture.token)
        XCTAssertEqual(saved.completedSessionIds, ["already-completed"])
        XCTAssertNil(saved.tokenChangeAttempts?[fixture.account.id])
        XCTAssertNotNil(saved.tokenChangeAttempts?[second.id])
        XCTAssertEqual(fixture.graph.state.snapshot.accounts.map(\.id), [fixture.account.id])
        XCTAssertTrue(fixture.provider.state.snapshot.requests.first === fixture.graph.state.snapshot.parameters)
        XCTAssertTrue(fixture.graph.state.snapshot.tokens.first === tokenResult)
        XCTAssertTrue(fixture.sas.state.snapshot.calls.isEmpty)
    }

    func testDeleteAuthMethod_whenRegistrationMissing_shouldNotCreateRequestOrAcquireToken() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: "unknown-registration", tokenProvider: fixture.provider)
        }

        // Assert
        XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isRegistrationNotFound == true)
        XCTAssertTrue(fixture.graph.state.snapshot.accounts.isEmpty)
        XCTAssertTrue(fixture.provider.state.snapshot.requests.isEmpty)
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenRequestCreationFails_shouldNotAcquireTokenOrRemoveAccount() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.graph.state.withValue { $0.creationError = Failure.unsupportedDeletionCloud }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unsupportedDeletionCloud)
        XCTAssertTrue(fixture.provider.state.snapshot.requests.isEmpty)
        XCTAssertTrue(fixture.graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(fixture.storage.state.snapshot.stored.accounts.map(\.id), [fixture.account.id])
    }

    func testDeleteAuthMethod_whenProviderThrows_shouldPropagateSameErrorWithoutSending() async throws {
        // Arrange
        let fixture = try makeFixture()
        let expected = NSError(domain: "unit-test-provider", code: 123, userInfo: [NSLocalizedDescriptionKey: "Provider failure"])
        fixture.provider.state.withValue { $0.result = .failure(expected) }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)
        }

        // Assert
        let received = try XCTUnwrap(error)
        XCTAssertTrue((received as NSError) === expected)
        XCTAssertFalse(received is MSALNativeAuthMFAError)
        XCTAssertEqual(fixture.provider.state.snapshot.requests.count, 1)
        XCTAssertTrue(fixture.graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenRequestFails_shouldClassifyWithoutRemovingAccount() async throws {
        // Arrange
        let reasons: [Failure] = [.invalidDeletionToken, .deletionAccountMismatch, .httpFailure(statusCode: 500)]
        var errors: [Error?] = []
        var remainingIds: [[String]] = []
        var saveCounts: [Int] = []
        let fixtures = try reasons.map { reason -> MSALNativeAuthMFAManagerFixture in
            let fixture = try makeFixture()
            _ = fixture.configureDeletion()
            fixture.graph.state.withValue { $0.result = .failure(reason) }
            return fixture
        }

        // Act
        for fixture in fixtures {
            let sut = fixture.makeManager()
            let error = await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)
            }
            errors.append(error)
            remainingIds.append(fixture.storage.state.snapshot.stored.accounts.map(\.id))
            saveCounts.append(fixture.storage.state.snapshot.saveAttempts.count)
        }

        // Assert
        let received = try errors.map { try XCTUnwrap($0 as? MSALNativeAuthMFAError) }
        XCTAssertEqual(received.compactMap(\.reason), reasons)
        XCTAssertEqual(received.map(\.isUserSignedInWithMismatchedAccount), [false, true, false])
        XCTAssertEqual(received.map(\.isGeneralError), [true, false, true])
        XCTAssertEqual(remainingIds, fixtures.map { [$0.account.id] })
        XCTAssertEqual(saveCounts, [0, 0, 0])
    }

    func testDeleteAuthMethod_whenLocalCleanupFails_shouldInvalidateSessionAndRetryCleanupWithoutGraph() async throws {
        // Arrange
        let fixture = try makeFixture()
        _ = fixture.configureDeletion()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut)
        fixture.storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }

        // Act
        let deletionError = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)
        }
        let decisionError = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        fixture.storage.state.withValue { $0.saveError = nil }
        try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)

        // Assert
        XCTAssertEqual((deletionError as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual((decisionError as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(fixture.provider.state.snapshot.requests.count, 1)
        XCTAssertEqual(fixture.graph.state.snapshot.accounts.count, 1)
        XCTAssertEqual(fixture.graph.state.snapshot.tokens.count, 1)
    }

    func testDeleteAuthMethod_whenDecisionIsSubmitting_shouldRejectDeletionAfterTokenAcquisition() async throws {
        // Arrange
        let fixture = try makeFixture()
        _ = fixture.configureDeletion()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut)
        let nestedError = MSALNativeAuthMFAMockState<Error?>(nil)
        fixture.sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                let error = await captureMFAOperationError {
                    try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)
                }
                nestedError.withValue { $0 = error }
            }
        }

        // Act
        let decision = try await sut.respond(authSession: session, action: .deny)

        // Assert
        XCTAssertEqual(decision, .denied)
        XCTAssertEqual((nestedError.snapshot as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(fixture.provider.state.snapshot.requests.count, 1)
        XCTAssertTrue(fixture.graph.state.snapshot.tokens.isEmpty)
        XCTAssertEqual(fixture.storage.state.snapshot.stored.accounts.map(\.id), [fixture.account.id])
    }

    func testHandlePushNotification_whenRegistrationDeletedDuringFetch_shouldRejectStaleResponse() async throws {
        // Arrange
        let fixture = try makeFixture()
        _ = fixture.configureDeletion()
        let sut = fixture.makeManager()
        fixture.sas.state.withValue {
            $0.notification = .success(.authentication(guid: fixture.guid, endpoint: fixture.endpoint))
            $0.authentications = [.success(fixture.challenge())]
            $0.onAuthentication = {
                try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)
            }
        }

        // Act
        let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(fixture.storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(fixture.graph.state.snapshot.tokens.count, 1)
    }

    func testRespond_whenDeletionIsSubmitted_shouldBlockDecisionUntilCleanup() async throws {
        // Arrange
        let fixture = try makeFixture()
        _ = fixture.configureDeletion()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut)
        let nestedError = MSALNativeAuthMFAMockState<Error?>(nil)
        fixture.graph.state.withValue {
            $0.onSend = {
                let error = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
                nestedError.withValue { $0 = error }
            }
        }

        // Act
        try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)

        // Assert
        XCTAssertEqual((nestedError.snapshot as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.completedSessionIds.isEmpty)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .notification, .authentication(fixture.guid, fixture.token, nil, nil, fixture.endpoint)
        ])
    }

    func testRegisterAuthMethod_whenValidationIdentityMismatches_shouldClearValidationWithoutConfirming() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.configureEnrollment()
        let sut = fixture.makeManager()
        fixture.sas.state.withValue {
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: "different@example.test", accountName: "Other account", groupKey: "other-group", dosPreventer: "test-dos"
            ))
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: [:]) }
        }

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: MSALNativeAuthMFARegistrationParameters(qrCode: "test-qr"))
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        let pending = try XCTUnwrap(fixture.storage.state.snapshot.stored.pendingEnrollment)
        XCTAssertNotNil(pending.activation)
        XCTAssertNil(pending.validation)
        XCTAssertNil(pending.validationEndpoint)
        XCTAssertFalse(pending.confirming)
        XCTAssertFalse(fixture.sas.state.snapshot.calls.contains {
            if case .confirm = $0 { return true }
            return false
        })
    }

    func testUpdatePushRegistration_whenValidationTenantMismatches_shouldRejectPushWithoutLosingPendingAttempt() async throws {
        // Arrange
        let fixture = try makeFixture()
        let sut = fixture.makeManager()
        let rejectedPush = MSALNativeAuthMFAMockState<Error?>(nil)
        fixture.sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                fixture.sas.state.withValue {
                    $0.notification = .success(fixture.validationPush(scenario: .tokenChange, tenantId: "different-tenant"))
                }
                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
                rejectedPush.withValue { $0 = error }
                fixture.sas.state.withValue { $0.notification = .success(fixture.validationPush(scenario: .tokenChange)) }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual((rejectedPush.snapshot as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(fixture.storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertTrue(fixture.storage.state.snapshot.stored.tokenChangeAttempts?.isEmpty == true)
        XCTAssertEqual(fixture.sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testRegisteredAuthMethodsAndPull_whenNoAccounts_shouldReturnEmptyWithoutNetwork() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.storage.state.withValue { $0.stored.accounts = [] }
        let sut = fixture.makeManager()

        // Act
        let registrations = try await sut.registeredAuthMethods()
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertTrue(registrations.isEmpty)
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertTrue(fixture.sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testPullPendingNotifications_whenReplicationScopeKnown_shouldDiscoverAndCacheEndpointMap() async throws {
        // Arrange
        let fixture = try makeFixture()
        let routed = try XCTUnwrap(URL(string: "https://routed.example.test/validation"))
        fixture.storage.state.withValue { $0.stored.accounts[0].replicationScope = "test-scope" }
        fixture.sas.state.withValue {
            $0.endpoints = .success(MSALNativeAuthSASEndpoints(
                defaultURL: fixture.endpoint.absoluteString, endpoints: ["test-scope": routed.absoluteString]
            ))
            $0.endpoint = .success(routed)
            $0.discoveries = [.success(nil), .success(nil)]
        }
        let sut = fixture.makeManager()

        // Act
        let first = try await sut.pullPendingNotifications()
        let second = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertTrue(first.isEmpty)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [
            .endpoints(fixture.endpoint), .endpoint("test-scope"), .discover(fixture.account.id, nil, routed),
            .endpoint("test-scope"), .discover(fixture.account.id, nil, routed)
        ])
    }

    func testRegisterAuthMethod_whenDeviceMetadataMissing_shouldFailBeforeSavingOrActivating() async throws {
        // Arrange
        let fixture = try makeFixture()
        fixture.configureEnrollment()
        fixture.device.withValue { $0.name = nil }
        let sut = fixture.makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: MSALNativeAuthMFARegistrationParameters(qrCode: "test-qr"))
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertEqual(fixture.device.snapshot.calls, 1)
        XCTAssertEqual(fixture.sas.state.snapshot.calls, [.activationInput])
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenTokenAcquisitionSuspends_shouldAllowDecisionBeforeGraphSubmission() async throws {
        // Arrange
        let fixture = try makeFixture()
        _ = fixture.configureDeletion()
        let sut = fixture.makeManager()
        let session = try await fixture.makeSession(manager: sut)
        let nestedDecision = MSALNativeAuthMFAMockState<MSALNativeAuthMFADecision?>(nil)
        fixture.sas.state.withValue { $0.decision = .success(()) }
        fixture.provider.state.withValue {
            $0.onAcquire = {
                let decision = try await sut.respond(authSession: session, action: .deny)
                nestedDecision.withValue { $0 = decision }
            }
        }

        // Act
        try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)

        // Assert
        XCTAssertEqual(nestedDecision.snapshot, .denied)
        XCTAssertEqual(fixture.graph.state.snapshot.tokens.count, 1)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertTrue(fixture.storage.state.snapshot.stored.completedSessionIds.contains(fixture.guid))
    }

    func testDeleteAuthMethod_whenCancelledAfterTokenAcquisition_shouldNotSendGraphRequest() async throws {
        // Arrange
        let fixture = try makeFixture()
        _ = fixture.configureDeletion()
        fixture.provider.state.withValue {
            $0.onAcquire = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let sut = fixture.makeManager()

        // Act
        let operation = Task {
            await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: fixture.account.id, tokenProvider: fixture.provider)
            }
        }
        let error = await operation.value

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(fixture.provider.state.snapshot.requests.count, 1)
        XCTAssertTrue(fixture.graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(fixture.storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(fixture.storage.state.snapshot.stored.accounts.map(\.id), [fixture.account.id])
    }

    private func makeFixture() throws -> MSALNativeAuthMFAManagerFixture {
        let fixture = try MSALNativeAuthMFAManagerFixture()
        addTeardownBlock {
            fixture.sas.state.withValue {
                $0.onActivate = nil
                $0.onStartTokenChange = nil
                $0.onAuthentication = nil
                $0.onDecision = nil
            }
            fixture.graph.state.withValue { $0.onSend = nil }
            fixture.provider.state.withValue { $0.onAcquire = nil }
        }
        return fixture
    }
}
