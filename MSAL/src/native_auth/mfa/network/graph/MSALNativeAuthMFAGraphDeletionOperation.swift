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

/// Retains the validated destination while the manager acquires the token and rechecks the registration.
internal final class MSALNativeAuthMFAGraphDeletionOperation: MSALNativeAuthMFAGraphDeleting {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    typealias Builder = (URLRequest, URL, MSALTokenProviderParameters, MSALTokenProviderResult) throws -> MSALNativeAuthMFAGraphDeletionRequest
    let tokenParameters: MSALTokenProviderParameters
    private let endpoint: URL
    private let build: Builder
    private var hasStarted = false

    init(account: MSALNativeAuthMFAAccountRecord, build: @escaping Builder = MSALNativeAuthMFAGraphDeletionRequest.init) throws {
        guard let host = account.endpoint.host?.lowercased(),
              host.hasSuffix(".microsoft.com") || host.hasSuffix(".phonefactor.net") else {
            throw Failure.unsupportedDeletionCloud
        }
        guard UUID(uuidString: account.tenantId) != nil, UUID(uuidString: account.objectId) != nil,
              let authority = URL(string: "https://login.microsoftonline.com/" + account.tenantId) else {
            throw Failure.invalidResponse
        }
        tokenParameters = MSALTokenProviderParameters(
            authorityURL: authority,
            scopes: ["https://graph.microsoft.com/UserAuthenticationMethod.ReadWrite"],
            claimsRequestJSON: #"{"access_token":{"amr":{"essential":true,"values":["ngcmfa"]}}}"#,
            tenantId: account.tenantId, objectId: account.objectId, loginHint: account.username,
            correlationId: MSALNativeAuthMFARequestContext.correlationId ?? UUID()
        )
        guard let endpoint = URL(string:
            "https://graph.microsoft.com/v1.0/users/\(account.objectId)/authentication/microsoftAuthenticatorMethods/\(account.phoneAppDetailId)"
        ) else { throw Failure.invalidResponse }
        try MSALNativeAuthMFAEndpoint.validateGraphDeletion(endpoint)
        self.endpoint = endpoint
        self.build = build
    }

    /// Keeps the mutable request on the manager's actor while the shared executor bridges the callback API.
    func send(
        tokenResult: MSALTokenProviderResult,
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
        guard !hasStarted else { throw Failure.operationInProgress }
        hasStarted = true
        try Task.checkCancellation()
        var wire = URLRequest(url: endpoint)
        wire.httpMethod = "DELETE"
        let request = try build(wire, endpoint, tokenParameters, tokenResult)
        _ = try await MSALNativeAuthMFAHttpRequest.send(request, returning: Int.self, isolation: isolation)
    }
}
