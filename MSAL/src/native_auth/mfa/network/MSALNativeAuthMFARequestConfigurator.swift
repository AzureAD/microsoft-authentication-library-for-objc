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

internal enum MSALNativeAuthMFARequestConfigurator {
    static func configure(
        _ request: MSIDHttpRequest,
        urlRequest originalRequest: URLRequest,
        correlationId: UUID,
        responseSerializer: MSIDResponseSerialization
    ) throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        configuration.urlCredentialStorage = nil

        let delegate = MSIDURLSessionDelegate()
        delegate.taskWillPerformHTTPRedirectionBlock = { _, _, _, _, completion in
            completion?(nil)
        }
        guard let manager = MSIDURLSessionManager(configuration: configuration, delegate: delegate, delegateQueue: nil) else {
            throw MSALNativeAuthMFAError.Reason.transportFailure
        }

        let context = MSIDBasicContext()
        context.correlationId = correlationId

        var urlRequest = originalRequest
        urlRequest.setValue(correlationId.uuidString, forHTTPHeaderField: "client-request-id")
        urlRequest.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "AppName")
        urlRequest.setValue(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            forHTTPHeaderField: "AppVersion"
        )

        request.sessionManager = manager
        request.context = context
        request.urlRequest = urlRequest
        request.parameters = [:]
        // Core's default serializer replaces allHTTPHeaderFields from this dictionary at send time.
        request.headers = urlRequest.allHTTPHeaderFields ?? [:]

        // OAuth telemetry's URL/query/body extraction is not suitable for SAS activation material.
        request.telemetry = nil
        request.retryCounter = 0
        request.requestTimeoutInterval = 30
        request.requestInterceptor = nil
        request.responseSerializer = responseSerializer
        request.errorHandler = MSALNativeAuthMFAHttpErrorHandler()
    }
}
