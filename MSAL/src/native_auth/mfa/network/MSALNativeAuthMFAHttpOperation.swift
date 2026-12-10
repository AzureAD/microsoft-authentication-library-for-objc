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

/// Configured before sending. Only the originating task starts the request. The lock arbitrates
/// cancellation against the serialized response callback; completion and session invalidation run outside it.
internal final class MSALNativeAuthMFAHttpOperation: @unchecked Sendable {
    private let request: MSIDHttpRequest
    private let sessionManager: MSIDURLSessionManager
    private let lock = NSLock()
    private var isCancelled = false
    private var hasCompleted = false
    private var isStarting = false
    private var invalidationRequested = false

    init(request: MSIDHttpRequest) {
        self.request = request
        sessionManager = request.sessionManager
    }

    func start(completion: @escaping MSIDHttpRequestDidCompleteBlock) {
        lock.lock()
        let cancelled = isCancelled
        if !cancelled { isStarting = true }
        lock.unlock()
        if cancelled {
            finish(response: nil, error: CancellationError(), completion: completion)
            return
        }
        request.send { [weak self] response, error in
            self?.finish(response: response, error: error, completion: completion)
        }
        // Without an interceptor, CommonCore creates and resumes the task before send returns.
        // Cancellation must not invalidate its session during that window, including reentrant callbacks.
        lock.lock()
        isStarting = false
        let invalidate = invalidationRequested
        lock.unlock()
        if invalidate { sessionManager.session.invalidateAndCancel() }
    }

    private func finish(response: Any?, error: Error?, completion: MSIDHttpRequestDidCompleteBlock) {
        lock.lock()
        guard !hasCompleted else {
            lock.unlock()
            return
        }
        hasCompleted = true
        let cancelled = isCancelled
        lock.unlock()
        // The winning callback must reach protocol validation and reconciliation despite later cancellation.
        completion(cancelled ? nil : response, cancelled ? CancellationError() : error)
    }

    func cancel() {
        lock.lock()
        if !hasCompleted { isCancelled = true }
        guard !invalidationRequested else {
            lock.unlock()
            return
        }
        invalidationRequested = true
        let invalidate = !isStarting
        lock.unlock()
        if invalidate { sessionManager.session.invalidateAndCancel() }
    }
}
