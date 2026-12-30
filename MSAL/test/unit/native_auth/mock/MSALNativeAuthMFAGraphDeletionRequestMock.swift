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

// Replaces only HTTP delivery: the real serializers, error handler and async bridge still run.
final class MSALNativeAuthMFAHttpCompletionMock: Sendable {
    enum CancellationOrder: Sendable, Equatable {
        case none
        case beforeCompletion
        case afterCompletion
    }

    let statusCode: Int
    let cancellationOrder: CancellationOrder
    let transportError: NSError?
    let bypassErrorHandler: Bool
    let sendCount = MSALNativeAuthMFAMockState(0)

    init(
        statusCode: Int,
        cancellationOrder: CancellationOrder,
        transportError: NSError? = nil,
        bypassErrorHandler: Bool = false
    ) {
        self.statusCode = statusCode
        self.cancellationOrder = cancellationOrder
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
            if cancellationOrder == .beforeCompletion {
                withUnsafeCurrentTask { $0?.cancel() }
            }

            completion?(response, error)

            if cancellationOrder == .afterCompletion {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        if bypassErrorHandler {
            deliver(nil, transportError)
        } else {
            handler.handleError(
                transportError,
                httpResponse: response,
                data: Data("<response/>".utf8),
                httpRequest: request,
                responseSerializer: serializer,
                externalSSOContext: nil,
                context: request.context,
                completionBlock: deliver
            )
        }
    }

    func sendSAS(isolation: isolated (any Actor)? = #isolation) async throws -> MSALNativeAuthMFAXMLElement {
        guard let url = URL(string: "https://sas.microsoft.com/pad") else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }
        let request = try MSALNativeAuthMFASerializedSASRequestMock(endpoint: url, completion: self)
        return try await request.sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self, isolation: isolation).xml
    }
}

final class MSALNativeAuthMFASerializedGraphRequestMock: MSALNativeAuthMFAGraphDeletionRequest {
    private let completion: MSALNativeAuthMFAHttpCompletionMock

    init(
        objectId: String,
        phoneAppDetailId: String,
        correlationId: UUID,
        accessToken: String,
        completion: MSALNativeAuthMFAHttpCompletionMock
    ) throws {
        self.completion = completion
        try super.init(objectId: objectId, phoneAppDetailId: phoneAppDetailId, correlationId: correlationId, accessToken: accessToken)
    }

    override func send(_ completionBlock: MSIDHttpRequestDidCompleteBlock!) {
        completion.complete(self, completion: completionBlock)
    }
}

private final class MSALNativeAuthMFASerializedSASRequestMock: MSALNativeAuthMFASASRequest {
    private let completion: MSALNativeAuthMFAHttpCompletionMock

    init(endpoint: URL, completion: MSALNativeAuthMFAHttpCompletionMock) throws {
        self.completion = completion
        try super.init(
            endpoint: endpoint,
            envelope: MSALNativeAuthMFAXMLElement(name: "request"),
            headers: [:],
            route: MSALNativeAuthSASLegacyRoute.phoneApp,
            correlationId: UUID()
        )
    }

    override func send(_ completionBlock: MSIDHttpRequestDidCompleteBlock!) {
        completion.complete(self, completion: completionBlock)
    }
}

// Fake delivery below Core so request serialization and response handling still run.
final class MSALNativeAuthMFAURLSessionMock: URLSession, @unchecked Sendable {
    struct State: Sendable {
        var statusCode = 204
        var responseHeaders: [String: String]?
        var responseBody = Data()
        var cancelBeforeTaskCreation = false
        var cancelAfterCompletion = false
        var respondToRequest: (@Sendable (URLRequest) async throws -> Data)?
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
                  let response = HTTPURLResponse(url: url, statusCode: snapshot.statusCode, httpVersion: nil, headerFields: snapshot.responseHeaders) else {
                completionHandler(nil, nil, MSALNativeAuthMFAError.Reason.invalidResponse)
                return
            }
            if let respond = snapshot.respondToRequest {
                Task {
                    do {
                        let data = try await respond(request)
                        completionHandler(data, response, nil)
                    } catch {
                        completionHandler(nil, nil, error)
                    }
                }
            } else {
                completionHandler(snapshot.responseBody, response, nil)
                if snapshot.cancelAfterCompletion {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
    }

    override func finishTasksAndInvalidate() {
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

extension MSALNativeAuthSASLegacyClient {
    init(mockSession: MSALNativeAuthMFAURLSessionMock) {
        self.init(makeSessionManager: {
            guard let manager = MSALNativeAuthMFAURLSessionManagerMock(session: mockSession) else {
                throw MSALNativeAuthMFAError.Reason.transportFailure
            }
            return manager
        })
    }

    init(respondToRequest: @escaping @Sendable (URLRequest) async throws -> Data) {
        let session = MSALNativeAuthMFAURLSessionMock()
        session.state.withValue {
            $0.statusCode = 200
            $0.respondToRequest = respondToRequest
        }
        self.init(mockSession: session)
    }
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
