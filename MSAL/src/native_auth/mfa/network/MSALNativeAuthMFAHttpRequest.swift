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

/// Bridges an already configured CommonCore request without changing its wire or response policy.
internal enum MSALNativeAuthMFAHttpRequest {
    /// Executes a configured request without moving a caller-owned mutable request out of its actor.
    /// Preserves the callback that wins completion arbitration before cancellation. SAS callers must still
    /// validate protocol results before reconciling effects; starting another request checks cancellation again.
    static func send<Value: Sendable>(
        _ request: MSIDHttpRequest,
        returning: Value.Type,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Value {
        let operation = MSALNativeAuthMFAHttpOperation(request: request)
        defer { operation.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    operation.start { response, error in
                        guard error == nil, let response = response as? Value else {
                            continuation.resume(throwing: error ?? MSALNativeAuthMFAError.Reason.invalidResponse)
                            return
                        }
                        continuation.resume(returning: response)
                    }
                }
            } onCancel: {
                operation.cancel()
            }
        } catch {
            if error is CancellationError { throw error }
            if let failure = error as? MSALNativeAuthMFAError.Reason { throw failure }
            // CommonCore/URLSession errors can contain activation URLs or authorization metadata.
            throw transportFailure(for: error)
        }
    }

    static func transportFailure(for error: Error) -> MSALNativeAuthMFAError.Reason {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return .transportFailure }
        switch error.code {
        case URLError.timedOut.rawValue:
            return .transportTimedOut
        case URLError.cannotFindHost.rawValue, URLError.cannotConnectToHost.rawValue,
             URLError.dnsLookupFailed.rawValue, URLError.networkConnectionLost.rawValue,
             URLError.notConnectedToInternet.rawValue:
            return .connectivityFailure
        default:
            return .transportFailure
        }
    }
}
