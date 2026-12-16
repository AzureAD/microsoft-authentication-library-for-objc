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
    private static let appNameHeader = "AppName"
    private static let appVersionHeader = "AppVersion"
    private static let shortVersionKey = "CFBundleShortVersionString"

    static func makeSessionManager() throws -> MSIDURLSessionManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil

        let delegate = MSIDURLSessionDelegate()
        delegate.taskWillPerformHTTPRedirectionBlock = { _, _, _, _, completion in
            completion?(nil)
        }
        guard let manager = MSIDURLSessionManager(configuration: configuration, delegate: delegate, delegateQueue: nil) else {
            throw MSALNativeAuthMFAError.Reason.transportFailure
        }
        return manager
    }

    static func configure(
        _ request: MSIDHttpRequest,
        urlRequest originalRequest: URLRequest,
        correlationId: UUID,
        responseSerializer: MSIDResponseSerialization,
        makeSessionManager: () throws -> MSIDURLSessionManager = MSALNativeAuthMFARequestConfigurator.makeSessionManager
    ) throws {
        let context = MSIDBasicContext()
        context.correlationId = correlationId

        var urlRequest = originalRequest
        urlRequest.setValue(correlationId.uuidString, forHTTPHeaderField: MSID_OAUTH2_CORRELATION_ID_REQUEST_VALUE)
        urlRequest.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: appNameHeader)
        urlRequest.setValue(
            Bundle.main.object(forInfoDictionaryKey: shortVersionKey) as? String,
            forHTTPHeaderField: appVersionHeader
        )

        request.sessionManager = try makeSessionManager()
        request.context = context
        request.urlRequest = urlRequest
        // Core's default serializer replaces allHTTPHeaderFields from this dictionary at send time.
        request.headers = urlRequest.allHTTPHeaderFields

        // OAuth telemetry's URL/query/body extraction is not suitable for SAS activation material.
        request.telemetry = nil
        request.responseSerializer = responseSerializer
        request.errorHandler = MSALNativeAuthMFAHttpErrorHandler()
    }
}
