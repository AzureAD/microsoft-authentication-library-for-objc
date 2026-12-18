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

internal struct MSALNativeAuthSASEEIDClient: MSALNativeAuthSASClient {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private typealias XML = MSALNativeAuthMFAXMLElement
    private typealias PhoneApp = MSALNativeAuthSASLegacyPhoneAppRequest
    private typealias Metadata = MSALNativeAuthSASLegacyDeviceMetadata
    private typealias Route = MSALNativeAuthSASEEIDRoute
    private typealias Response = MSALNativeAuthMFASASResponse
    private static let requestIdKey = "request-id"
    private static let synchronousRequest = "0"
    private static let noServiceError = "0"
    private static let maximumErrorDigits = 10
    private static let maximumRoutingBytes = 4096
    private static let entropyFields = ["firstEntropyChallenge", "secondEntropyChallenge", "thirdEntropyChallenge"]
    private static let unsupportedFlags = ["returnLocationData", "pinChangeRequired", "isSilent"]

    let usesEEID = true
    let appLockEnabled = true
    private let clientId: UUID
    private let makeSessionManager: @Sendable () throws -> MSIDURLSessionManager

    init(
        clientId: UUID,
        makeSessionManager: @escaping @Sendable () throws -> MSIDURLSessionManager = { try MSALNativeAuthMFARequestConfigurator.makeSessionManager() }
    ) {
        self.clientId = clientId
        self.makeSessionManager = makeSessionManager
    }

    private var customerAppId: XML {
        XML(name: "customerAppId", text: clientId.uuidString.lowercased())
    }

    private func bundleId() throws -> String {
        guard let identifier = Bundle.main.bundleIdentifier,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidActivationInput }
        return identifier
    }

    func activate(code: String, endpoint: URL, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        _ = try MSALNativeAuthMFADeviceToken.environment(of: token)
        let response = try await activation(.activateNew, endpoint: endpoint, fields: [
            XML(name: "activationParams", children: [
                XML(name: "ActivationCode", text: code), XML(name: "BundleId", text: try bundleId()),
                XML(name: "DeviceToken", text: token), XML(name: "DeviceName", text: deviceName),
                XML(name: "OathCounter", text: Metadata.counter), XML(name: "Version", text: Metadata.version)
            ])
        ])
        let parsed = try MSALNativeAuthSASActivationResult(xml: response.xml)
        guard !parsed.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !parsed.confirmationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidResponse }
        return try MSALNativeAuthSASActivationResult(
            username: parsed.username, secret: parsed.secret, confirmationCode: parsed.confirmationCode,
            tenantId: identifier(parsed.tenantId), objectId: identifier(parsed.objectId),
            replicationScope: parsed.replicationScope, routingHint: parsed.routingHint, countryCode: parsed.countryCode
        )
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let response = try await activation(.confirmActivation, endpoint: endpoint, fields: [XML(name: "confirmationCode", text: code)])
        return try required(response.xml, "phoneAppDetailId")
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        guard UUID(uuidString: guid) != nil else { throw Failure.unexpectedNotification }
        _ = try MSALNativeAuthMFADeviceToken.environment(of: token)
        let response = try await phoneApp(.validateDeviceToken, endpoint: endpoint, fields: [
            XML(name: "accounts"), PhoneApp.phoneAppContext(guid: guid, token: token, proof: "", needsDos: true),
            XML(name: "validationResult", text: "yes")
        ])
        let results = response.xml.children.filter { $0.name == "accountValidationResults" }
        guard results.count <= 1, results.first?.children.isEmpty ?? true else { throw Failure.invalidResponse }
        let validation = try MSALNativeAuthSASValidationResult(xml: response.xml)
        guard !validation.dosPreventer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !validation.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidResponse }
        return validation
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        guard try MSALNativeAuthMFADeviceToken.environment(of: token) == environment,
              try MSALNativeAuthMFADeviceToken.environment(of: account.activatedToken) == environment else {
            throw Failure.invalidDeviceToken
        }
        let response = try await phoneApp(.startDeviceTokenChange, endpoint: endpoint, fields: [
            customerAppId, XML(name: "newDeviceToken", text: token), XML(name: "appPackageName", text: try bundleId()),
            XML(name: "notificationType", text: environment == .sandbox ? "APNS_SANDBOX" : "APNS2"),
            XML(name: "version", text: Metadata.version), XML(name: "osVersion", text: Metadata.osVersion)
        ], account: account)
        try response.validateTokenChangeStart()
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        guard try MSALNativeAuthMFADeviceToken.environment(of: token) == MSALNativeAuthMFADeviceToken.environment(of: account.activatedToken) else {
            throw Failure.invalidDeviceToken
        }
        let proof = try MSALNativeAuthSASOath.getValidationCode(secret: account.secret, counter: counter)
        let response = try await phoneApp(.completeDeviceTokenChange, endpoint: endpoint, fields: [
            XML(name: "accounts", children: [XML(name: "account", children: [
                XML(name: "azureObjectId", text: account.objectId), XML(name: "azureTenantId", text: account.tenantId),
                XML(name: "groupKey", text: account.groupKey), XML(name: "oathCode", text: proof),
                XML(name: "phoneAppDetailId", text: account.phoneAppDetailId), XML(name: "username", text: account.username)
            ])]),
            XML(name: "newDeviceToken", text: token), XML(name: "version", text: Metadata.version),
            XML(name: "osVersion", text: Metadata.osVersion), customerAppId
        ], account: account)
        try response.validateTokenChangeCompletion(registrationId: account.phoneAppDetailId)
        let results = try response.xml.child("accountValidationResults").children
        guard results.count == 1, results.first?.name == "accountValidationResult" else { throw Failure.invalidResponse }
    }

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        guard !account.dosPreventer.isEmpty else { throw Failure.invalidResponse }
        let response = try await phoneApp(.checkForAuthentication, endpoint: endpoint, fields: [
            XML(name: "dosPreventer", text: account.dosPreventer),
            XML(name: "deviceToken", text: account.activatedToken, attributes: ["notificationType": "apns"]),
            XML(name: "previousDeviceToken", text: previousToken ?? ""),
            XML(name: "version", text: Metadata.version), XML(name: "osVersion", text: Metadata.osVersion)
        ], account: account)
        // A device lookup failure is not evidence of an empty inbox.
        try response.requireSuccess(field: "checkForAuthenticationResult", operation: "CheckForAuthentication")
        let xml = response.xml
        guard let counter = UInt64(try xml.value("oathCounter")) else { throw Failure.invalidResponse }
        return try MSALNativeAuthSASPendingAuthentication(
            guid: "", registrationId: required(xml, "phoneAppDetailId"), groupKey: xml.optionalValue("groupKey") ?? "",
            endpoint: Route.notification(required(xml, "padUrl")), username: required(xml, "username"), counter: counter
        )
    }

    func resolveAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL,
        pushFields: [String: String] = [:], accounts _: [MSALNativeAuthMFAAccountRecord] = []
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        _ = try MSALNativeAuthMFADeviceToken.environment(of: token)
        let proof: String
        if let account, let counter, guid.isEmpty {
            proof = try MSALNativeAuthSASOath.getValidationCode(secret: account.secret, counter: counter)
        } else {
            guard account == nil, counter == nil, UUID(uuidString: guid) != nil else { throw Failure.invalidSession }
            proof = ""
        }
        let response = try await phoneApp(.authentication, endpoint: endpoint, fields: [
            PhoneApp.phoneAppContext(guid: guid, token: token, proof: proof, needsDos: true)
        ], account: account)
        let xml = response.xml
        let returnedGuid = try identifier(xml.value("guid"))
        guard guid.isEmpty || guid.lowercased() == returnedGuid else { throw Failure.invalidResponse }
        let info = try xml.child("phoneAppInfo")
        let registrationId = try required(info, "phoneAppDetailId")
        let tenantId = try identifier(info.value("tenantId"))
        let objectId = try identifier(info.value("azureObjectId"))
        if let account {
            guard registrationId == account.phoneAppDetailId, tenantId == account.tenantId, objectId == account.objectId else {
                throw Failure.unknownAccount
            }
        }
        let lock = try validatePolicy(info)
        let context = try ChallengeContext(sessionId: required(info, "sasSessionId"), counter: required(xml, "oathCounter"), endpoint: endpoint)
        guard UInt64(context.counter) != nil else { throw Failure.invalidResponse }
        return try MSALNativeAuthSASAuthenticationResult(
            guid: returnedGuid, registrationId: registrationId, tenantId: tenantId, objectId: objectId,
            replicationScope: info.optionalValue("replicationScope") ?? "", routingHint: info.optionalValue("routingHint") ?? "",
            countryCode: info.optionalValue("countryCode") ?? "", dosPreventer: required(xml, "dosPreventer"),
            requiresNumberMatching: true, policySupported: true, serverContext: JSONEncoder().encode(context),
            accountName: info.optionalValue("phoneAppAccountName"),
            requiresAppLock: lock || MSALNativeAuthMFANotification.requiresAppLock(pushFields)
        )
    }

    private func validatePolicy(_ info: XML) throws -> Bool {
        guard info.attributes["mode"] == "standard" else { throw Failure.unsupportedPolicy }
        for field in Self.entropyFields {
            guard let value = try info.optionalValue(field), MSALNativeAuthMFANotification.isEntropyNumber(value) else {
                throw Failure.unsupportedPolicy
            }
        }
        for field in Self.unsupportedFlags {
            guard try (info.optionalValue(field) ?? "no") == "no" else { throw Failure.unsupportedPolicy }
        }
        let lock = try info.optionalValue(MSALNativeAuthMFANotification.appLockKey) ?? "no"
        guard lock == "yes" || lock == "no" else { throw Failure.unsupportedPolicy }
        _ = try MSALNativeAuthMFACredentialPolicy(encoded: info.optionalValue("userCredentialPolicy") ?? "", allowsDeviceBasedPush: true)
        return lock == "yes"
    }

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String, account: MSALNativeAuthMFAAccountRecord,
        number: String, endpoint: URL, appLockEvidence: MSALNativeAuthMFAAppLockEvidence
    ) async throws -> MSALNativeAuthMFADecision {
        guard MSALNativeAuthMFANotification.isEntropyNumber(number) else { throw Failure.invalidNumber }
        let fields = try decisionFields(challenge, token, account, endpoint, appLockEvidence, approving: true)
        let response = try await phoneApp(.pinValidation, endpoint: endpoint, fields: fields + [
            XML(name: "authenticate", text: "no"), XML(name: "selectedEntropyNumber", text: number)
        ], account: account)
        return try response.numberMatchingDecision()
    }

    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String, account: MSALNativeAuthMFAAccountRecord,
        approved: Bool, endpoint: URL, appLockEvidence: MSALNativeAuthMFAAppLockEvidence
    ) async throws {
        guard !approved else { throw Failure.unsupportedPolicy }
        let fields = try decisionFields(challenge, token, account, endpoint, appLockEvidence, approving: false)
        let denial = XML(name: "authenticationResult", text: "2")
        let response = try await phoneApp(.authenticationResult, endpoint: endpoint, fields: fields + [denial], account: account)
        try response.validateAuthenticationResult()
    }

    private struct ChallengeContext: Codable {
        let sessionId: String
        let counter: String
        let endpoint: URL
    }

    private func decisionFields(
        _ challenge: MSALNativeAuthSASAuthenticationResult, _ token: String, _ account: MSALNativeAuthMFAAccountRecord,
        _ endpoint: URL, _ evidence: MSALNativeAuthMFAAppLockEvidence, approving: Bool
    ) throws -> [XML] {
        let used = try evidence.validatedUsage(for: challenge, approving: approving)
        guard challenge.policySupported, challenge.requiresNumberMatching, challenge.registrationId == account.phoneAppDetailId,
              challenge.tenantId == account.tenantId, challenge.objectId == account.objectId, let data = challenge.serverContext,
              let context = try? JSONDecoder().decode(ChallengeContext.self, from: data),
              context.endpoint == endpoint, !context.sessionId.isEmpty, UInt64(context.counter) != nil else { throw Failure.invalidSession }
        return [
            PhoneApp.phoneAppContext(guid: challenge.guid, token: token, proof: "", needsDos: false),
            XML(name: "oathCounter", text: context.counter), XML(name: "completedInteractively", text: "yes")
        ] + PhoneApp.appLockFields(used: used)
    }

    func resolveEndpoint(for account: MSALNativeAuthMFAAccountRecord) async throws -> URL {
        try Task.checkCancellation()
        return try Route.phoneApp.url(account.endpoint.absoluteString)
    }

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASGetEndpointsResponse {
        // EEID uses its validated MAC route directly, with no legacy discovery request.
        let url = try Route.phoneApp.url(endpoint.absoluteString)
        return MSALNativeAuthSASGetEndpointsResponse(defaultURL: url.absoluteString, urlsByReplicationScope: [:])
    }

    func invalidateEndpoints(for _: MSALNativeAuthMFAAccountRecord) {}
}

extension MSALNativeAuthSASEEIDClient {
    private func identifier(_ value: String) throws -> String {
        guard let id = UUID(uuidString: value) else { throw Failure.invalidResponse }
        return id.uuidString.lowercased()
    }

    private func required(_ xml: XML, _ field: String) throws -> String {
        let value = try xml.value(field)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidResponse }
        return value
    }

    private func activation(_ operation: MSALNativeAuthSASLegacyActivationOperation, endpoint: URL, fields: [XML]) async throws -> Response {
        let request = try MSALNativeAuthSASLegacyActivationRequest(
            operation: operation, endpoint: endpoint, fields: fields, usesEEID: true, makeSessionManager: makeSessionManager
        )
        let response: Response
        do {
            response = try await request.sendSASRequest()
        } catch Failure.enrollmentRejected(let code) {
            // A negative SOAP result does not establish that staged enrollment was rolled back.
            throw Failure.serviceFailure(operation: operation.rawValue, code: code)
        }
        guard try response.xml.child("error").value("Code") == Self.noServiceError else {
            throw Failure.serviceFailure(operation: operation.rawValue, code: Response.rejectedCode)
        }
        return response
    }

    private func phoneApp(
        _ operation: MSALNativeAuthSASLegacyPhoneAppOperation, endpoint: URL, fields: [XML], account: MSALNativeAuthMFAAccountRecord? = nil
    ) async throws -> Response {
        let correlationId = MSALNativeAuthMFAManager.currentOperationCorrelationId ?? UUID()
        let requestId = UUID().uuidString.lowercased()
        let envelope = XML(name: MSALNativeAuthSASLegacyPhoneAppOperation.envelopeName, attributes: ["version": PhoneApp.protocolVersion], children: [
            XML(name: "header"),
            XML(name: "request", attributes: [
                Self.requestIdKey: requestId, "language": "en_us", "async": Self.synchronousRequest, "response-url": "", "synthetic": "0"
            ], children: [XML(name: operation.xmlTags.request, children: fields)])
        ])
        var headers = account.map(PhoneApp.routingHeaders) ?? [:]
        headers = headers.filter { !$0.value.isEmpty }
        guard headers.values.allSatisfy({ $0.utf8.count <= Self.maximumRoutingBytes && $0.utf8.allSatisfy { (33...126).contains($0) } }) else {
            throw Failure.invalidResponse
        }
        headers[PhoneApp.phoneAppActionHeader] = operation.rawValue
        let request = try MSALNativeAuthMFASASRequest(
            endpoint: endpoint, envelope: envelope, headers: headers, route: Route.phoneApp,
            correlationId: correlationId, makeSessionManager: makeSessionManager
        )
        let result = try await request.sendMFARequest(expecting: Response.self)
        let response = try result.xml.child("response")
        guard response.attributes[Self.requestIdKey] == requestId else { throw Failure.invalidResponse }
        let status = try response.child("status")
        let code = try status.value("error-id")
        guard code.count <= Self.maximumErrorDigits, UInt32(code) != nil else { throw Failure.invalidResponse }
        guard code == Self.noServiceError else { throw Failure.serviceFailure(operation: operation.rawValue, code: code) }
        guard response.children.count == 2 else { throw Failure.invalidResponse }
        return try result.phoneAppResponse(for: operation)
    }
}
