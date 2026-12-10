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

/// Acquires a delegated token and submits the Graph DELETE after the manager rechecks the registration.
internal final class MSALNativeAuthMFAGraphDeletionOperation {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    typealias Builder = (URL, MSALTokenProviderParameters, MSALTokenProviderResult) throws -> any MSALNativeAuthMFAGraphDeleting
    let tokenParameters: MSALTokenProviderParameters
    private let makeRequest: (MSALTokenProviderResult) throws -> any MSALNativeAuthMFAGraphDeleting
    private var hasStarted = false

    convenience init(account: MSALNativeAuthMFAAccountRecord, build: @escaping Builder = {
        try MSALNativeAuthMFAGraphDeletionRequest(endpoint: $0, parameters: $1, token: $2)
    }) throws {
        guard let host = account.endpoint.host?.lowercased(),
              host.hasSuffix(".microsoft.com") || host.hasSuffix(".phonefactor.net") else {
            throw Failure.unsupportedDeletionCloud
        }
        guard UUID(uuidString: account.tenantId) != nil, UUID(uuidString: account.objectId) != nil,
              let authority = URL(string: "https://login.microsoftonline.com/" + account.tenantId) else {
            throw Failure.invalidResponse
        }
        let tokenParameters = MSALTokenProviderParameters(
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
        self.init(tokenParameters: tokenParameters) { token in try build(endpoint, tokenParameters, token) }
    }

    init(
        tokenParameters: MSALTokenProviderParameters,
        makeRequest: @escaping (MSALTokenProviderResult) throws -> any MSALNativeAuthMFAGraphDeleting
    ) {
        self.tokenParameters = tokenParameters
        self.makeRequest = makeRequest
    }

    func execute(
        tokenProvider: any MSALTokenProvider,
        isolation: isolated (any Actor)? = #isolation,
        beforeSubmission: () throws -> Void
    ) async throws {
        guard !hasStarted else { throw Failure.operationInProgress }
        hasStarted = true
        try Task.checkCancellation()
        let token: MSALTokenProviderResult
        do {
            token = try await tokenProvider.getAccessToken(parameters: tokenParameters)
        } catch {
            throw MSALNativeAuthMFATokenProviderError(underlying: error)
        }
        try Task.checkCancellation()
        try beforeSubmission()
        let request = try makeRequest(token)
        try await request.execute(isolation: isolation)
    }
}
