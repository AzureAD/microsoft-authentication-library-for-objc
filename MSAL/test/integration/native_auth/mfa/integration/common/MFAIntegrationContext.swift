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
@_implementationOnly import MSAL_Private

struct MFAIntegrationStorage: MSALNativeAuthMFAStoring {
    private let store: MSALNativeAuthMFAKeychain
    private let attempts = MSALNativeAuthMFAMockState(0)
    var saveAttempts: Int { attempts.snapshot }

    init(keychain: MFAIntegrationKeychain, initialState: MSALNativeAuthMFAStoredState) throws {
        store = keychain.store
        try store.save(initialState)
    }

    func load() throws -> MSALNativeAuthMFAStoredState {
        try store.load()
    }

    func save(_ state: MSALNativeAuthMFAStoredState) throws {
        attempts.withValue { $0 += 1 }
        try store.save(state)
    }
}

struct MFAIntegrationContext: Sendable {
    let storage: MFAIntegrationStorage
    let http = MSALNativeAuthMFAURLSessionMock()
    let graphHTTP = MSALNativeAuthMFAURLSessionMock()
    private let fixture: any MFAIntegrationFixture

    init(fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain, initialState: MSALNativeAuthMFAStoredState) throws {
        self.fixture = fixture
        storage = try MFAIntegrationStorage(keychain: keychain, initialState: initialState)
        http.state.withValue {
            $0.statusCode = 200
            $0.responseHeaders = ["Content-Type": "text/xml; charset=utf-8"]
        }
    }

    // A restart keeps persisted registrations and HTTP history, not sessions or endpoint caches.
    func makeManager(now: @escaping @Sendable () -> Date = { Date() }) -> MSALNativeAuthMFAManager {
        MSALNativeAuthMFAManager(
            sasClient: fixture.makeClient(http: http),
            storage: storage,
            deviceNameProvider: { "Integration Test Device" },
            deletionOperationFactory: { [graphHTTP] account, correlationId in
                let parameters = try MSALNativeAuthMFAGraphDeletionOperation.tokenParameters(for: account, correlationId: correlationId)
                return MSALNativeAuthMFAGraphDeletionOperation(tokenParameters: parameters) { token, isolation in
                    let request = try MSALNativeAuthMFAGraphDeletionRequest(
                        objectId: account.objectId,
                        phoneAppDetailId: account.phoneAppDetailId,
                        correlationId: correlationId,
                        accessToken: token
                    )
                    request.sessionManager.session.invalidateAndCancel()
                    request.sessionManager = try XCTUnwrap(MSALNativeAuthMFAURLSessionManagerMock(session: graphHTTP))
                    _ = try await request.sendMFARequest(expecting: Int.self, isolation: isolation)
                }
            },
            now: now
        )
    }
}
