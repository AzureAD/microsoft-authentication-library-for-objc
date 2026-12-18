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

internal struct MSALNativeAuthSASLegacyClient: MSALNativeAuthSASClient {
    // MARK: - Dependencies

    private let makeSessionManager: @Sendable () throws -> MSIDURLSessionManager
    private let endpointCache = MSALNativeAuthSASEndpointCache()
    let appLockEnabled: Bool

    // MARK: - Initialization

    init(
        appLockEnabled: Bool = true,
        makeSessionManager: @escaping @Sendable () throws -> MSIDURLSessionManager = { try MSALNativeAuthMFARequestConfigurator.makeSessionManager() }
    ) {
        self.appLockEnabled = appLockEnabled
        self.makeSessionManager = makeSessionManager
    }

    // MARK: - Enrollment

    func activate(code: String, endpoint: URL, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let request = try MSALNativeAuthSASLegacyActivateRequest(
            code: code,
            token: token,
            deviceName: deviceName,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try MSALNativeAuthSASActivationResult(xml: response.xml)
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let request = try MSALNativeAuthSASLegacyConfirmActivationRequest(
            code: code,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try response.registrationId()
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        let request = try MSALNativeAuthSASLegacyValidateDeviceTokenRequest(
            guid: guid,
            token: token,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try MSALNativeAuthSASValidationResult(xml: response.xml)
    }

    // MARK: - Device token rotation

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

        let response = try await request.sendSASRequest()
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

        let response = try await request.sendSASRequest()
        try response.validateTokenChangeCompletion(registrationId: account.phoneAppDetailId)
    }

    // MARK: - Authentication challenge discovery

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        let request = try MSALNativeAuthSASLegacyCheckForAuthenticationRequest(
            account: account,
            previousToken: previousToken,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try MSALNativeAuthSASPendingAuthentication(response: response)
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

        let request = try MSALNativeAuthSASLegacyAuthenticationChallengeRequest(
            guid: guid,
            token: token,
            account: account,
            counter: counter,
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        var challenge = try MSALNativeAuthSASAuthenticationResult(xml: response.xml, expectedGuid: guid)
        // Incomplete pushes still carry policy even when SAS must supply the remaining details.
        challenge.requiresAppLock = challenge.requiresAppLock || MSALNativeAuthMFANotification.requiresAppLock(pushFields)
        guard appLockEnabled || !challenge.requiresAppLock else { throw MSALNativeAuthMFAError.Reason.unsupportedPolicy }
        return challenge
    }

    func authenticationChallenge(
        from fields: [String: String], guid: String,
        accounts: [MSALNativeAuthMFAAccountRecord], endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        _ = try MSALNativeAuthSASEndpointValidator.phoneApp(endpoint.absoluteString)
        guard let enhanced = try MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: accounts, allowsAppLock: appLockEnabled
        ) else { return nil }
        return MSALNativeAuthSASAuthenticationResult(enhanced: enhanced, guid: guid)
    }

    // MARK: - Authentication decisions

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed
    ) async throws -> MSALNativeAuthMFADecision {
        let request = try MSALNativeAuthSASLegacyPinValidationRequest(
            guid: challenge.guid,
            token: token,
            account: account,
            number: number,
            appLockUsed: appLockUsage(appLockEvidence, challenge: challenge, approving: true),
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try response.numberMatchingDecision()
    }

    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, approved: Bool, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed
    ) async throws {
        let request = try MSALNativeAuthSASLegacyAuthenticationResultRequest(
            guid: challenge.guid,
            token: token,
            account: account,
            approved: approved,
            appLockUsed: appLockUsage(appLockEvidence, challenge: challenge, approving: approved),
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        try response.validateAuthenticationResult()
    }

    private func appLockUsage(
        _ evidence: MSALNativeAuthMFAAppLockEvidence,
        challenge: MSALNativeAuthSASAuthenticationResult,
        approving: Bool
    ) throws -> Bool? {
        let used = try evidence.validatedUsage(for: challenge, approving: approving)
        guard appLockEnabled || (!challenge.requiresAppLock && !used) else {
            throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
        }
        return appLockEnabled ? used : nil
    }

    // MARK: - Endpoint resolution

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASGetEndpointsResponse {
        let request = try MSALNativeAuthSASLegacyGetEndpointsRequest(
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try MSALNativeAuthSASGetEndpointsResponse(xml: response.xml)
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

    private func endpoint(for scope: String, in endpoints: MSALNativeAuthSASGetEndpointsResponse) throws -> URL {
        try MSALNativeAuthSASEndpointValidator.phoneApp(endpoints.urlsByReplicationScope[scope] ?? endpoints.defaultURL)
    }
}
