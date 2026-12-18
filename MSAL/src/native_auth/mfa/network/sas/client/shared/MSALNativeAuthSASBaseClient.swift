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
    associatedtype Format: MSALNativeAuthSASRequestFormat
    var format: Format { get }
    var makeSessionManager: @Sendable () throws -> MSIDURLSessionManager { get }
}

internal extension MSALNativeAuthSASBaseClient {
    // MARK: - Enrollment

    func activate(code: String, endpoint: URL, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let request = try MSALNativeAuthSASActivateRequest(
            code: code,
            token: token,
            deviceName: deviceName,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try format.responses.activationResult(response)
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let request = try MSALNativeAuthSASConfirmActivationRequest(
            code: code,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try format.responses.confirmationId(response)
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        let request = try MSALNativeAuthSASValidateDeviceTokenRequest(
            guid: guid,
            token: token,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try format.responses.validationResult(response)
    }

    // MARK: - Device token rotation

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        let request = try MSALNativeAuthSASStartDeviceTokenChangeRequest(
            account: account,
            token: token,
            environment: environment,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        try response.validateTokenChangeStart()
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        let request = try MSALNativeAuthSASCompleteDeviceTokenChangeRequest(
            account: account,
            token: token,
            counter: counter,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        try response.validateTokenChangeCompletion(registrationId: account.phoneAppDetailId, format: format.responses)
    }

    // MARK: - Authentication challenge discovery

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        let request = try MSALNativeAuthSASCheckForAuthenticationRequest(
            account: account,
            previousToken: previousToken,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        return try format.responses.pendingAuthentication(response)
    }

    func fetchChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL
    ) async throws -> MSALNativeAuthMFASASResponse {
        let request = try MSALNativeAuthSASAuthenticationChallengeRequest(
            guid: guid,
            token: token,
            account: account,
            counter: counter,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        return try await request.sendSASRequest()
    }

    // MARK: - Authentication decisions

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed
    ) async throws -> MSALNativeAuthMFADecision {
        let request = try MSALNativeAuthSASDecisionRequest(
            challenge: challenge,
            token: token,
            account: account,
            decision: .number(number),
            evidence: appLockEvidence,
            endpoint: endpoint,
            format: format,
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
        let request = try MSALNativeAuthSASDecisionRequest(
            challenge: challenge,
            token: token,
            account: account,
            decision: .result(approved: approved),
            evidence: appLockEvidence,
            endpoint: endpoint,
            format: format,
            makeSessionManager: makeSessionManager
        )

        let response = try await request.sendSASRequest()
        try response.validateAuthenticationResult()
    }
}
