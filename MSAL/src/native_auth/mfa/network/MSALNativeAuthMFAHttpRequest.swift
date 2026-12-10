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

/// Configures CommonCore HTTP execution for SAS and Graph without automatic retries or redirects.
internal enum MSALNativeAuthMFAHttpRequest {
    static func send(
        _ request: URLRequest,
        validate: (URLRequest) throws -> Void,
        acceptsEmptyResponse: @escaping @Sendable (HTTPURLResponse) throws -> Bool
    ) async throws -> Data {
        try Task.checkCancellation()
        try validate(request)
        let httpRequest = MSIDHttpRequest()
        try configure(
            httpRequest, urlRequest: request, acceptsEmptyResponse: acceptsEmptyResponse
        )
        return try await send(httpRequest)
    }

    /// Executes a configured request without moving a caller-owned mutable request out of its actor.
    /// Preserves the callback that wins completion arbitration before cancellation. SAS callers must still
    /// validate protocol results before reconciling effects; starting another request checks cancellation again.
    static func send(
        _ request: MSIDHttpRequest,
        preserveAcceptedResponseOnCancellation: Bool = true,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Data {
        let operation = MSALNativeAuthMFAHttpOperation(request: request)
        defer { operation.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let data: Data = try await withCheckedThrowingContinuation { continuation in
                    operation.start { response, error in
                        guard error == nil, let response = response as? MSALNativeAuthMFAHttpResponse else {
                            continuation.resume(throwing: error ?? MSALNativeAuthMFAError.Reason.invalidResponse)
                            return
                        }
                        continuation.resume(returning: response.data)
                    }
                }
                if !preserveAcceptedResponseOnCancellation {
                    try Task.checkCancellation()
                }
                return data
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

    fileprivate static func transportFailure(for error: Error) -> MSALNativeAuthMFAError.Reason {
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

    /// Installs the shared serializers, cancellation-compatible session and non-retrying error handler.
    static func configure(
        _ request: MSIDHttpRequest,
        urlRequest: URLRequest,
        acceptsEmptyResponse: @escaping @Sendable (HTTPURLResponse) throws -> Bool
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
        delegate.taskWillPerformHTTPRedirectionBlock = { _, _, _, _, completion in completion?(nil) }
        guard let manager = MSIDURLSessionManager(configuration: configuration, delegate: delegate, delegateQueue: nil) else {
            throw MSALNativeAuthMFAError.Reason.transportFailure
        }
        let context = MSIDBasicContext()
        context.correlationId = urlRequest.value(forHTTPHeaderField: "client-request-id").flatMap(UUID.init(uuidString:))
            ?? MSALNativeAuthMFARequestContext.correlationId ?? UUID()
        request.sessionManager = manager
        request.context = context
        request.urlRequest = urlRequest
        request.parameters = [:]
        request.headers = [:]
        // OAuth telemetry's URL/query/body extraction is not suitable for SAS activation material.
        request.telemetry = nil
        request.retryCounter = 0
        request.requestTimeoutInterval = 30
        request.requestInterceptor = nil
        request.requestSerializer = MSALNativeAuthMFARawRequestSerializer()
        request.responseSerializer = MSALNativeAuthMFARawResponseSerializer(acceptsEmptyResponse: acceptsEmptyResponse)
        request.errorHandler = MSALNativeAuthMFAHttpErrorHandler()
    }
}

/// Configured before sending. Only the originating task starts the request. The lock arbitrates
/// cancellation against the serialized response callback; completion and session invalidation run outside it.
private final class MSALNativeAuthMFAHttpOperation: @unchecked Sendable {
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

private final class MSALNativeAuthMFARawRequestSerializer: NSObject, MSIDRequestSerialization {
    func serialize(
        with request: URLRequest, parameters: [AnyHashable: Any], headers: [AnyHashable: Any]
    ) -> URLRequest {
        // SAS has already encoded its SOAP/PFP body; Graph has already attached its authorization header.
        request
    }
}

/// Avoid exposing raw response bytes in CommonCore's parsed-response logging.
private final class MSALNativeAuthMFAHttpResponse: NSObject {
    let data: Data

    init(data: Data) {
        self.data = data
    }

    override var description: String { "MFA HTTP response (body redacted)" }
}

private final class MSALNativeAuthMFARawResponseSerializer: NSObject, MSIDResponseSerialization {
    private let acceptsEmptyResponse: @Sendable (HTTPURLResponse) throws -> Bool

    init(acceptsEmptyResponse: @escaping @Sendable (HTTPURLResponse) throws -> Bool) {
        self.acceptsEmptyResponse = acceptsEmptyResponse
    }

    func responseObject(for response: HTTPURLResponse?, data: Data?, context: MSIDRequestContext?) throws -> Any {
        guard let response else { throw MSALNativeAuthMFAError.Reason.invalidResponse }
        if try acceptsEmptyResponse(response) { return MSALNativeAuthMFAHttpResponse(data: Data()) }
        // CommonCore buffers first: this bounds parsing input, not download-time memory consumption.
        guard response.expectedContentLength <= 1_048_576, (data?.count ?? 0) <= 1_048_576 else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        guard let data else { throw MSALNativeAuthMFAError.Reason.invalidResponse }
        return MSALNativeAuthMFAHttpResponse(data: data)
    }
}

private final class MSALNativeAuthMFAHttpErrorHandler: NSObject, MSIDHttpRequestErrorHandling {
    // swiftlint:disable:next function_parameter_count
    func handleError(
        _ error: Error?,
        httpResponse: HTTPURLResponse?,
        data: Data?,
        httpRequest: MSIDHttpRequestProtocol?,
        responseSerializer: MSIDResponseSerialization?,
        externalSSOContext ssoContext: MSIDExternalSSOContext?,
        context: MSIDRequestContext?,
        completionBlock: MSIDHttpRequestDidCompleteBlock?
    ) {
        if let error {
            completionBlock?(nil, MSALNativeAuthMFAHttpRequest.transportFailure(for: error))
            return
        }
        guard let httpResponse, let responseSerializer else {
            completionBlock?(nil, MSALNativeAuthMFAError.Reason.transportFailure)
            return
        }
        do {
            // MSIDHttpRequest sends every non-200 status here, including Graph's successful 204/404.
            let result = try responseSerializer.responseObject(for: httpResponse, data: data, context: context)
            completionBlock?(result, nil)
        } catch {
            completionBlock?(nil, error)
        }
    }
}

internal enum MSALNativeAuthMFARequestHeaders {
    static func apply(to request: inout URLRequest) {
        request.setValue((MSALNativeAuthMFARequestContext.correlationId ?? UUID()).uuidString, forHTTPHeaderField: "client-request-id")
        request.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "AppName")
        request.setValue(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, forHTTPHeaderField: "AppVersion")
    }
}
