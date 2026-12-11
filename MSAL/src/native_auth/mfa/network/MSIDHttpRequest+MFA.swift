// ------------------------------------------------------------------------------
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
// ------------------------------------------------------------------------------

import Foundation
@_implementationOnly import MSAL_Private

internal extension MSIDHttpRequest {
    /// Once submitted, await the callback even if the caller cancels so confirmed effects can be reconciled.
    func sendMFARequest<Value: Sendable>(
        returning: Value.Type,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Value {
        defer { sessionManager.session.finishTasksAndInvalidate() }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation(isolation: isolation) { continuation in
            send { response, error in
                if let error {
                    if error is CancellationError || error is MSALNativeAuthMFAError.Reason {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(throwing: MSALNativeAuthMFAHttpErrorHandler.transportFailure(for: error))
                    }
                } else if let value = response as? Value {
                    continuation.resume(returning: value)
                } else {
                    continuation.resume(throwing: MSALNativeAuthMFAError.Reason.invalidResponse)
                }
            }
        }
    }
}
