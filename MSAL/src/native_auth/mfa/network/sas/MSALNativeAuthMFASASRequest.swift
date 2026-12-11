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
    func validate(_ request: URLRequest) throws
    func validateSASResponse(_ response: HTTPURLResponse) throws
}

internal class MSALNativeAuthMFASASRequest: MSIDHttpRequest {
    init(
        endpoint: URL,
        envelope: MSALNativeAuthMFAXml,
        headers: [String: String],
        route: any MSALNativeAuthMFASASRoute,
        correlationId: UUID
    ) throws {
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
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
            responseSerializer: MSALNativeAuthMFAXmlResponseSerializer(route)
        )
    }

    func execute(isolation: isolated (any Actor)? = #isolation) async throws -> MSALNativeAuthMFAXml {
        defer { sessionManager.session.finishTasksAndInvalidate() }

        try Task.checkCancellation()
        let result = await sendAsync(isolation: isolation)
        let serialized = try result.mapError(MSALNativeAuthMFAHttpErrorHandler.callbackError).get()

        guard let response = serialized as? MSALNativeAuthMFAHttpResponse<MSALNativeAuthMFAXml> else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        return response.value
    }
}

internal final class MSALNativeAuthMFAXmlResponseSerializer: NSObject, MSIDResponseSerialization {
    private let route: any MSALNativeAuthMFASASRoute

    init(_ route: any MSALNativeAuthMFASASRoute) {
        self.route = route
    }

    func responseObject(for response: HTTPURLResponse?, data: Data?, context: MSIDRequestContext?) throws -> Any {
        guard let response else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        try route.validateSASResponse(response)

        // Core buffers before serialization. This bounds parsing input, not download-time memory.
        guard response.expectedContentLength <= 1_048_576, let data else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        return try MSALNativeAuthMFAHttpResponse(MSALNativeAuthMFAXml.parse(data))
    }
}
