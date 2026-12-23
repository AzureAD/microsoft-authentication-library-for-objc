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

final class MFAIntegrationKeychainTests: MFAIntegrationTestCase {
    @MainActor
    func testFreshStoreReadsSeedAndUpdateThenCleanupRemovesItem() throws {
        let seed = MSALNativeAuthMFAStoredState(activatedToken: "initial-token")
        let storage = try XCTContext.runActivity(named: "1. Seed Keychain and read the token before any manager saves") { _ in
            let storage = try MFAIntegrationStorage(keychain: keychain, initialState: seed)
            XCTAssertEqual(try keychain.store.load().activatedToken, seed.activatedToken)
            XCTAssertEqual(storage.saveAttempts, 0)
            return storage
        }

        let updated = MSALNativeAuthMFAStoredState(activatedToken: "updated-token", previousToken: seed.activatedToken)
        try XCTContext.runActivity(named: "2. Replace the token and retain the previous token") { _ in
            try storage.save(updated)
            XCTAssertEqual(storage.saveAttempts, 1)
        }

        try XCTContext.runActivity(named: "3. Reopen the store and verify both tokens survived") { _ in
            let restored = try keychain.store.load()
            XCTAssertEqual(restored.activatedToken, updated.activatedToken)
            XCTAssertEqual(restored.previousToken, seed.activatedToken)
        }

        try XCTContext.runActivity(named: "4. Delete the test item and verify the original store is empty") { _ in
            try keychain.removeAndVerify()
            let cleared = try storage.load()
            XCTAssertTrue(cleared.accounts.isEmpty)
            XCTAssertNil(cleared.activatedToken)
            XCTAssertNil(cleared.previousToken)
        }
    }
}
