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

import Security
import XCTest
@testable import MSAL

final class MSALNativeAuthMFAKeychainTests: XCTestCase {
    private final class KeychainSpy: @unchecked Sendable {
        private let lock = NSLock()
        private var storedData: Data?
        private var forcedStatus: OSStatus?
        private var copyQueries: [[String: Any]] = []
        private var updateCalls: [(query: [String: Any], attributes: [String: Any])] = []
        private var addQueries: [[String: Any]] = []

        init(forcedStatus: OSStatus? = nil) {
            self.forcedStatus = forcedStatus
        }

        var operations: MSALNativeAuthMFAKeychain.Operations {
            MSALNativeAuthMFAKeychain.Operations(
                copyMatching: { [self] query in
                    lock.lock()
                    defer { lock.unlock() }
                    copyQueries.append(query)
                    if let forcedStatus {
                        return (forcedStatus, nil)
                    }
                    guard let storedData else {
                        return (errSecItemNotFound, nil)
                    }
                    return (errSecSuccess, storedData)
                },
                update: { [self] query, attributes in
                    lock.lock()
                    defer { lock.unlock() }
                    updateCalls.append((query, attributes))
                    if let forcedStatus {
                        return forcedStatus
                    }
                    guard storedData != nil else {
                        return errSecItemNotFound
                    }
                    storedData = attributes[kSecValueData as String] as? Data
                    return errSecSuccess
                },
                add: { [self] query in
                    lock.lock()
                    defer { lock.unlock() }
                    addQueries.append(query)
                    if let forcedStatus {
                        return forcedStatus
                    }
                    storedData = query[kSecValueData as String] as? Data
                    return errSecSuccess
                }
            )
        }

        func snapshot() -> (
            copy: [[String: Any]],
            update: [(query: [String: Any], attributes: [String: Any])],
            add: [[String: Any]]
        ) {
            lock.lock()
            defer { lock.unlock() }
            return (copyQueries, updateCalls, addQueries)
        }
    }

    private func assertCommonQuery(
        _ query: [String: Any],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String, file: file, line: line)
        XCTAssertEqual(query[kSecAttrService as String] as? String, "com.microsoft.msal.mfa.v1", file: file, line: line)
        XCTAssertEqual(query[kSecAttrAccount as String] as? String, "registration-state", file: file, line: line)
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false, file: file, line: line)
        #if os(macOS)
        XCTAssertEqual(query[kSecUseDataProtectionKeychain as String] as? Bool, true, file: file, line: line)
        #else
        XCTAssertNil(query[kSecUseDataProtectionKeychain as String], file: file, line: line)
        #endif
    }

    func testEEIDStateIsScopedToClientAndSeparateFromLegacy() throws {
        let spy = KeychainSpy()
        let clientId = UUID()
        for id in [nil, clientId, UUID(), clientId] {
            _ = try MSALNativeAuthMFAKeychain(operations: spy.operations, eeidClientId: id).load()
        }
        let services = try spy.snapshot().copy.map { try XCTUnwrap($0[kSecAttrService as String] as? String) }
        XCTAssertEqual(Set(services).count, 3)
        XCTAssertEqual(services[1], services[3])
    }

    func testEEIDLoad_preservesTokensWithoutInterpretingTheirFormat() throws {
        let spy = KeychainSpy()
        let keychain = MSALNativeAuthMFAKeychain(operations: spy.operations, eeidClientId: UUID())
        let original = MSALNativeAuthMFAStoredState(accounts: [], activatedToken: "token-2", previousToken: "token-1")
        try keychain.save(original)

        let restored = try keychain.load()

        XCTAssertEqual(restored.activatedToken, original.activatedToken)
        XCTAssertEqual(restored.previousToken, original.previousToken)
    }

    func testLoadUpdateAndAddUseExpectedQueryAttributes() throws {
        let spy = KeychainSpy()
        let keychain = MSALNativeAuthMFAKeychain(operations: spy.operations)

        let emptyState = try keychain.load()
        XCTAssertTrue(emptyState.accounts.isEmpty)
        XCTAssertNil(emptyState.activatedToken)
        XCTAssertNil(emptyState.previousToken)

        let initialState = MSALNativeAuthMFAStoredState(
            accounts: [],
            activatedToken: "token-1",
            previousToken: nil
        )
        try keychain.save(initialState)

        let updatedState = MSALNativeAuthMFAStoredState(
            accounts: [],
            activatedToken: "token-2",
            previousToken: "token-1"
        )
        try keychain.save(updatedState)

        let loadedState = try keychain.load()
        XCTAssertEqual(loadedState.activatedToken, "token-2")
        XCTAssertEqual(loadedState.previousToken, "token-1")

        let calls = spy.snapshot()
        XCTAssertEqual(calls.copy.count, 2)
        XCTAssertEqual(calls.update.count, 2)
        XCTAssertEqual(calls.add.count, 1)

        for copyQuery in calls.copy {
            assertCommonQuery(copyQuery)
            XCTAssertEqual(copyQuery[kSecReturnData as String] as? Bool, true)
            XCTAssertEqual(copyQuery[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
        }

        for updateCall in calls.update {
            assertCommonQuery(updateCall.query)
            XCTAssertEqual(
                updateCall.attributes[kSecAttrAccessible as String] as? String,
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
            )
            XCTAssertNotNil(updateCall.attributes[kSecValueData as String] as? Data)
        }

        let addQuery = try XCTUnwrap(calls.add.first)
        assertCommonQuery(addQuery)
        XCTAssertEqual(
            addQuery[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertNotNil(addQuery[kSecValueData as String] as? Data)
    }

    func testStorageFailurePropagatesStatusWithoutFallback() {
        let spy = KeychainSpy(forcedStatus: errSecMissingEntitlement)
        let keychain = MSALNativeAuthMFAKeychain(operations: spy.operations)

        XCTAssertThrowsError(try keychain.load()) { error in
            XCTAssertEqual(
                error as? MSALNativeAuthMFAError.Reason,
                .storageFailure(status: errSecMissingEntitlement)
            )
        }

        XCTAssertThrowsError(try keychain.save(MSALNativeAuthMFAStoredState())) { error in
            XCTAssertEqual(
                error as? MSALNativeAuthMFAError.Reason,
                .storageFailure(status: errSecMissingEntitlement)
            )
        }

        let calls = spy.snapshot()
        XCTAssertEqual(calls.copy.count, 1)
        XCTAssertEqual(calls.update.count, 1)
        XCTAssertEqual(calls.add.count, 0)
        if let copyQuery = calls.copy.first {
            assertCommonQuery(copyQuery)
        }
        if let updateQuery = calls.update.first?.query {
            assertCommonQuery(updateQuery)
        }
    }
}
