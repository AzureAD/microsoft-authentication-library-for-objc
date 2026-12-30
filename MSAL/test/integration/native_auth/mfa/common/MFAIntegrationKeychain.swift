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

class MFAIntegrationTestCase: XCTestCase {
    // XCTest's name includes the class and method and stays stable across retries.
    var keychain: MFAIntegrationKeychain { MFAIntegrationKeychain(testName: name) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let item = keychain
        addTeardownBlock { try item.removeAndVerify() }
        try item.removeAndVerify()
    }
}

struct MFAIntegrationKeychain: Sendable {
    private let service: String

    fileprivate init(testName: String) {
        service = "com.microsoft.msal.tests.mfa.integration." + testName
    }

    private func scoped(_ query: [String: Any]) -> [String: Any] {
        var scoped = query
        scoped[kSecAttrService as String] = service
        return scoped
    }

    var store: MSALNativeAuthMFAKeychain {
        let live = MSALNativeAuthMFAKeychain.Operations.live
        return MSALNativeAuthMFAKeychain(operations: .init(
            copyMatching: { live.copyMatching(scoped($0)) },
            update: { live.update(scoped($0), $1) },
            add: { live.add(scoped($0)) }
        ))
    }

    func removeAndVerify() throws {
        let query = scoped([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "registration-state",
            kSecAttrSynchronizable as String: false
        ])
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MSALNativeAuthMFAError.Reason.storageFailure(status: status)
        }

        let result = MSALNativeAuthMFAKeychain.Operations.live.copyMatching(query)
        guard result.status != errSecSuccess else { throw CleanupError.itemStillPresent }
        guard result.status == errSecItemNotFound else {
            throw MSALNativeAuthMFAError.Reason.storageFailure(status: result.status)
        }
    }

    private enum CleanupError: Error {
        case itemStillPresent
    }
}
