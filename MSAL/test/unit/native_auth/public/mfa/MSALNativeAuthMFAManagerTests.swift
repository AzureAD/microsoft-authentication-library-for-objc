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

    private struct DeviceMetadata: Sendable {
        var name: String? = "Unit Test Device"
        var calls = 0
    }

    private var sas: MSALNativeAuthMFASASClientMock?
    private var storage: MSALNativeAuthMFAStorageMock?
    private var graph: MSALNativeAuthMFAGraphRequestFactoryMock?
    private var provider: MSALNativeAuthMFATokenProviderMock?
    private var device: MSALNativeAuthMFAMockState<DeviceMetadata>?
    private var account: MSALNativeAuthMFAAccountRecord?
    private var endpoint: URL?
    private let guid = "11111111-2222-3333-4444-555555555555"
    private let token = "unit-test-apns-token"
    private let serverContext = Data("unit-test-context".utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let endpoint = try XCTUnwrap(URL(string: "https://sas.example.test/validation"))
        let account = MSALNativeAuthMFAAccountRecord(
            phoneAppDetailId: "registration-one", name: "Test account", username: "user@example.test",
            secret: "unit-test-secret", groupKey: "unit-test-group",
            tenantId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            objectId: "11111111-aaaa-bbbb-cccc-222222222222",
            endpoint: endpoint, replicationScope: "", routingHint: "", countryCode: "",
            activatedToken: token, dosPreventer: "unit-test-dos"
        )
        self.endpoint = endpoint
        self.account = account
        sas = MSALNativeAuthMFASASClientMock()
        storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
        graph = MSALNativeAuthMFAGraphRequestFactoryMock(parameters: MSALTokenProviderParameters(
            authorityURL: try XCTUnwrap(URL(string: "https://login.example.test/tenant")),
            scopes: ["unit-test-graph-scope"],
            tenantId: account.tenantId, objectId: account.objectId
        ))
        provider = MSALNativeAuthMFATokenProviderMock()
        device = MSALNativeAuthMFAMockState(DeviceMetadata())
    }

    override func tearDownWithError() throws {
        // Break cycles from callbacks that retain the manager or another mock.
        sas?.state.withValue {
            $0.onActivate = nil
            $0.onConfirmActivation = nil
            $0.onValidateDeviceToken = nil
            $0.onStartTokenChange = nil
            $0.onCompleteTokenChange = nil
            $0.onAuthentication = nil
            $0.onDecision = nil
        }
        graph?.state.withValue { $0.onSend = nil }
        provider?.state.withValue { $0.onAcquire = nil }
        sas = nil
        storage = nil
        graph = nil
        provider = nil
        device = nil
        account = nil
        endpoint = nil
        try super.tearDownWithError()
    }

    func testAccountRecord_whenDecodingExistingStorage_shouldPreserveIDKeyOnRoundTrip() throws {
        let legacyRecord: [String: String] = [
            "id": "registration-one", "name": "Test account", "username": "user@example.test",
            "secret": "unit-test-secret", "groupKey": "unit-test-group",
            "tenantId": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "objectId": "11111111-aaaa-bbbb-cccc-222222222222",
            "endpoint": "https://sas.example.test/validation",
            "replicationScope": "", "routingHint": "", "countryCode": "",
            "activatedToken": "unit-test-apns-token", "dosPreventer": "unit-test-dos"
        ]
        let data = try JSONSerialization.data(withJSONObject: legacyRecord)

        let decoded = try JSONDecoder().decode(MSALNativeAuthMFAAccountRecord.self, from: data)
        let encoded = try JSONEncoder().encode(decoded)
        let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: String])

        XCTAssertEqual(decoded.phoneAppDetailId, "registration-one")
        XCTAssertEqual(roundTrip, legacyRecord)
        XCTAssertNil(roundTrip["phoneAppDetailId"])
    }

    func testTokenStorage_whenDecodingOldSnapshot_shouldNotPromoteObservedTokenOrAttemptHistory() throws {
        let account = try XCTUnwrap(self.account)
        let accountJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(account))
        let legacy: [String: Any] = [
            "accounts": [accountJSON],
            "currentToken": token,
            "previousToken": "ambiguous-account-predecessor",
            "tokenChangeAttempts": [account.phoneAppDetailId: ["id": UUID().uuidString, "token": "unconfirmed"]],
            "completedSessionIds": ["old-decision"]
        ]
        let decoded = try JSONDecoder().decode(
            MSALNativeAuthMFAStoredState.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertEqual(decoded.accounts, [account])
        XCTAssertNil(decoded.activatedToken)
        XCTAssertNil(decoded.previousToken)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        for key in ["currentToken", "previousToken", "tokenChangeAttempts", "completedSessionIds"] {
            XCTAssertNil(encoded[key])
        }
    }

    func testAccountRecord_whenLegacyTokenMissingOrNull_shouldDecodeEmptyToken() throws {
        let account = try XCTUnwrap(self.account)
        var accountJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
        for missing in [true, false] {
            if missing {
                accountJSON.removeValue(forKey: "activatedToken")
            } else {
                accountJSON["activatedToken"] = NSNull()
            }
            let decoded = try JSONDecoder().decode(
                MSALNativeAuthMFAAccountRecord.self, from: JSONSerialization.data(withJSONObject: accountJSON)
            )
            XCTAssertTrue(decoded.activatedToken.isEmpty)
            XCTAssertEqual(decoded.phoneAppDetailId, account.phoneAppDetailId)
        }
    }

    func testTokenStorage_whenDecodingGlobalHistory_shouldRequireNonemptyActivatedToken() throws {
        for activatedToken in ["", token] {
            let snapshot: [String: Any] = [
                "accounts": [],
                "activatedToken": activatedToken,
                "previousToken": "previous"
            ]
            let decoded = try JSONDecoder().decode(
                MSALNativeAuthMFAStoredState.self, from: JSONSerialization.data(withJSONObject: snapshot)
            )
            XCTAssertEqual(decoded.activatedToken, activatedToken.isEmpty ? nil : token)
            XCTAssertEqual(decoded.previousToken, activatedToken.isEmpty ? nil : "previous")
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
            XCTAssertEqual(encoded["activatedToken"] as? String, decoded.activatedToken)
            XCTAssertEqual(encoded["previousToken"] as? String, decoded.previousToken)
        }
    }

    func testTokenStorage_whenAccountTokenMissing_shouldDecodeAndMigrateWithoutNetwork() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var accountJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
        for missing in [true, false] {
            if missing {
                accountJSON.removeValue(forKey: "activatedToken")
            } else {
                accountJSON["activatedToken"] = NSNull()
            }
            let decoded = try JSONDecoder().decode(
                MSALNativeAuthMFAAccountRecord.self, from: JSONSerialization.data(withJSONObject: accountJSON)
            )
            XCTAssertTrue(decoded.activatedToken.isEmpty)
            storage.state.withValue {
                $0.stored = MSALNativeAuthMFAStoredState(accounts: [decoded], activatedToken: token, previousToken: "previous")
            }
            sas.state.withValue { $0.token = .success(token) }
            let sut = try makeManager()
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, token)
            XCTAssertEqual(storage.state.snapshot.stored.previousToken, "previous")
        }
        XCTAssertFalse(sas.state.snapshot.calls.contains {
            if case .startTokenChange = $0 { return true }
            return false
        })
    }

    func testUpdatePushRegistration_whenEmptyAccountStartFails_shouldRetryV2AfterRestart() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = ""
            $0.stored.previousToken = "previous"
        }
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .failure(Failure.transportFailure)
        }
        let sut = try makeManager()
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, "previous")
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)

        let restarted = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
            )))
            $0.onStartTokenChange = { _ in
                _ = try await restarted.handlePushNotification(payload: [:])
            }
        }
        try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .deviceToken(Data([1]), .production),
            .startTokenChange(account.phoneAppDetailId, "replacement-token", .production, endpoint),
            .deviceToken(Data([1]), .production),
            .startTokenChange(account.phoneAppDetailId, "replacement-token", .production, endpoint),
            .notification,
            .completeTokenChange(account.phoneAppDetailId, "replacement-token", 7, endpoint)
        ])
    }

    func testTokenStorage_whenMissingTokenMigrationSaveFails_shouldReportStorageFailure() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = ""
            $0.saveError = Failure.storageFailure(status: -1)
        }
        sas.state.withValue { $0.token = .success(token) }
        let sut = try makeManager()
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertEqual(sas.state.snapshot.calls, [.deviceToken(Data([1]), .production)])
    }

    func testTokenStorage_whenNoAccounts_shouldRotateGlobalPairAndRetainEnvironmentIdentity() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored = MSALNativeAuthMFAStoredState() }
        let sut = try makeManager()
        sas.state.withValue { $0.token = .success("sb-apns2-01") }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)
        XCTAssertNil(storage.state.snapshot.stored.previousToken)
        sas.state.withValue { $0.token = .success("apns2-01") }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.activatedToken, "apns2-01")
        XCTAssertEqual(saved.previousToken, "sb-apns2-01")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 2)
        let decoded = try JSONDecoder().decode(MSALNativeAuthMFAStoredState.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded.activatedToken, "apns2-01")
        XCTAssertEqual(decoded.previousToken, "sb-apns2-01")
    }

    func testTokenStorage_whenGlobalChanges_shouldUpdateAllAccountsAndUseGlobalPredecessor() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        second.activatedToken = "target"
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = "older-account-token"
            $0.stored.accounts.append(second)
        }
        let sut = try makeManager()
        sas.state.withValue {
            $0.token = .success("target")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
            )))
            $0.onStartTokenChange = { _ in _ = try await sut.handlePushNotification(payload: [:]) }
        }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), ["target", "target"])
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testRegisteredAuthMethods_whenStored_shouldProjectMetadataAndCacheSnapshot() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let device = try XCTUnwrap(self.device)
        let account = try XCTUnwrap(self.account)
        let token = self.token
        storage.state.withValue {
            $0.stored.pendingEnrollment = MSALNativeAuthMFAPendingEnrollment(id: UUID(), inputDigest: "pending", token: token)
        }
        let sut = try makeManager()

        // Act
        let registrations = try await sut.registeredAuthMethods()
        let repeated = try await sut.registeredAuthMethods()

        // Assert
        XCTAssertEqual(registrations.count, 1)
        XCTAssertEqual(registrations.first?.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(registrations.first?.accountName, account.name)
        XCTAssertEqual(registrations.first?.username, account.username)
        XCTAssertEqual(repeated.count, 1)
        XCTAssertEqual(storage.state.snapshot.loadCount, 1)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(graph.state.snapshot.accounts.isEmpty)
        XCTAssertEqual(device.snapshot.calls, 0)
    }

    func testUpdatePushRegistration_whenSASOperationUnavailable_shouldMapErrorWithoutSaving() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let token = self.token
        let data = Data([0x01, 0x02])
        sas.state.withValue { $0.token = .failure(Failure.sasClientUnavailable) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .sandbox)
        }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertTrue(failure.isGeneralError)
        XCTAssertEqual(failure.reason, .sasClientUnavailable)
        XCTAssertEqual(storage.state.snapshot.loadCount, 0)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [.deviceToken(data, .sandbox)])
        XCTAssertTrue(graph.state.snapshot.accounts.isEmpty)
        XCTAssertTrue(provider.state.snapshot.requests.isEmpty)
    }

    func testRegisteredAuthMethods_whenStorageThrowsUnknownError_shouldSanitizeAndCorrelateFailures() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue {
            $0.loadError = NSError(domain: "unit-test-private-domain", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "unit-test-sensitive-details"
            ])
        }
        let sut = try makeManager()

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
        XCTAssertEqual(storage.state.snapshot.loadCount, 2)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testRegisteredAuthMethods_whenTaskCancelled_shouldPropagateCancellationBeforeStorage() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let sut = try makeManager()

        // Act
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await captureMFAOperationError { try await sut.registeredAuthMethods() }
        }
        let error = await operation.value

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(storage.state.snapshot.loadCount, 0)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testUpdatePushRegistration_whenNoAccounts_shouldPersistEncodedTokenWithoutNetwork() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue { $0.token = .success("replacement-token") }
        let data = Data([0x01, 0x02])
        let sut = try makeManager()

        // Act
        try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [.deviceToken(data, .sandbox)])
    }

    func testUpdatePushRegistration_whenTokenInvalid_shouldNotChangeStoredState() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let token = self.token
        sas.state.withValue { $0.token = .failure(Failure.invalidDeviceToken) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data(), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidDeviceToken)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [.deviceToken(Data(), .production)])
    }

    func testUpdatePushRegistration_whenValidationArrives_shouldCompleteAccountsSequentially() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let token = self.token
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        let statesAtStart = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAStoredState]>([])
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(tokenChangePush)
            $0.onStartTokenChange = { _ in
                let saved = storage.state.snapshot.stored
                statesAtStart.withValue { $0.append(saved) }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }
        let data = Data([0x03])

        // Act
        try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .production)

        // Assert
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.map(\.activatedToken), ["replacement-token", "replacement-token"])
        XCTAssertEqual(saved.previousToken, token)
        XCTAssertEqual(saved.activatedToken, "replacement-token")
        let checkpoints = statesAtStart.snapshot
        XCTAssertEqual(checkpoints.count, 2)
        XCTAssertEqual(checkpoints.first?.activatedToken, token)
        XCTAssertEqual(checkpoints.first?.accounts.first?.activatedToken, token)
        XCTAssertEqual(checkpoints.last?.activatedToken, token)
        XCTAssertEqual(checkpoints.last?.accounts.last?.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .deviceToken(data, .production),
            .startTokenChange(account.phoneAppDetailId, "replacement-token", .production, endpoint),
            .notification,
            .completeTokenChange(account.phoneAppDetailId, "replacement-token", 7, endpoint),
            .startTokenChange(second.phoneAppDetailId, "replacement-token", .production, endpoint),
            .notification,
            .completeTokenChange(second.phoneAppDetailId, "replacement-token", 7, endpoint)
        ])
    }

    func testUpdatePushRegistration_whenStartFails_shouldContinueAndRetryOnSameManager() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    throw Failure.transportFailure
                }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }

        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let savedAfterFailure = storage.state.snapshot.stored
        let delayedPush = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
        sas.state.withValue {
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(savedAfterFailure.accounts.map(\.activatedToken), [token, "replacement-token"])
        XCTAssertEqual(savedAfterFailure.activatedToken, "replacement-token")
        XCTAssertEqual(savedAfterFailure.previousToken, token)
        XCTAssertEqual((delayedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), ["replacement-token", "replacement-token"])
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId, account.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenAllStartsFail_shouldReportFirstFailureAndReleaseBusyState() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    throw Failure.transportFailure
                }
                throw Failure.invalidResponse
            }
        }

        for _ in 0..<2 {
            let error = await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        }

        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [token, token])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId, account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenConfirmedSaveFails_shouldRetainSuccessAndContinue() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        let pushErrors = MSALNativeAuthMFAMockState<[Error?]>([])
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }
                }
                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
                pushErrors.withValue { $0.append(error) }
                storage.state.withValue { $0.saveError = nil }
            }
        }

        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let savedAfterFailure = storage.state.snapshot.stored
        sas.state.withValue {
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        XCTAssertNil(error)
        XCTAssertEqual(pushErrors.snapshot.count, 2)
        XCTAssertNil(pushErrors.snapshot[0])
        XCTAssertNil(pushErrors.snapshot[1])
        XCTAssertEqual(savedAfterFailure.accounts.map(\.activatedToken), ["replacement-token", "replacement-token"])
        XCTAssertEqual(savedAfterFailure.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), ["replacement-token", "replacement-token"])
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenStartFailsDuringComplete_shouldSettleCallbackBeforeAdvancing() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let started = expectation(description: "First Start is in flight")
        let waiting = expectation(description: "Failed Start waits for already accepted Complete")
        let completionStarted = AsyncStream<Void>.makeStream()
        let finishCompletion = AsyncStream<Void>.makeStream()
        defer {
            completionStarted.continuation.finish()
            finishCompletion.continuation.finish()
        }
        let sut = try makeManager(onValidationWaitStarted: { waiting.fulfill() })
        let statesAtStart = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAStoredState]>([])
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                statesAtStart.withValue { $0.append(storage.state.snapshot.stored) }
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    started.fulfill()
                    var iterator = completionStarted.stream.makeAsyncIterator()
                    _ = await iterator.next()
                    throw Failure.transportFailure
                }
                sas.state.withValue { $0.onCompleteTokenChange = nil }
                _ = try await sut.handlePushNotification(payload: [:])
            }
            $0.onCompleteTokenChange = {
                completionStarted.continuation.yield(())
                var iterator = finishCompletion.stream.makeAsyncIterator()
                _ = await iterator.next()
                try Task.checkCancellation()
            }
        }

        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [started], timeout: 1)
        let validation = Task { try await sut.handlePushNotification(payload: [:]) }
        defer { validation.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let startsBeforeCompletion = statesAtStart.snapshot.count
        let duplicate = try await sut.handlePushNotification(payload: [:])
        let overlap = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        finishCompletion.continuation.yield(())
        _ = try await validation.value
        let error = await update.value

        XCTAssertEqual(startsBeforeCompletion, 1)
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertEqual((overlap as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(statesAtStart.snapshot.count, 2)
        XCTAssertEqual(statesAtStart.snapshot.last?.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), ["replacement-token", "replacement-token"])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .completeTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenOutcomeUnknown_shouldStartFreshAfterRestart() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let token = self.token
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .failure(Failure.transportFailure)
            $0.notification = .success(tokenChangePush)
        }
        let sut = try makeManager()
        let statesAtStart = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAStoredState]>([])

        // Act
        let first = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let globalAfterFailure = storage.state.snapshot.stored.activatedToken
        let restarted = try makeManager()
        let delayedPush = await captureMFAOperationError {
            try await restarted.handlePushNotification(payload: [:])
        }
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                statesAtStart.withValue { $0.append(storage.state.snapshot.stored) }
                _ = try await restarted.handlePushNotification(payload: [:])
            }
        }
        try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual((delayedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        let stateAtStart = try XCTUnwrap(statesAtStart.snapshot.first)
        XCTAssertEqual(globalAfterFailure, "replacement-token")
        XCTAssertEqual(stateAtStart.activatedToken, "replacement-token")
        XCTAssertEqual(stateAtStart.accounts.first?.activatedToken, token)
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(saved.previousToken, token)
        XCTAssertEqual(saved.activatedToken, "replacement-token")
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .startTokenChange = $0 { return true }
            return false
        }.count, 2)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenCompletionFails_shouldAdvanceGlobalButNotAccountToken() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let token = self.token
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        let sut = try makeManager()
        sas.state.withValue {
            $0.token = .success("latest-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .failure(Failure.invalidResponse)
            $0.notification = .success(tokenChangePush)
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([2]), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.activatedToken, "latest-token")
        XCTAssertEqual(saved.accounts.first?.activatedToken, token)
        XCTAssertEqual(saved.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .deviceToken(Data([2]), .production),
            .startTokenChange(account.phoneAppDetailId, "latest-token", .production, endpoint),
            .notification,
            .completeTokenChange(account.phoneAppDetailId, "latest-token", 7, endpoint)
        ])
    }

    func testUpdatePushRegistration_whenCancelled_shouldAcceptDelayedValidationWithoutWaiter() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
            $0.completeTokenChange = .success(())
            $0.notification = .success(tokenChangePush)
        }
        let sut = try makeManager()

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        let error = await update.value
        let savesBeforePush = storage.state.snapshot.saveAttempts.count
        let overlappingUpdate = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let sessions = try await sut.handlePushNotification(payload: [:])

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual((overlappingUpdate as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(savesBeforePush, 0)
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .startTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenWaiting_shouldResumeOnceDespiteDuplicatePushes() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let duplicateSessionCount = MSALNativeAuthMFAMockState<Int?>(nil)
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onCompleteTokenChange = {
                let sessions = try await sut.handlePushNotification(payload: [:])
                duplicateSessionCount.withValue { $0 = sessions.count }
            }
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        _ = try await sut.handlePushNotification(payload: [:])
        let error = await update.value
        let repeatedPush = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }

        // Assert
        XCTAssertNil(error)
        XCTAssertEqual(duplicateSessionCount.snapshot, 0)
        XCTAssertEqual((repeatedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenCancelledWhileWaiting_shouldDetachAndAcceptDelayedPush() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        update.cancel()
        let error = await update.value
        let stateBeforePush = storage.state.snapshot.stored
        _ = try await sut.handlePushNotification(payload: [:])

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(stateBeforePush.accounts.first?.activatedToken, token)
        XCTAssertEqual(stateBeforePush.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.accounts.last?.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenEnrollmentGraceIsImmediate_shouldStillWaitForValidation() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            XCTFail("Token updates must not start the enrollment grace period")
        }, onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let stateBeforePush = storage.state.snapshot.stored
        _ = try await sut.handlePushNotification(payload: [:])
        let error = await update.value

        // Assert
        XCTAssertNil(error)
        XCTAssertEqual(stateBeforePush.accounts.first?.activatedToken, token)
        XCTAssertEqual(stateBeforePush.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
    }

    func testUpdatePushRegistration_whenWaitingCompletionFails_shouldContinueAndRetryFailedAccount() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .failure(Failure.invalidResponse)
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId != account.phoneAppDetailId {
                    sas.state.withValue { $0.completeTokenChange = .success(()) }
                    _ = try await sut.handlePushNotification(payload: [:])
                }
            }
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let pushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
        let updateError = await update.value
        let savedAfterFailure = storage.state.snapshot.stored
        sas.state.withValue {
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual((pushError as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertEqual((updateError as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertEqual(savedAfterFailure.accounts.map(\.activatedToken), [token, "replacement-token"])
        XCTAssertEqual(savedAfterFailure.activatedToken, "replacement-token")
        XCTAssertEqual(savedAfterFailure.previousToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), ["replacement-token", "replacement-token"])
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId, account.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenNewTokenArrivesWhileWaiting_shouldNotStartAnotherRequest() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let waiting = expectation(description: "Token A validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.token = .success("token-a")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == "registration-two" {
                    _ = try await sut.handlePushNotification(payload: [:])
                }
            }
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        sas.state.withValue { $0.token = .success("token-b") }
        let overlapError = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([2]), apnsEnvironment: .production)
        }
        let stateBeforePush = storage.state.snapshot.stored
        _ = try await sut.handlePushNotification(payload: [:])
        let updateError = await update.value

        // Assert
        XCTAssertEqual((overlapError as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(stateBeforePush.activatedToken, token)
        XCTAssertNil(updateError)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "token-a")
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), ["token-a", "token-a"])
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .deviceToken(Data([1]), .production),
            .startTokenChange(account.phoneAppDetailId, "token-a", .production, endpoint),
            .deviceToken(Data([2]), .production),
            .notification,
            .completeTokenChange(account.phoneAppDetailId, "token-a", 7, endpoint),
            .startTokenChange(second.phoneAppDetailId, "token-a", .production, endpoint),
            .notification,
            .completeTokenChange(second.phoneAppDetailId, "token-a", 7, endpoint)
        ])

    }

    @MainActor
    func testHandlePushNotification_whenUnrelated_shouldReturnNoSessionsWithoutNetworkOrWrites() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        sas.state.withValue { $0.notification = .success(nil) }
        let sut = try makeManager()
        let marker = NSObject()
        let payload: [AnyHashable: Any] = ["unrelated": marker]

        // Act
        let sessions = try await sut.handlePushNotification(payload: payload)

        // Assert
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertTrue(payload["unrelated"] as? NSObject === marker)
        XCTAssertEqual(sas.state.snapshot.calls, [.notification])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testTokenValidation_whenCallbackFails_shouldRetainSanitizedCauseForInitiator() async throws {
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let failures: [(Error, Failure)] = [
            (CancellationError(), .validationInterrupted),
            (NSError(domain: "private-domain", code: 4, userInfo: [NSLocalizedDescriptionKey: "private-value"]), .internalFailure),
            (Failure.storageFailure(status: -50), .storageFailure(status: -50))
        ]
        for (callbackFailure, expected) in failures {
            let sut = try makeManager()
            let callbackError = MSALNativeAuthMFAMockState<Error?>(nil)
            sas.state.withValue {
                $0.token = .success("replacement-token")
                $0.startTokenChange = .success(())
                $0.completeTokenChange = .failure(callbackFailure)
                $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                    guid: guid, endpoint: account.endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
                )))
                $0.onStartTokenChange = { _ in
                    let failure = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
                    callbackError.withValue { $0 = failure }
                }
            }
            let failure = await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)
            }
            let mapped = try XCTUnwrap(failure as? MSALNativeAuthMFAError)
            XCTAssertEqual(mapped.reason, expected)
            XCTAssertTrue(mapped.isGeneralError)
            XCTAssertFalse(mapped.errorDescription?.contains("private-value") == true)
            if callbackFailure is CancellationError {
                XCTAssertTrue(callbackError.snapshot is CancellationError)
            } else if let callback = callbackError.snapshot as? MSALNativeAuthMFAError {
                XCTAssertNotEqual(callback.correlationId, mapped.correlationId)
            }
        }
    }

    func testUpdatePushRegistration_whenValidationTenantMismatches_shouldRejectPushWithoutLosingPendingAttempt() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        let mismatchedPush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: "different-tenant"
        ))
        let sut = try makeManager()
        let rejectedPush = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                sas.state.withValue {
                    $0.notification = .success(mismatchedPush)
                }
                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
                rejectedPush.withValue { $0 = error }
                sas.state.withValue { $0.notification = .success(tokenChangePush) }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual((rejectedPush.snapshot as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenRoutingMismatches_shouldKeepCapturedContextUntilMatchingPush() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        var account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.example.test/validation"))
        let unrelated = try XCTUnwrap(URL(string: "https://unrelated.example.test/validation"))
        account.replicationScope = "scope"
        account.routingHint = "route"
        account.countryCode = "US"
        storage.state.withValue { $0.stored.accounts = [account] }
        let matching = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: routed, scenario: .tokenChange, counter: 7, tenantId: account.tenantId,
            replicationScope: "scope", routingHint: "route", countryCode: "US"
        )
        let mismatches: [(String?, String?, String?)] = [
            (nil, "route", "US"), ("scope", nil, "US"), ("scope", "route", nil),
            ("other", "route", "US"), ("scope", "other", "US"), ("scope", "route", "GB"),
            ("", "route", "US"), ("scope", "route", "us")
        ]
        let notifications = mismatches.map { scope, hint, country in
            MSALNativeAuthSASValidationNotification(
                guid: matching.guid, endpoint: routed, scenario: .tokenChange, counter: 7, tenantId: matching.tenantId,
                replicationScope: scope, routingHint: hint, countryCode: country
            )
        }
        let rejected = MSALNativeAuthMFAMockState<[Error?]>([])
        let sut = try makeManager()
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.resolvedEndpoint = .success(routed)
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                // Callback checks must not resolve a new destination after Start captured its routing.
                sas.state.withValue { $0.resolvedEndpoint = .success(unrelated) }
                for notification in notifications {
                    sas.state.withValue { $0.notification = .success(.validation(notification)) }
                    let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
                    rejected.withValue { $0.append(error) }
                }
                XCTAssertFalse(sas.state.snapshot.calls.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }

        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        XCTAssertEqual(rejected.snapshot.count, mismatches.count)
        XCTAssertTrue(rejected.snapshot.allSatisfy { ($0 as? MSALNativeAuthMFAError)?.reason == .unexpectedNotification })
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenCallbackHostUntrusted_shouldRejectWithoutConsumingAttempt() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.example.test/validation"))
        let unrelated = try XCTUnwrap(URL(string: "https://unrelated.example.test/validation"))
        XCTAssertNotEqual(unrelated.host, account.endpoint.host)
        XCTAssertNotEqual(unrelated.host, routed.host)
        let matching = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: routed, scenario: .tokenChange, counter: 7, tenantId: account.tenantId,
            replicationScope: account.replicationScope, routingHint: account.routingHint, countryCode: account.countryCode
        )
        let untrusted = MSALNativeAuthSASValidationNotification(
            guid: matching.guid, endpoint: unrelated, scenario: matching.scenario, counter: matching.counter,
            tenantId: matching.tenantId, replicationScope: matching.replicationScope,
            routingHint: matching.routingHint, countryCode: matching.countryCode
        )
        let sut = try makeManager()
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.resolvedEndpoint = .success(routed)
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(.validation(untrusted))
            $0.onStartTokenChange = { _ in
                let beforePush = storage.state.snapshot

                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }

                XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .untrustedEndpoint)
                XCTAssertFalse(sas.state.snapshot.calls.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
                let afterPush = storage.state.snapshot
                XCTAssertEqual(afterPush.saveAttempts.count, beforePush.saveAttempts.count)
                XCTAssertEqual(afterPush.stored.accounts.first?.activatedToken, account.activatedToken)
                XCTAssertEqual(afterPush.stored.previousToken, beforePush.stored.previousToken)
                XCTAssertEqual(afterPush.stored.activatedToken, beforePush.stored.activatedToken)

                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                let sessions = try await sut.handlePushNotification(payload: [:])
                XCTAssertTrue(sessions.isEmpty)
            }
        }

        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "replacement-token")
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, account.activatedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "replacement-token")
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .deviceToken(Data([1]), .sandbox),
            .startTokenChange(account.phoneAppDetailId, "replacement-token", .sandbox, routed),
            .notification,
            .notification,
            .completeTokenChange(account.phoneAppDetailId, "replacement-token", 7, routed)
        ])
    }

    func testUpdatePushRegistration_whenV2EvidenceMissing_shouldRejectWithoutConsumingAttempt() async throws {
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let invalid = [
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: nil, counter: 7, tenantId: account.tenantId
            ),
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            ),
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: nil, tenantId: account.tenantId
            ),
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: nil
            )
        ]
        let matching = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        )
        let rejected = MSALNativeAuthMFAMockState<[Error?]>([])
        let sut = try makeManager()
        sas.state.withValue {
            $0.token = .success("replacement-token")
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                for notification in invalid {
                    sas.state.withValue { $0.notification = .success(.validation(notification)) }
                    let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: [:]) }
                    rejected.withValue { $0.append(error) }
                }
                XCTAssertFalse(sas.state.snapshot.calls.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                _ = try await sut.handlePushNotification(payload: [:])
            }
        }

        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        XCTAssertEqual(rejected.snapshot.count, invalid.count)
        XCTAssertTrue(rejected.snapshot.allSatisfy { ($0 as? MSALNativeAuthMFAError)?.reason == .unexpectedNotification })
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testValidationRouting_whenEchoOptional_shouldAllowOmissionButRejectSuppliedMismatch() throws {
        var account = try XCTUnwrap(self.account)
        account.replicationScope = "scope"
        account.routingHint = "route"
        account.countryCode = "US"
        let endpoint = try XCTUnwrap(self.endpoint)
        let omitted = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        )
        XCTAssertNoThrow(try omitted.validateTokenChange(for: account, requireRoutingMetadata: false))
        XCTAssertThrowsError(try omitted.validateTokenChange(for: account))

        var partial = omitted
        partial.routingHint = "route"
        XCTAssertNoThrow(try partial.validateTokenChange(for: account, requireRoutingMetadata: false))
        let mismatches: [(String?, String?, String?)] = [
            ("other", nil, nil), (nil, "other", nil), (nil, nil, "GB"), (nil, "", nil)
        ]
        for (scope, hint, country) in mismatches {
            var notification = omitted
            notification.replicationScope = scope
            notification.routingHint = hint
            notification.countryCode = country
            XCTAssertThrowsError(try notification.validateTokenChange(for: account, requireRoutingMetadata: false)) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
        let unidentified = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: nil, counter: 7, tenantId: account.tenantId
        )
        XCTAssertThrowsError(try unidentified.validateTokenChange(for: account, requireRoutingMetadata: false))
    }

    private func makeManager(
        waitForEnrollmentValidationGracePeriod: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(1))
        },
        onValidationWaitStarted: (@Sendable () -> Void)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws -> MSALNativeAuthMFAManager {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let device = try XCTUnwrap(self.device)
        return MSALNativeAuthMFAManager(
            sasClient: sas, storage: storage,
            deviceNameProvider: {
                device.withValue { value in
                    value.calls += 1
                    return value.name
                }
            },
            waitForEnrollmentValidationGracePeriod: waitForEnrollmentValidationGracePeriod,
            onValidationWaitStarted: onValidationWaitStarted,
            graphRequestFactory: { try graph.request(account: $0) },
            now: now
        )
    }

}
