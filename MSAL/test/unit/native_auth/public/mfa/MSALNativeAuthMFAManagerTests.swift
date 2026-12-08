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
