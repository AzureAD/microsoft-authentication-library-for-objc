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

internal protocol MSALNativeAuthMFASASRoute: Sendable {
    func url(_ value: String) throws -> URL
    func validateHeaders(_ response: HTTPURLResponse) throws
}

internal extension MSALNativeAuthMFASASRoute {
    func validate(_ request: URLRequest) throws {
        guard let endpoint = request.url, request.httpMethod == MSALNativeAuthMFASASRequest.postMethod,
              request.httpBody != nil else { throw MSALNativeAuthMFAError.Reason.invalidResponse }
        _ = try url(endpoint.absoluteString)
    }

    func validateSASResponse(_ response: HTTPURLResponse) throws {
        let httpOK = 200
        guard response.statusCode == httpOK else {
            throw MSALNativeAuthMFAError.Reason.httpFailure(statusCode: response.statusCode)
        }
        try validateHeaders(response)
    }
}

internal class MSALNativeAuthMFASASRequest: MSALNativeAuthMFAHttpRequest {
    static let maximumURLBytes = 4096
    typealias XML = MSALNativeAuthMFAXMLElement
    typealias SessionFactory = () throws -> MSIDURLSessionManager
    fileprivate static let postMethod = "POST"

    init(
        endpoint: URL,
        envelope: XML,
        headers: [String: String],
        route: any MSALNativeAuthMFASASRoute,
        correlationId: UUID,
        makeSessionManager: SessionFactory = MSALNativeAuthMFARequestConfigurator.makeSessionManager
    ) throws {
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = Self.postMethod
        urlRequest.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        urlRequest.httpBody = Data(envelope.encoded.utf8)
        try route.validate(urlRequest)

        super.init()

        try MSALNativeAuthMFARequestConfigurator.configure(
            self,
            urlRequest: urlRequest,
            correlationId: correlationId,
            responseSerializer: MSALNativeAuthMFASASResponseSerializer(route),
            makeSessionManager: makeSessionManager
        )
    }
}
