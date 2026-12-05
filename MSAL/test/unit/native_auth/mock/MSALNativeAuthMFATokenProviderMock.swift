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

final class MSALNativeAuthMFATokenProviderMock: MSALTokenProvider {
    struct State: Sendable {
        var requests: [MSALTokenProviderParameters] = []
        var result: Result<MSALTokenProviderResult, Error>?
        var onAcquire: (@Sendable () async throws -> Void)?
    }

    let state = MSALNativeAuthMFAMockState(State())

    func getAccessToken(parameters: MSALTokenProviderParameters) async throws -> MSALTokenProviderResult {
        let snapshot = state.withValue { value in
            value.requests.append(parameters)
            return value
        }
        try await snapshot.onAcquire?()
        return try mfaMockResult(snapshot.result, operation: "getAccessToken")
    }
}
