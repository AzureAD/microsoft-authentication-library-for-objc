//------------------------------------------------------------------------------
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
//------------------------------------------------------------------------------

import Foundation
@_implementationOnly import MSAL_Private

internal struct MSALNativeAuthSASEEIDClient: MSALNativeAuthSASBaseClient {
    typealias Failure = MSALNativeAuthMFAError.Reason
    typealias Route = MSALNativeAuthSASEEIDRoute

    // MARK: - Dependencies

    let format: MSALNativeAuthSASEEIDRequestFormat
    let makeSessionManager: @Sendable () throws -> MSIDURLSessionManager

    // MARK: - Initialization

    init(
        clientId: UUID,
        makeSessionManager: @escaping @Sendable () throws -> MSIDURLSessionManager = { try MSALNativeAuthMFARequestConfigurator.makeSessionManager() }
    ) {
        format = MSALNativeAuthSASEEIDRequestFormat(clientId: clientId)
        self.makeSessionManager = makeSessionManager
    }

    // MARK: - MSALNativeAuthSASClient

    let appLockEnabled = true
    var validationObjectIdKey: String? { "userObjectId" }

    func notificationEndpoint(_ value: String) throws -> URL {
        try Route.notification(value)
    }

    func applyActivationRouting(_ activation: MSALNativeAuthSASActivationResult, to account: inout MSALNativeAuthMFAAccountRecord) {
        account.replicationScope = activation.replicationScope ?? ""
        account.routingHint = activation.routingHint ?? ""
        account.countryCode = activation.countryCode ?? ""
    }

    func resolveAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL,
        pushFields _: [String: String] = [:], accounts _: [MSALNativeAuthMFAAccountRecord] = []
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        _ = try MSALNativeAuthMFADeviceToken.environment(of: token)
        let polling = account != nil && counter != nil && guid.isEmpty
        let push = account == nil && counter == nil && UUID(uuidString: guid) != nil
        guard polling || push else { throw Failure.invalidSession }
        let response = try await fetchChallenge(guid: guid, token: token, account: account, counter: counter, endpoint: endpoint)
        return try format.responses.fetchedChallenge(response, guid: guid, account: account, endpoint: endpoint)
    }

    func resolveEndpoint(for account: MSALNativeAuthMFAAccountRecord) async throws -> URL {
        try Task.checkCancellation()
        return try Route.phoneApp.url(account.endpoint.absoluteString)
    }

    func invalidateEndpoints(for _: MSALNativeAuthMFAAccountRecord) {}
}
