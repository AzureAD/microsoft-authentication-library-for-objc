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

internal struct MSALNativeAuthSASLegacyClient: MSALNativeAuthSASBaseClient {
    // MARK: - Dependencies

    let makeSessionManager: @Sendable () throws -> MSIDURLSessionManager
    private let endpointCache = MSALNativeAuthSASLegacyEndpointCache()
    let format: MSALNativeAuthSASLegacyRequestFormat

    // MARK: - Initialization

    init(
        appLockEnabled: Bool = true,
        makeSessionManager: @escaping @Sendable () throws -> MSIDURLSessionManager = { try MSALNativeAuthMFARequestConfigurator.makeSessionManager() }
    ) {
        format = MSALNativeAuthSASLegacyRequestFormat(appLockEnabled: appLockEnabled)
        self.makeSessionManager = makeSessionManager
    }

    // MARK: - MSALNativeAuthSASClient

    var appLockEnabled: Bool { format.appLockEnabled }

    func notificationEndpoint(_ value: String) throws -> URL {
        try MSALNativeAuthSASLegacyEndpointValidator.notification(value)
    }

    func resolveAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL,
        pushFields: [String: String] = [:], accounts: [MSALNativeAuthMFAAccountRecord] = []
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        if !pushFields.isEmpty, let challenge = try authenticationChallenge(
            from: pushFields, guid: guid, accounts: accounts, endpoint: endpoint
        ) {
            return challenge
        }

        let response = try await fetchChallenge(guid: guid, token: token, account: account, counter: counter, endpoint: endpoint)
        let challenge = try MSALNativeAuthSASAuthenticationResult(xml: response.xml, expectedGuid: guid)
        guard appLockEnabled || !challenge.requiresAppLock else { throw MSALNativeAuthMFAError.Reason.unsupportedPolicy }
        return challenge
    }

    func resolveEndpoint(for account: MSALNativeAuthMFAAccountRecord) async throws -> URL {
        let key = account.endpoint.absoluteString
        let snapshot = endpointCache.snapshot(for: key)
        if let endpoints = snapshot.endpoints {
            return try endpoint(for: account.replicationScope, in: endpoints)
        }
        guard !account.replicationScope.isEmpty else { return account.endpoint }
        let endpoints = try await getEndpoints(endpoint: account.endpoint)
        let selected = try endpoint(for: account.replicationScope, in: endpoints)
        endpointCache.store(endpoints, for: key, generation: snapshot.generation)
        return selected
    }

    func invalidateEndpoints(for account: MSALNativeAuthMFAAccountRecord) {
        endpointCache.invalidate(account.endpoint.absoluteString)
    }

    // MARK: - Legacy helpers

    func authenticationChallenge(
        from fields: [String: String], guid: String,
        accounts: [MSALNativeAuthMFAAccountRecord], endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        _ = try MSALNativeAuthSASLegacyEndpointValidator.phoneApp(endpoint.absoluteString)
        guard let enhanced = try MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: accounts, allowsAppLock: appLockEnabled
        ) else { return nil }
        return MSALNativeAuthSASAuthenticationResult(enhanced: enhanced, guid: guid)
    }

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASLegacyGetEndpointsResponse {
        let request = try MSALNativeAuthSASLegacyGetEndpointsRequest(
            endpoint: endpoint,
            format: format, makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try MSALNativeAuthSASLegacyGetEndpointsResponse(xml: response.xml)
    }

    private func endpoint(for scope: String, in endpoints: MSALNativeAuthSASLegacyGetEndpointsResponse) throws -> URL {
        try MSALNativeAuthSASLegacyEndpointValidator.phoneApp(endpoints.urlsByReplicationScope[scope] ?? endpoints.defaultURL)
    }
}
