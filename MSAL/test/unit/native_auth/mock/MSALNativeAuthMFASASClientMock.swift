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
// furnished to do so, subject to the following conditions:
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

import Foundation
@testable import MSAL

final class MSALNativeAuthMFASASClientMock: MSALNativeAuthSASClient {
    enum Call: Equatable, Sendable {
        case activationInput
        case notificationEndpoint
        case endpoint(String)
        case activate(MSALNativeAuthMFAActivation, String, String)
        case confirm(String, URL)
        case validate(String, String, URL)
        case startTokenChange(String, String, MSALNativeAuthMFAAPNsEnvironment, URL)
        case completeTokenChange(String, String, UInt64, URL)
        case discover(String, String?, URL)
        case authentication(String, String, String?, UInt64?, URL)
        case enhancedAuthentication(String, String, URL)
        case pin(String, String, Data?)
        case decision(String, Bool, Data?)
        case endpoints(URL)
    }

    struct State: Sendable {
        var calls: [Call] = []
        var registrationInputs: [MSALNativeAuthMFARegistrationParameters] = []
        var input: Result<MSALNativeAuthMFAActivation, Error>?
        var notification: Result<MSALNativeAuthSASNotification?, Error>?
        var endpoint: Result<URL, Error>?
        var resolvedEndpoint: Result<URL, Error>?
        var resolvedAccounts: [MSALNativeAuthMFAAccountRecord] = []
        var invalidatedEndpoints: [URL] = []
        var decisionEndpoints: [URL] = []
        var appLockEvidence: [MSALNativeAuthMFAAppLockEvidence] = []
        var activation: Result<MSALNativeAuthSASActivationResult, Error>?
        var confirmation: Result<String, Error>?
        var validation: Result<MSALNativeAuthSASValidationResult, Error>?
        var startTokenChange: Result<Void, Error>?
        var completeTokenChange: Result<Void, Error>?
        var discoveries: [Result<MSALNativeAuthSASPendingAuthentication?, Error>] = []
        var authentications: [Result<MSALNativeAuthSASAuthenticationResult, Error>] = []
        var enhancedChallenge: Result<MSALNativeAuthSASAuthenticationResult?, Error> = .success(nil)
        var pin: Result<MSALNativeAuthMFADecision, Error>?
        var decision: Result<Void, Error>?
        var endpoints: Result<MSALNativeAuthSASEndpoints, Error>?
        var sharePendingQueries = false
        var projectGlobalToken = false
        var groupPendingByToken = false
        var pendingQueryAccounts: [MSALNativeAuthMFAAccountRecord] = []
        var authenticationAccounts: [MSALNativeAuthMFAAccountRecord] = []
        var suppressedPendingError: MSALNativeAuthMFAError.Reason?
        var onResolveEndpoint: (@Sendable (MSALNativeAuthMFAAccountRecord) async throws -> Void)?
        var onActivate: (@Sendable () async throws -> Void)?
        var onConfirmActivation: (@Sendable () async throws -> Void)?
        var onValidateDeviceToken: (@Sendable () async throws -> Void)?
        var onStartTokenChange: (@Sendable (MSALNativeAuthMFAAccountRecord) async throws -> Void)?
        var onCompleteTokenChange: (@Sendable () async throws -> Void)?
        var onAuthentication: (@Sendable () async throws -> Void)?
        var onCheckForAuthentication: (@Sendable () async throws -> Void)?
        var onDecision: (@Sendable () async throws -> Void)?
    }

    let state = MSALNativeAuthMFAMockState(State())

    func activationInput(_ parameters: MSALNativeAuthMFARegistrationParameters) throws -> MSALNativeAuthMFAActivation {
        let result = state.withValue { value in
            value.calls.append(.activationInput)
            value.registrationInputs.append(parameters)
            return value.input
        }
        return try mfaMockResult(result, operation: "activationInput")
    }

    func notificationEndpoint(_ value: String) throws -> URL {
        state.withValue { $0.calls.append(.notificationEndpoint) }
        guard let url = URL(string: value) else { throw MSALNativeAuthMFAError.Reason.untrustedEndpoint }
        return url
    }

    func notificationPayload() throws -> [String: String] {
        let notification = try mfaMockResult(state.snapshot.notification, operation: "notification fixture")
        switch notification {
        case nil:
            return [:]
        case .authentication(let guid, let endpoint, var fields):
            fields["type"] = "auth"
            fields["guid"] = guid
            fields["url"] = endpoint.absoluteString
            return fields
        case .validation(let validation):
            var fields = ["type": "validate", "guid": validation.guid, "url": validation.endpoint.absoluteString]
            switch validation.scenario {
            case .enrollment: fields["validationScenario"] = "QrRegistration"
            case .tokenChange: fields["validationScenario"] = "DeviceTokenChangeV2"
            case nil: break
            }
            fields["oathCounter"] = validation.counter.map { String($0) }
            fields["tenantId"] = validation.tenantId
            fields["replicationScope"] = validation.replicationScope
            fields["routingHint"] = validation.routingHint
            fields["countryCode"] = validation.countryCode
            return fields
        }
    }

    func endpoint(for scope: String, in endpoints: MSALNativeAuthSASEndpoints) throws -> URL {
        let result = state.withValue { value in
            value.calls.append(.endpoint(scope))
            return value.endpoint
        }
        return try mfaMockResult(result, operation: "endpoint")
    }

    func resolveEndpoint(for account: MSALNativeAuthMFAAccountRecord) async throws -> URL {
        try Task.checkCancellation()
        let snapshot = state.withValue { value in
            value.resolvedAccounts.append(account)
            return value
        }
        try await snapshot.onResolveEndpoint?(account)
        return try snapshot.resolvedEndpoint?.get() ?? account.endpoint
    }

    func invalidateEndpoints(for account: MSALNativeAuthMFAAccountRecord) {
        state.withValue { $0.invalidatedEndpoints.append(account.endpoint) }
    }

    func activate(input: MSALNativeAuthMFAActivation, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let snapshot = state.withValue { value in
            value.calls.append(.activate(input, token, deviceName))
            return value
        }
        try await snapshot.onActivate?()
        return try mfaMockResult(snapshot.activation, operation: "activate")
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let snapshot = state.withValue { value in
            value.calls.append(.confirm(code, endpoint))
            return value
        }
        try await snapshot.onConfirmActivation?()
        return try mfaMockResult(snapshot.confirmation, operation: "confirmActivation")
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        let snapshot = state.withValue { value in
            value.calls.append(.validate(guid, token, endpoint))
            return value
        }
        try await snapshot.onValidateDeviceToken?()
        return try mfaMockResult(snapshot.validation, operation: "validateDeviceToken")
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        let snapshot = state.withValue { value in
            value.calls.append(.startTokenChange(account.phoneAppDetailId, token, environment, endpoint))
            return value
        }
        try await snapshot.onStartTokenChange?(account)
        try mfaMockResult(snapshot.startTokenChange, operation: "startDeviceTokenChange")
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        let snapshot = state.withValue { value in
            value.calls.append(.completeTokenChange(account.phoneAppDetailId, token, counter, endpoint))
            return value
        }
        try await snapshot.onCompleteTokenChange?()
        try mfaMockResult(snapshot.completeTokenChange, operation: "completeDeviceTokenChange")
    }

    func pendingAuthenticationAccount(
        _ account: MSALNativeAuthMFAAccountRecord, activatedToken: String?
    ) -> MSALNativeAuthMFAAccountRecord {
        guard state.snapshot.projectGlobalToken else { return account }
        var projected = account
        projected.activatedToken = activatedToken ?? ""
        return projected
    }

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        let (result, callback) = state.withValue { value in
            value.calls.append(.discover(account.phoneAppDetailId, previousToken, endpoint))
            value.pendingQueryAccounts.append(account)
            return (value.discoveries.isEmpty ? nil : value.discoveries.removeFirst(), value.onCheckForAuthentication)
        }
        try await callback?()
        return try mfaMockResult(result, operation: "checkForAuthentication")
    }

    func fetchAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        let (result, callback) = state.withValue { value in
            value.calls.append(.authentication(guid, token, account?.phoneAppDetailId, counter, endpoint))
            if let account { value.authenticationAccounts.append(account) }
            return (value.authentications.isEmpty ? nil : value.authentications.removeFirst(), value.onAuthentication)
        }
        try await callback?()
        return try mfaMockResult(result, operation: "authentication")
    }

    func canSharePendingAuthenticationQuery(
        _ account: MSALNativeAuthMFAAccountRecord, with other: MSALNativeAuthMFAAccountRecord
    ) -> Bool {
        state.snapshot.groupPendingByToken
            ? account.activatedToken == other.activatedToken
            : state.snapshot.sharePendingQueries
    }

    func shouldSuppressPendingAuthenticationError(_ error: Error) -> Bool {
        guard let reason = error as? MSALNativeAuthMFAError.Reason else { return false }
        return state.snapshot.suppressedPendingError == reason
    }

    func authenticationChallenge(
        from fields: [String: String], guid: String, token: String,
        accounts: [MSALNativeAuthMFAAccountRecord], endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        guard fields.keys.contains(where: { !["type", "guid", "url"].contains($0) }) else { return nil }
        let result = state.withValue { value in
            value.calls.append(.enhancedAuthentication(guid, token, endpoint))
            return value.enhancedChallenge
        }
        return try result.get()
    }

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence
    ) async throws -> MSALNativeAuthMFADecision {
        let snapshot = state.withValue { value in
            value.calls.append(.pin(challenge.guid, number, challenge.serverContext))
            value.decisionEndpoints.append(endpoint)
            value.appLockEvidence.append(appLockEvidence)
            return value
        }
        try await snapshot.onDecision?()
        return try mfaMockResult(snapshot.pin, operation: "submitNumberMatchingResponse")
    }

    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, approved: Bool, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence
    ) async throws {
        let snapshot = state.withValue { value in
            value.calls.append(.decision(challenge.guid, approved, challenge.serverContext))
            value.decisionEndpoints.append(endpoint)
            value.appLockEvidence.append(appLockEvidence)
            return value
        }
        try await snapshot.onDecision?()
        try mfaMockResult(snapshot.decision, operation: "authenticationResult")
    }

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASEndpoints {
        let result = state.withValue { value in
            value.calls.append(.endpoints(endpoint))
            return value.endpoints
        }
        return try mfaMockResult(result, operation: "getEndpoints")
    }
}
