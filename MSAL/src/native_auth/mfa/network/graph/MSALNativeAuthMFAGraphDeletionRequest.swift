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

    convenience init(endpoint: URL, correlationId: UUID, accessToken: String) throws {
        var wire = URLRequest(url: endpoint)
        wire.httpMethod = "DELETE"
        try self.init(wire, endpoint: endpoint, correlationId: correlationId, accessToken: accessToken)
    }

    init(_ wire: URLRequest, endpoint: URL, correlationId: UUID, accessToken: String) throws {
        guard wire.url == endpoint else { throw Failure.untrustedEndpoint }
        try MSALNativeAuthMFAEndpoint.validateGraphDeletion(endpoint)
        guard wire.httpMethod == "DELETE", wire.httpBody == nil, wire.httpBodyStream == nil else { throw Failure.invalidResponse }
        var wire = wire
        wire.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        super.init()
        try MSALNativeAuthMFARequestConfigurator.configure(
            self, urlRequest: wire, correlationId: correlationId, responseSerializer: MSALNativeAuthMFAGraphDeletionSerializer()
        )
    }

    func execute(isolation: isolated (any Actor)?) async throws {
        _ = try await MSALNativeAuthMFAHttpRequest.send(self, returning: Int.self, isolation: isolation)
    }
}
