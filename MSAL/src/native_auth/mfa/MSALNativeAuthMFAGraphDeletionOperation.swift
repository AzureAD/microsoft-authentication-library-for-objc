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

/// Acquires a delegated token and submits the Graph DELETE after the manager rechecks the registration.
internal final class MSALNativeAuthMFAGraphDeletionOperation {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    typealias Builder = (URL, UUID, String) throws -> MSALNativeAuthMFAGraphDeletionRequest
    typealias Submit = (String, isolated (any Actor)?) async throws -> Void
    let tokenParameters: MSALTokenProviderParameters
    private let submit: Submit
    private var hasStarted = false

    convenience init(account: MSALNativeAuthMFAAccountRecord, correlationId: UUID, build: @escaping Builder = {
        try MSALNativeAuthMFAGraphDeletionRequest(endpoint: $0, correlationId: $1, accessToken: $2)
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
            correlationId: correlationId
        )
        guard let endpoint = URL(string:
            "https://graph.microsoft.com/v1.0/users/\(account.objectId)/authentication/microsoftAuthenticatorMethods/\(account.phoneAppDetailId)"
        ) else { throw Failure.invalidResponse }
        try MSALNativeAuthMFAEndpoint.validateGraphDeletion(endpoint)
        self.init(tokenParameters: tokenParameters) { accessToken, isolation in
            let request = try build(endpoint, correlationId, accessToken)
            defer { request.sessionManager.session.finishTasksAndInvalidate() }
            try Task.checkCancellation()
            let result = await request.sendAsync(isolation: isolation)
            let response = try result.mapError(MSALNativeAuthMFAHttpErrorHandler.callbackError).get()
            guard response is Int else { throw Failure.invalidResponse }
        }
    }

    init(tokenParameters: MSALTokenProviderParameters, submit: @escaping Submit) {
        self.tokenParameters = tokenParameters
        self.submit = submit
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
        try validateToken(token)
        try await submit(token.accessToken, isolation)
    }

    private func validateToken(_ result: MSALTokenProviderResult) throws {
        guard let tenantId = tokenParameters.tenantId, let objectId = tokenParameters.objectId,
              result.tenantId.caseInsensitiveCompare(tenantId) == .orderedSame,
              result.objectId.caseInsensitiveCompare(objectId) == .orderedSame,
              result.authorityURL.scheme == "https", result.authorityURL.host == tokenParameters.authorityURL.host else {
            throw Failure.deletionAccountMismatch
        }

        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard !result.accessToken.isEmpty,
              !result.accessToken.unicodeScalars.contains(where: { forbidden.contains($0) }),
              let expires = result.expiresOn, expires > Date(),
              result.authenticationScheme.caseInsensitiveCompare("Bearer") == .orderedSame,
              let requestedScope = tokenParameters.scopes.first,
              result.scopes.contains(where: {
                  $0.caseInsensitiveCompare("UserAuthenticationMethod.ReadWrite") == .orderedSame
                      || $0.caseInsensitiveCompare(requestedScope) == .orderedSame
              }) else { throw Failure.invalidDeletionToken }
    }
}
