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
    typealias Route = MSALNativeAuthSASEEIDRoute
    typealias PhoneAppResponse = MSALNativeAuthSASEEIDPhoneAppResponse
    typealias ValidationResponse = MSALNativeAuthSASEEIDValidateDeviceTokenResponse
    typealias DiscoveryResponse = MSALNativeAuthSASEEIDCheckForAuthenticationResponse
    typealias ChallengeResponse = MSALNativeAuthSASEEIDAuthenticationChallengeResponse
    typealias DecisionRequest = MSALNativeAuthSASEEIDDecisionRequest

    // MARK: - Dependencies

    private let clientId: UUID
    let appLockEnabled: Bool
    var phoneAppRoute: any MSALNativeAuthMFASASRoute { Route.phoneApp }
    let makeSessionManager: @Sendable () throws -> MSIDURLSessionManager

    // MARK: - Initialization

    init(
        clientId: UUID,
        appLockEnabled: Bool = true,
        makeSessionManager: @escaping @Sendable () throws -> MSIDURLSessionManager = { try MSALNativeAuthMFARequestConfigurator.makeSessionManager() }
    ) {
        self.clientId = clientId
        self.appLockEnabled = appLockEnabled
        self.makeSessionManager = makeSessionManager
    }

    // MARK: - MSALNativeAuthSASClient

    func activate(code: String, endpoint: URL, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let request = try MSALNativeAuthSASEEIDActivateRequest(
            code: code,
            token: token,
            deviceName: deviceName,
            bundleId: packageName(),
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: MSALNativeAuthSASEEIDActivationResponse.self)
        return try MSALNativeAuthSASEEIDActivateResponse.parse(response)
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let request = try MSALNativeAuthSASConfirmActivationRequest(
            code: code,
            endpoint: endpoint,
            route: Route.activation,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: MSALNativeAuthSASEEIDActivationResponse.self)
        return try response.registrationId()
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        let request = try MSALNativeAuthSASEEIDStartDeviceTokenChangeRequest(
            account: account,
            token: token,
            environment: environment,
            clientId: clientId,
            packageName: packageName(),
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        try response.validateTokenChangeStart()
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        let request = try MSALNativeAuthSASEEIDCompleteDeviceTokenChangeRequest(
            account: account,
            token: token,
            counter: counter,
            clientId: clientId,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        try MSALNativeAuthSASEEIDCompleteDeviceTokenChangeResponse.validate(response, registrationId: account.phoneAppDetailId)
    }

    func notificationEndpoint(_ value: String) throws -> URL {
        try Route.notification(value)
    }

    func resolveEndpoint(for account: MSALNativeAuthMFAAccountRecord) async throws -> URL {
        try Task.checkCancellation()
        return try Route.phoneApp.url(account.endpoint.absoluteString)
    }

    func invalidateEndpoints(for _: MSALNativeAuthMFAAccountRecord) {}

    private func packageName() throws -> String {
        guard let identifier = Bundle.main.bundleIdentifier,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MSALNativeAuthMFAError.Reason.invalidActivationInput
        }
        return identifier
    }
}
