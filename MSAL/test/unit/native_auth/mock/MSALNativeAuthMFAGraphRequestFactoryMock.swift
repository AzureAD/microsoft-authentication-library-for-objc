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

import Foundation
@testable import MSAL

final class MSALNativeAuthMFAGraphRequestFactoryMock: Sendable {
    struct State: Sendable {
        let parameters: MSALTokenProviderParameters
        var accounts: [MSALNativeAuthMFAAccountRecord] = []
        var tokens: [String] = []
        var creationError: Error?
        var result: Result<Void, Error>?
        var onSend: (@Sendable () async throws -> Void)?
        var httpCompletion: MSALNativeAuthMFAHttpCompletionMock?
    }

    let state: MSALNativeAuthMFAMockState<State>

    init(parameters: MSALTokenProviderParameters) {
        state = MSALNativeAuthMFAMockState(State(parameters: parameters))
    }

    func operation(account: MSALNativeAuthMFAAccountRecord, correlationId: UUID) throws -> MSALNativeAuthMFAGraphDeletionOperation {
        try state.withValue { value in
            value.accounts.append(account)
            if let error = value.creationError {
                throw error
            }
        }

        if let completion = state.snapshot.httpCompletion {
            let parameters = try MSALNativeAuthMFAGraphDeletionOperation.tokenParameters(for: account, correlationId: correlationId)
            return MSALNativeAuthMFAGraphDeletionOperation(tokenParameters: parameters) { token, isolation in
                let request = try MSALNativeAuthMFASerializedGraphRequestMock(
                    objectId: account.objectId,
                    phoneAppDetailId: account.phoneAppDetailId,
                    correlationId: correlationId,
                    accessToken: token,
                    completion: completion
                )
                _ = try await request.sendMFARequest(expecting: Int.self, isolation: isolation)
            }
        }

        return MSALNativeAuthMFAGraphDeletionOperation(tokenParameters: state.snapshot.parameters) { [self] token, _ in
            let snapshot = state.withValue {
                $0.tokens.append(token)
                return $0
            }
            try await snapshot.onSend?()
            try mfaMockResult(snapshot.result, operation: "Graph deletion")
        }
    }
}
