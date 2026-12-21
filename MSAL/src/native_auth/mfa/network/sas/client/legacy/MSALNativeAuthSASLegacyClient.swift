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
    typealias Route = MSALNativeAuthSASLegacyRoute
    typealias PhoneAppResponse = MSALNativeAuthSASPhoneAppResponse
    typealias ValidationResponse = MSALNativeAuthSASValidateDeviceTokenResponse
    typealias DiscoveryResponse = MSALNativeAuthSASLegacyCheckForAuthenticationResponse
    typealias ChallengeResponse = MSALNativeAuthSASLegacyAuthenticationChallengeResponse
    typealias DecisionRequest = MSALNativeAuthSASLegacyDecisionRequest

    // MARK: - Dependencies

    let makeSessionManager: @Sendable () throws -> MSIDURLSessionManager
    private let endpointCache = MSALNativeAuthSASLegacyEndpointCache()
    let appLockEnabled: Bool
    var phoneAppRoute: any MSALNativeAuthMFASASRoute { Route.phoneApp }

    // MARK: - Initialization

    init(
        appLockEnabled: Bool = true,
        makeSessionManager: @escaping @Sendable () throws -> MSIDURLSessionManager = { try MSALNativeAuthMFARequestConfigurator.makeSessionManager() }
    ) {
        self.appLockEnabled = appLockEnabled
        self.makeSessionManager = makeSessionManager
    }

    // MARK: - MSALNativeAuthSASClient

    func activate(code: String, endpoint: URL, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let request = try MSALNativeAuthSASLegacyActivateRequest(
            code: code,
            token: token,
            deviceName: deviceName,
            endpoint: Route.activation.url(endpoint.absoluteString),
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: MSALNativeAuthSASActivationResponse.self)
        return try MSALNativeAuthSASActivateResponse.parse(response)
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let request = try MSALNativeAuthSASConfirmActivationRequest(
            code: code,
            endpoint: Route.activation.url(endpoint.absoluteString),
            route: Route.activation,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: MSALNativeAuthSASActivationResponse.self)
        return try response.registrationId()
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        let request = try MSALNativeAuthSASLegacyStartDeviceTokenChangeRequest(
            account: account,
            token: token,
            environment: environment,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        try response.validateTokenChangeStart()
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        let request = try MSALNativeAuthSASLegacyCompleteDeviceTokenChangeRequest(
            account: account,
            token: token,
            counter: counter,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        try MSALNativeAuthSASCompleteDeviceTokenChangeResponse.validate(response, registrationId: account.phoneAppDetailId)
    }

    func notificationEndpoint(_ value: String) throws -> URL {
        try MSALNativeAuthSASLegacyEndpointValidator.notification(value)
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

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASLegacyGetEndpointsResponse {
        let request = try MSALNativeAuthSASLegacyGetEndpointsRequest(
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        return try MSALNativeAuthSASLegacyGetEndpointsResponse(xml: response.xml)
    }

    private func endpoint(for scope: String, in endpoints: MSALNativeAuthSASLegacyGetEndpointsResponse) throws -> URL {
        try MSALNativeAuthSASLegacyEndpointValidator.phoneApp(endpoints.urlsByReplicationScope[scope] ?? endpoints.defaultURL)
    }
}
