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
@_implementationOnly import MSAL_Private

final class MSALNativeAuthMFAGraphDeletionRequestMock: MSALNativeAuthMFAGraphDeleting {
    private let factory: MSALNativeAuthMFAGraphRequestFactoryMock
    let tokenParameters: MSALTokenProviderParameters

    init(factory: MSALNativeAuthMFAGraphRequestFactoryMock) {
        self.factory = factory
        tokenParameters = factory.state.snapshot.parameters
    }

    func send(
        tokenResult: MSALTokenProviderResult,
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
        let snapshot = factory.state.withValue { value in
            value.tokens.append(tokenResult)
            return value
        }
        try await snapshot.onSend?()
        try mfaMockResult(snapshot.result, operation: "Graph deletion")
    }
}

// Replaces only HTTP delivery: the real serializers, error handler, async bridge and cancellation arbiter still run.
final class MSALNativeAuthMFAHttpCompletionMock: Sendable {
    enum CancellationOrder: Sendable, Equatable {
        case none
        case beforeCompletion
        case afterCompletion
    }

    let statusCode: Int
    let cancellationOrder: CancellationOrder
    let duplicateCompletion: Bool
    let transportError: NSError?
    let bypassErrorHandler: Bool
    let sendCount = MSALNativeAuthMFAMockState(0)

    init(
        statusCode: Int, cancellationOrder: CancellationOrder, duplicateCompletion: Bool = false,
        transportError: NSError? = nil, bypassErrorHandler: Bool = false
    ) {
        self.statusCode = statusCode
        self.cancellationOrder = cancellationOrder
        self.duplicateCompletion = duplicateCompletion
        self.transportError = transportError
        self.bypassErrorHandler = bypassErrorHandler
    }

    func complete(_ request: MSIDHttpRequest, completion: MSIDHttpRequestDidCompleteBlock?) {
        sendCount.withValue { $0 += 1 }
        guard let url = request.urlRequest?.url,
              let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil),
              let handler = request.errorHandler else {
            completion?(nil, MSALNativeAuthMFAError.Reason.invalidResponse)
            return
        }
        let serializer = request.responseSerializer
        let deliver: MSIDHttpRequestDidCompleteBlock = { [self] response, error in
            // Synchronous delivery orders cancellation before the awaiting task can resume, without timing sleeps.
            if cancellationOrder == .beforeCompletion { withUnsafeCurrentTask { $0?.cancel() } }
            completion?(response, error)
            if cancellationOrder == .afterCompletion { withUnsafeCurrentTask { $0?.cancel() } }
            if duplicateCompletion { completion?(nil, MSALNativeAuthMFAError.Reason.transportFailure) }
        }
        if bypassErrorHandler {
            deliver(nil, transportError)
        } else {
            handler.handleError(
                transportError, httpResponse: response, data: Data("<response/>".utf8),
                httpRequest: request, responseSerializer: serializer,
                externalSSOContext: nil, context: request.context, completionBlock: deliver
            )
        }
    }

    func sendSAS(isolation: isolated (any Actor)? = #isolation) async throws -> MSALNativeAuthMFAXml {
        let request = MSALNativeAuthMFASerializedHttpRequestMock(completion: self)
        guard let url = URL(string: "https://sas.microsoft.com/pad") else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }
        try MSALNativeAuthMFARequestConfigurator.configure(
            request, urlRequest: URLRequest(url: url),
            responseSerializer: MSALNativeAuthMFAXmlResponseSerializer(MSALNativeAuthMFAEndpoint.SASRoute.phoneApp)
        )
        let response = try await MSALNativeAuthMFAHttpRequest.send(request, returning: MSALNativeAuthMFAHttpResponse<MSALNativeAuthMFAXml>.self,
                                                                  isolation: isolation)
        return response.value
    }
}

final class MSALNativeAuthMFASerializedGraphRequestMock: MSALNativeAuthMFAGraphDeletionRequest {
    private let completion: MSALNativeAuthMFAHttpCompletionMock

    init(_ wire: URLRequest, endpoint: URL, parameters: MSALTokenProviderParameters, token: MSALTokenProviderResult,
         completion: MSALNativeAuthMFAHttpCompletionMock) throws {
        self.completion = completion
        try super.init(wire, endpoint: endpoint, parameters: parameters, token: token)
    }

    override func send(_ completionBlock: MSIDHttpRequestDidCompleteBlock!) {
        completion.complete(self, completion: completionBlock)
    }
}

private final class MSALNativeAuthMFASerializedHttpRequestMock: MSIDHttpRequest {
    private let completion: MSALNativeAuthMFAHttpCompletionMock

    init(completion: MSALNativeAuthMFAHttpCompletionMock) {
        self.completion = completion
        super.init()
    }

    override func send(_ completionBlock: MSIDHttpRequestDidCompleteBlock!) {
        completion.complete(self, completion: completionBlock)
    }
}

// Fakes below MSIDHttpRequest so Graph validation, request serialization and task startup all run.
final class MSALNativeAuthMFAURLSessionMock: URLSession, @unchecked Sendable {
    struct State: Sendable {
        var statusCode = 204
        var responseBody = Data()
        var cancelBeforeTaskCreation = false
        var requests: [URLRequest] = []
        var events: [String] = []
        var createdAfterInvalidation = false
    }

    let state = MSALNativeAuthMFAMockState(State())

    override func dataTask(
        with request: URLRequest,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> URLSessionDataTask {
        let snapshot = state.withValue {
            $0.requests.append(request)
            $0.events.append("creating")
            return $0
        }
        if snapshot.cancelBeforeTaskCreation {
            withUnsafeCurrentTask { $0?.cancel() }
            state.withValue { $0.events.append("cancelled") }
        }
        state.withValue {
            $0.createdAfterInvalidation = $0.events.contains("invalidated")
            $0.events.append("created")
        }
        return MSALNativeAuthMFAURLSessionDataTaskMock { [state] in
            state.withValue { $0.events.append("resumed") }
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: snapshot.statusCode, httpVersion: nil, headerFields: nil) else {
                completionHandler(nil, nil, MSALNativeAuthMFAError.Reason.invalidResponse)
                return
            }
            completionHandler(snapshot.responseBody, response, nil)
        }
    }

    override func invalidateAndCancel() {
        state.withValue { $0.events.append("invalidated") }
    }
}

final class MSALNativeAuthMFAURLSessionManagerMock: MSIDURLSessionManager {
    private let mockSession: URLSession

    init?(session: URLSession) {
        mockSession = session
        super.init(configuration: .ephemeral, delegate: nil, delegateQueue: nil)
    }

    override var session: URLSession { mockSession }
}

private final class MSALNativeAuthMFAURLSessionDataTaskMock: URLSessionDataTask, @unchecked Sendable {
    private let onResume: @Sendable () -> Void

    init(onResume: @escaping @Sendable () -> Void) {
        self.onResume = onResume
        super.init()
    }

    override func resume() {
        onResume()
    }
}
