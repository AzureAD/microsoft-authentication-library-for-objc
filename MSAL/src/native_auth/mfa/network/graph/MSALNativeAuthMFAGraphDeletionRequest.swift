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

internal class MSALNativeAuthMFAGraphDeletionRequest: MSIDHttpRequest {
    private typealias Failure = MSALNativeAuthMFAError.Reason

    init(objectId: String, phoneAppDetailId: String, correlationId: UUID, accessToken: String) throws {
        let literalCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~"))
        guard let user = objectId.addingPercentEncoding(withAllowedCharacters: literalCharacters),
              let method = phoneAppDetailId.addingPercentEncoding(withAllowedCharacters: literalCharacters) else {
            throw Failure.invalidResponse
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "graph.microsoft.com"
        components.percentEncodedPath = "/v1.0/users/\(user)/authentication/microsoftAuthenticatorMethods/\(method)"
        guard let endpoint = components.url else {
            throw Failure.invalidResponse
        }

        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "DELETE"
        urlRequest.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")

        super.init()

        try MSALNativeAuthMFARequestConfigurator.configure(
            self,
            urlRequest: urlRequest,
            correlationId: correlationId,
            responseSerializer: MSALNativeAuthMFAGraphDeletionSerializer()
        )
    }

    func submit(isolation: isolated (any Actor)?) async throws {
        defer { sessionManager.session.finishTasksAndInvalidate() }

        try Task.checkCancellation()
        let result = await sendAsync(isolation: isolation)
        let response = try result.mapError(MSALNativeAuthMFAHttpErrorHandler.callbackError).get()

        guard response is Int else {
            throw Failure.invalidResponse
        }
    }
}
