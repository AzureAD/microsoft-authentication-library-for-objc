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
    private typealias XML = MSALNativeAuthMFAXml
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private let makeSessionManager: @Sendable () throws -> MSIDURLSessionManager
    private let endpointCache = EndpointCache()

    private final class EndpointCache: @unchecked Sendable {
        private let lock = NSLock()
        private var endpoints: [String: MSALNativeAuthSASEndpoints] = [:]
        private var generations: [String: UUID] = [:]

        func snapshot(for key: String) -> (endpoints: MSALNativeAuthSASEndpoints?, generation: UUID?) {
            lock.lock()
            defer { lock.unlock() }
            return (endpoints[key], generations[key])
        }

        func store(_ value: MSALNativeAuthSASEndpoints, for key: String, generation: UUID?) {
            lock.lock()
            defer { lock.unlock() }
            // An invalidated request may finish, but must not repopulate the cache.
            guard generations[key] == generation else { return }
            endpoints[key] = value
        }

        func invalidate(_ key: String) {
            lock.lock()
            defer { lock.unlock() }
            endpoints.removeValue(forKey: key)
            generations[key] = UUID()
        }
    }

    init(
        makeSessionManager: @escaping @Sendable () throws -> MSIDURLSessionManager = { try MSALNativeAuthMFARequestConfigurator.makeSessionManager() }
    ) {
        self.makeSessionManager = makeSessionManager
    }

    // MARK: - SAS network operations

    func activate(input: MSALNativeAuthMFAActivation, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let result = try await MSALNativeAuthSASLegacyActivateRequest(
            code: input.code, token: token, deviceName: deviceName, endpoint: input.endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        let info = try result.child("activationInfo")
        return try MSALNativeAuthSASActivationResult(xml: info)
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let result = try await MSALNativeAuthSASLegacyConfirmActivationRequest(
            code: code, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        let registrationId = try result.value("phoneAppDetailId")
        guard !registrationId.isEmpty else { throw Failure.invalidResponse }
        return registrationId
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        let result = try await MSALNativeAuthSASLegacyValidateDeviceTokenRequest(
            guid: guid, token: token, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        return try MSALNativeAuthSASValidationResult(xml: result)
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        let result = try await MSALNativeAuthSASLegacyStartDeviceTokenChangeRequest(
            account: account, token: token, environment: environment, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        try requireSuccess(result, field: "deviceTokenChangeResult", operation: "DeviceTokenChange")
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        let result = try await MSALNativeAuthSASLegacyCompleteDeviceTokenChangeRequest(
            account: account, token: token, counter: counter, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        try requireSuccess(result, field: "deviceTokenChangeResult", operation: "CompleteDeviceTokenChange")
        let results = try result.child("accountValidationResults").children
        guard try results.contains(where: {
            try $0.value("phoneAppDetailId") == account.phoneAppDetailId && $0.value("validationResult") == "Success"
        }) else { throw Failure.serviceFailure(operation: "CompleteDeviceTokenChange", code: "AccountRejected") }
    }

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        let result = try await MSALNativeAuthSASLegacyCheckForAuthenticationRequest(
            account: account, previousToken: previousToken, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        let code = try result.value("checkForAuthenticationResult")
        guard Int(code) != nil, code.count <= 10 else { throw Failure.invalidResponse }
        if code == "100" {
            MSALNativeAuthLogger.log(level: .error, context: nil, format: "Pending MFA discovery rejected the DOS preventer.")
            return nil
        }
        if code == "101" { return nil }
        guard code == "1" else { throw Failure.serviceFailure(operation: "CheckForAuthentication", code: code) }
        let host = try result.value("padUrl")
        if host.isEmpty { return nil }
        let registrationId = try result.value("phoneAppDetailId")
        guard !registrationId.isEmpty else { throw Failure.invalidResponse }
        guard let counter = UInt64(try result.value("oathCounter")) else { throw Failure.invalidResponse }
        return try MSALNativeAuthSASPendingAuthentication(
            guid: "", registrationId: registrationId, groupKey: result.optionalValue("groupKey") ?? "",
            endpoint: MSALNativeAuthMFASASEndpoint.notification(host), username: result.value("username"), counter: counter
        )
    }

    func fetchAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        let result = try await MSALNativeAuthSASLegacyAuthenticationChallengeRequest(
            guid: guid, token: token, account: account, counter: counter, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        let id = try result.value("guid")
        guard let responseID = UUID(uuidString: id),
              guid.isEmpty || UUID(uuidString: guid) == responseID else { throw Failure.invalidResponse }
        let info = try result.child("phoneAppInfo")
        var requiresNumber = !(try info.value("firstEntropyChallenge")).isEmpty
        let policy = try info.optionalValue("userCredentialPolicy") ?? ""
        var policySupported = try info.attributes["mode"] == "standard"
            && info.value("returnLocationData") == "no"
            && info.value("isSilent") == "no"
            && (info.optionalValue("isAppLockRequired") ?? "no") == "no"
        do {
            let credentialPolicy = try MSALNativeAuthMFACredentialPolicy(encoded: policy)
            requiresNumber = requiresNumber || credentialPolicy.requiresNumberMatching
        } catch Failure.unsupportedPolicy {
            policySupported = false
        }
        let challenge = try MSALNativeAuthSASAuthenticationResult(
            guid: id, registrationId: info.value("phoneAppDetailId"),
            tenantId: info.value("tenantId"), objectId: info.value("azureObjectId"),
            replicationScope: info.value("replicationScope"), routingHint: info.optionalValue("routingHint") ?? "",
            countryCode: info.optionalValue("countryCode") ?? "", dosPreventer: result.value("dosPreventer"),
            requiresNumberMatching: requiresNumber, policySupported: policySupported, serverContext: nil,
            accountName: info.optionalValue("phoneAppAccountName")
        )
        if try info.optionalValue("username") == "",
           try challenge.registrationId.isEmpty || info.optionalValue("groupKey") == "" {
            throw Failure.expiredAuthenticationChallenge
        }
        return challenge
    }

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL
    ) async throws -> MSALNativeAuthMFADecision {
        let result = try await MSALNativeAuthSASLegacyPinValidationRequest(
            guid: challenge.guid, token: token, account: account, number: number, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        let code = try result.value("validationResult")
        guard Int(code) != nil, code.count <= 10 else { throw Failure.invalidResponse }
        if code == "5" { throw Failure.completedSession }
        switch code {
        case "6": return .approved
        case "7": return .denied
        default: throw Failure.serviceFailure(operation: "PhoneAppPinValidation", code: code)
        }
    }

    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, approved: Bool, endpoint: URL
    ) async throws {
        let result = try await MSALNativeAuthSASLegacyAuthenticationResultRequest(
            guid: challenge.guid, token: token, account: account, approved: approved, endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        try requireSuccess(result, field: "authenticationResultResult", operation: "PhoneAppAuthenticationResult")
    }

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASEndpoints {
        let result = try await MSALNativeAuthSASLegacyGetEndpointsRequest(
            endpoint: endpoint,
            makeSessionManager: makeSessionManager
        ).sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml
        _ = try result.value("version")
        let defaultURL = try result.value("defaultUrl")
        guard !defaultURL.isEmpty else { throw Failure.invalidResponse }
        var endpoints: [String: String] = [:]
        for item in try result.child("endpoints").children {
            let url = try item.value("url")
            let scopes = try item.value("replicationScopes").split(separator: ",", omittingEmptySubsequences: false)
            for scope in scopes {
                let scope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !scope.isEmpty, endpoints[scope] == nil else { throw Failure.invalidResponse }
                endpoints[scope] = url
            }
        }
        return MSALNativeAuthSASEndpoints(defaultURL: defaultURL, endpoints: endpoints)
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

    // MARK: - Local operations

    func activationInput(_ parameters: MSALNativeAuthMFARegistrationParameters) throws -> MSALNativeAuthMFAActivation {
        if let qrCode = parameters.qrCode {
            return try MSALNativeAuthMFAActivation(qrCode: qrCode)
        }
        guard let code = parameters.activationCode, let url = parameters.activationURL else {
            throw Failure.invalidActivationInput
        }
        return try MSALNativeAuthMFAActivation(code: code, url: url)
    }

    func deviceToken(_ data: Data, environment: MSALNativeAuthMFAAPNsEnvironment) throws -> String {
        try MSALNativeAuthMFADeviceToken.encode(data, environment: environment)
    }

    func notification(_ payload: [AnyHashable: Any]) throws -> MSALNativeAuthSASNotification? {
        try MSALNativeAuthMFANotification.parse(payload, validateEndpoint: MSALNativeAuthMFASASEndpoint.notification)
    }

    func pendingAuthenticationAccount(
        _ account: MSALNativeAuthMFAAccountRecord, activatedToken: String?
    ) -> MSALNativeAuthMFAAccountRecord {
        account.pendingQueryAccount(activatedToken: activatedToken)
    }

    func canSharePendingAuthenticationQuery(
        _ account: MSALNativeAuthMFAAccountRecord, with other: MSALNativeAuthMFAAccountRecord
    ) -> Bool {
        account.hasSamePendingQueryInputs(as: other)
    }

    func shouldSuppressPendingAuthenticationError(_ error: Error) -> Bool {
        (error as? Failure) == .expiredAuthenticationChallenge
    }

    func invalidateEndpoints(for account: MSALNativeAuthMFAAccountRecord) {
        endpointCache.invalidate(account.endpoint.absoluteString)
    }

    func authenticationChallenge(
        from fields: [String: String], guid: String, token: String,
        accounts: [MSALNativeAuthMFAAccountRecord], endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        _ = try MSALNativeAuthMFASASEndpoint.phoneApp(endpoint.absoluteString)
        guard let enhanced = try MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: accounts, allowsDeviceBasedPush: false
        ) else { return nil }
        let account = enhanced.account
        return MSALNativeAuthSASAuthenticationResult(
            guid: guid, registrationId: account.phoneAppDetailId, tenantId: account.tenantId, objectId: account.objectId,
            replicationScope: enhanced.replicationScope, routingHint: enhanced.routingHint, countryCode: enhanced.countryCode,
            dosPreventer: enhanced.dosPreventer, requiresNumberMatching: enhanced.requiresNumberMatching,
            policySupported: true, serverContext: nil, expiresAt: enhanced.expiresAt
        )
    }

    // MARK: - Private helpers

    func endpoint(for scope: String, in endpoints: MSALNativeAuthSASEndpoints) throws -> URL {
        try MSALNativeAuthMFASASEndpoint.phoneApp(endpoints.endpoints[scope] ?? endpoints.defaultURL)
    }

    private func requireSuccess(_ xml: XML, field: String, operation: String) throws {
        let code = try xml.value(field)
        guard Int(code) != nil, code.count <= 10 else { throw Failure.invalidResponse }
        guard code == "1" else { throw Failure.serviceFailure(operation: operation, code: code) }
    }
}
