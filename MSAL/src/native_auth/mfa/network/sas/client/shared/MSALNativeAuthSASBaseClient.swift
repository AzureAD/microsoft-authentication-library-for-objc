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

internal protocol MSALNativeAuthSASBaseClient: MSALNativeAuthSASClient {
    associatedtype Route: MSALNativeAuthMFASASRoute
    associatedtype ActivateRequest: MSALNativeAuthSASActivateRequest
    associatedtype ActivationResponse: MSALNativeAuthSASActivationResponse
    associatedtype ActivateResponse: MSALNativeAuthSASActivateResponse
    associatedtype StartRequest: MSALNativeAuthSASStartTokenChangeBuilding
    associatedtype CompletionResponse: MSALNativeAuthSASCompleteDeviceTokenChangeResponse
    associatedtype PhoneAppResponse: MSALNativeAuthSASPhoneAppResponse
    associatedtype ValidationResponse: MSALNativeAuthSASValidateDeviceTokenResponse
    associatedtype DiscoveryResponse: MSALNativeAuthSASDiscoveryParsing
    associatedtype ChallengeResponse: MSALNativeAuthSASAuthenticationChallengeResponse
    associatedtype DecisionRequest: MSALNativeAuthSASDecisionRequest

    var tokenChangeApplicationFields: [MSALNativeAuthMFAXMLElement] { get }
    var makeSessionManager: @Sendable () throws -> MSIDURLSessionManager { get }
}

internal extension MSALNativeAuthSASBaseClient {
    // MARK: - MSALNativeAuthSASClient

    func activate(code: String, endpoint: URL, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let request = try ActivateRequest(
            code: code,
            token: token,
            deviceName: deviceName,
            endpoint: endpoint,
            route: Route.activation,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: ActivationResponse.self)
        return try ActivateResponse.parse(response)
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let request = try MSALNativeAuthSASConfirmActivationRequest(
            code: code,
            endpoint: ActivateRequest.activationBase(endpoint),
            route: Route.activation,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: ActivationResponse.self)
        return try response.registrationId()
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord,
        token: String,
        environment: MSALNativeAuthMFAAPNsEnvironment,
        endpoint: URL
    ) async throws {
        let request = try StartRequest(
            account: account,
            token: token,
            environment: environment,
            packageName: StartRequest.packageName(),
            applicationFields: tokenChangeApplicationFields,
            endpoint: endpoint,
            route: Route.phoneApp,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        try response.validateTokenChangeStart()
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord,
        token: String,
        counter: UInt64,
        endpoint: URL
    ) async throws {
        let request = try MSALNativeAuthSASCompleteDeviceTokenChangeRequest(
            account: account,
            token: token,
            counter: counter,
            applicationFields: tokenChangeApplicationFields,
            endpoint: endpoint,
            route: Route.phoneApp,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        try CompletionResponse.validate(response, registrationId: account.phoneAppDetailId)
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        let request = try MSALNativeAuthSASValidateDeviceTokenRequest(
            guid: guid,
            token: token,
            endpoint: endpoint,
            route: Route.phoneApp,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        return try ValidationResponse.parse(response)
    }

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord,
        previousToken: String?,
        endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        let request = try MSALNativeAuthSASCheckForAuthenticationRequest(
            account: account,
            previousToken: previousToken,
            endpoint: endpoint,
            route: Route.phoneApp,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest(using: PhoneAppResponse.self)
        return try DiscoveryResponse.parse(response)
    }

    func resolveAuthenticationChallenge(
        guid: String,
        token: String,
        account: MSALNativeAuthMFAAccountRecord?,
        counter: UInt64?,
        endpoint: URL,
        pushFields: [String: String] = [:],
        accounts: [MSALNativeAuthMFAAccountRecord] = []
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        _ = try MSALNativeAuthMFADeviceToken.environment(of: token)
        let polling = account != nil && counter != nil && guid.isEmpty
        let push = account == nil && counter == nil && UUID(uuidString: guid) != nil
        guard polling || push else { throw MSALNativeAuthMFAError.Reason.invalidSession }

        if push, !pushFields.isEmpty,
           let challenge = try authenticationChallenge(from: pushFields, guid: guid, accounts: accounts, endpoint: endpoint) {
            return challenge
        }

        let response = try await fetchChallenge(
            guid: guid,
            token: token,
            account: account,
            counter: counter,
            endpoint: endpoint
        )
        return try ChallengeResponse.parse(response, guid: guid, account: account)
    }

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult,
        token: String,
        account: MSALNativeAuthMFAAccountRecord,
        number: String,
        endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed
    ) async throws -> MSALNativeAuthMFADecision {
        let response = try await sendDecision(
            .number(number),
            challenge: challenge,
            token: token,
            account: account,
            endpoint: endpoint,
            evidence: appLockEvidence
        )
        return try response.numberMatchingDecision()
    }

    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult,
        token: String,
        account: MSALNativeAuthMFAAccountRecord,
        approved: Bool,
        endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed
    ) async throws {
        let response = try await sendDecision(
            .result(approved: approved),
            challenge: challenge,
            token: token,
            account: account,
            endpoint: endpoint,
            evidence: appLockEvidence
        )
        try response.validateAuthenticationResult()
    }

    // MARK: - Shared helpers

    private func sendDecision(
        _ decision: MSALNativeAuthSASDecision,
        challenge: MSALNativeAuthSASAuthenticationResult,
        token: String,
        account: MSALNativeAuthMFAAccountRecord,
        endpoint: URL,
        evidence: MSALNativeAuthMFAAppLockEvidence
    ) async throws -> MSALNativeAuthMFASASResponse {
        let appLockUsed = try decision.validatedAppLockUsage(challenge: challenge, account: account, evidence: evidence)
        let request = try DecisionRequest(
            decision: decision,
            guid: challenge.guid,
            token: token,
            account: account,
            appLockUsed: appLockUsed,
            endpoint: endpoint,
            route: Route.phoneApp,
            makeSessionManager: makeSessionManager
        )

        return try await request.sendSASRequest(using: PhoneAppResponse.self)
    }

    func authenticationChallenge(
        from fields: [String: String],
        guid: String,
        accounts: [MSALNativeAuthMFAAccountRecord],
        endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        _ = try Route.phoneApp.url(endpoint.absoluteString)
        guard let enhanced = try MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields,
            guid: guid,
            accounts: accounts,
            allowsDeviceBasedPush: ChallengeResponse.allowsDeviceBasedPush
        ) else { return nil }
        return MSALNativeAuthSASAuthenticationResult(enhanced: enhanced, guid: guid)
    }

    func fetchChallenge(
        guid: String,
        token: String,
        account: MSALNativeAuthMFAAccountRecord?,
        counter: UInt64?,
        endpoint: URL
    ) async throws -> MSALNativeAuthMFASASResponse {
        let request = try MSALNativeAuthSASAuthenticationChallengeRequest(
            guid: guid,
            token: token,
            account: account,
            counter: counter,
            endpoint: endpoint,
            route: Route.phoneApp,
            makeSessionManager: makeSessionManager
        )

        return try await request.sendSASRequest(using: PhoneAppResponse.self)
    }
}
