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

    private static let supportedHostSuffixes = [".microsoft.com", ".phonefactor.net"]
    private static let authorityBaseURL = "https://login.microsoftonline.com/"
    private static let deletionPermission = "UserAuthenticationMethod.ReadWrite"
    private static let deletionScope = "https://graph.microsoft.com/\(deletionPermission)"
    private static let mfaClaimsRequestJSON = #"{"access_token":{"amr":{"essential":true,"values":["ngcmfa"]}}}"#
    private static let httpsScheme = "https"
    private static let bearerScheme = "Bearer"

    typealias Submit = (_ accessToken: String, _ isolation: isolated (any Actor)?) async throws -> Void

    let tokenParameters: MSALTokenProviderParameters
    private let submit: Submit
    private var hasStarted = false

    convenience init(account: MSALNativeAuthMFAAccountRecord, correlationId: UUID) throws {
        let parameters = try Self.tokenParameters(for: account, correlationId: correlationId)
        let objectId = account.objectId
        let phoneAppDetailId = account.phoneAppDetailId

        self.init(tokenParameters: parameters) { accessToken, isolation in
            let request = try MSALNativeAuthMFAGraphDeletionRequest(
                objectId: objectId,
                phoneAppDetailId: phoneAppDetailId,
                correlationId: correlationId,
                accessToken: accessToken
            )
            _ = try await request.sendMFARequest(expecting: Int.self, isolation: isolation)
        }
    }

    init(tokenParameters: MSALTokenProviderParameters, submit: @escaping Submit) {
        self.tokenParameters = tokenParameters
        self.submit = submit
    }

    static func tokenParameters(for account: MSALNativeAuthMFAAccountRecord, correlationId: UUID) throws -> MSALTokenProviderParameters {
        guard let host = account.endpoint.host?.lowercased(),
              supportedHostSuffixes.contains(where: host.hasSuffix) else {
            throw Failure.unsupportedDeletionCloud
        }

        guard UUID(uuidString: account.tenantId) != nil,
              let authority = URL(string: authorityBaseURL + account.tenantId) else {
            throw Failure.invalidResponse
        }

        return MSALTokenProviderParameters(
            authorityURL: authority,
            scopes: [deletionScope],
            claimsRequestJSON: mfaClaimsRequestJSON,
            tenantId: account.tenantId,
            objectId: account.objectId,
            loginHint: account.username,
            correlationId: correlationId
        )
    }

    func execute(
        tokenProvider: any MSALTokenProvider,
        isolation: isolated (any Actor)? = #isolation,
        beforeSubmission: () throws -> Void
    ) async throws {
        guard !hasStarted else {
            throw Failure.operationInProgress
        }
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
        guard let tenantId = tokenParameters.tenantId,
              let objectId = tokenParameters.objectId,
              result.tenantId.caseInsensitiveCompare(tenantId) == .orderedSame,
              result.objectId.caseInsensitiveCompare(objectId) == .orderedSame,
              result.authorityURL.scheme == Self.httpsScheme,
              result.authorityURL.host == tokenParameters.authorityURL.host else {
            throw Failure.deletionAccountMismatch
        }

        let invalidTokenCharacters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard !result.accessToken.isEmpty,
              !result.accessToken.unicodeScalars.contains(where: { invalidTokenCharacters.contains($0) }),
              let expiresOn = result.expiresOn,
              expiresOn > Date(),
              result.authenticationScheme.caseInsensitiveCompare(Self.bearerScheme) == .orderedSame else {
            throw Failure.invalidDeletionToken
        }

        guard let requestedScope = tokenParameters.scopes.first,
              result.scopes.contains(where: { scope in
                  scope.caseInsensitiveCompare(Self.deletionPermission) == .orderedSame
                      || scope.caseInsensitiveCompare(requestedScope) == .orderedSame
              }) else {
            throw Failure.invalidDeletionToken
        }
    }
}
