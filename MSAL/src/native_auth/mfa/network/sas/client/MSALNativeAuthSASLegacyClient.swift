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

/// Legacy SAS networking is supplied by the concrete client layer.
internal struct MSALNativeAuthSASLegacyClient: MSALNativeAuthSASClient {
    func activate(
        code: String, endpoint: URL, token: String, deviceName: String
    ) async throws -> MSALNativeAuthSASActivationResult {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func resolveAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL,
        pushFields: [String: String], accounts: [MSALNativeAuthMFAAccountRecord]
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL
    ) async throws -> MSALNativeAuthMFADecision {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, approved: Bool, endpoint: URL
    ) async throws {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASEndpoints {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func resolveEndpoint(for account: MSALNativeAuthMFAAccountRecord) async throws -> URL {
        try Task.checkCancellation()
        throw MSALNativeAuthMFAError.Reason.sasClientUnavailable
    }

    func invalidateEndpoints(for account: MSALNativeAuthMFAAccountRecord) {
        // The placeholder has no endpoint cache.
    }
}
