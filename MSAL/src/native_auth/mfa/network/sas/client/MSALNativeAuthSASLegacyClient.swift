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

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
internal struct MSALNativeAuthSASLegacyClient: MSALNativeAuthSASClient {
    private typealias XML = MSALNativeAuthMFAXml
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private typealias Policy = MSALNativeAuthMFAEndpoint.Policy

    private let namespace = "http://www.phonefactor.com/PfPaWs"
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private var counter: String { String(UInt64(Date().timeIntervalSince1970 / 30)) }
    private var osVersion: String { ProcessInfo.processInfo.operatingSystemVersionString }
    private let sendPhoneAppRequest: @Sendable (URLRequest) async throws -> Data
    private let appLockEnabled: Bool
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

    init(sendPhoneAppRequest: @escaping @Sendable (URLRequest) async throws -> Data = { request in
        try await MSALNativeAuthMFAHttpRequest.send(
            request, validate: MSALNativeAuthMFAEndpoint.Policy.phoneApp.validate,
            acceptsEmptyResponse: { try MSALNativeAuthMFAEndpoint.Policy.phoneApp.acceptsEmptyResponse($0) }
        )
    }, appLockEnabled: Bool = true) {
        self.sendPhoneAppRequest = sendPhoneAppRequest
        self.appLockEnabled = appLockEnabled
    }

    func activationInput(_ parameters: MSALNativeAuthMFARegistrationParameters) throws -> MSALNativeAuthMFAActivation {
        try parameters.validatedActivation()
    }

    func deviceToken(_ data: Data, environment: MSALNativeAuthMFAAPNsEnvironment) throws -> String {
        try MSALNativeAuthSASProof.token(data, environment: environment)
    }

    func notification(_ payload: [AnyHashable: Any]) throws -> MSALNativeAuthSASNotification? {
        let fields = try MSALNativeAuthMFANotification.fields(payload)
        guard let type = fields["type"] else { return nil }
        guard let guid = fields["guid"], UUID(uuidString: guid) != nil, let url = fields["url"] else {
            throw Failure.unexpectedNotification
        }
        let endpoint = try MSALNativeAuthMFAEndpoint.notification(url)
        if type == "auth" { return .authentication(guid: guid, endpoint: endpoint, fields: fields) }
        let scenario: MSALNativeAuthSASValidationScenario?
        switch fields["validationScenario"]?.lowercased() {
        case nil, "":
            scenario = fields["deviceTokenChangeVersion"]?.lowercased() == "v2" ? .tokenChange : nil
        case "qrregistration": scenario = .enrollment
        case "devicetokenchangev2": scenario = .tokenChange
        default: throw Failure.unexpectedNotification
        }
        return .validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: scenario,
            counter: fields["oathCounter"].flatMap { UInt64($0) }, tenantId: fields["tenantId"],
            replicationScope: fields["replicationScope"], routingHint: fields["routingHint"], countryCode: fields["countryCode"]
        ))
    }

    func endpoint(for scope: String, in endpoints: MSALNativeAuthSASEndpoints) throws -> URL {
        try MSALNativeAuthMFAEndpoint.phoneApp(endpoints.endpoints[scope] ?? endpoints.defaultURL)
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

    func authenticationChallenge(
        from fields: [String: String], guid: String, token: String,
        accounts: [MSALNativeAuthMFAAccountRecord], endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        _ = try MSALNativeAuthMFAEndpoint.phoneApp(endpoint.absoluteString)
        guard let enhanced = try MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: accounts, allowsDeviceBasedPush: false, allowsAppLock: appLockEnabled
        ) else { return nil }
        let account = enhanced.account
        return MSALNativeAuthSASAuthenticationResult(
            guid: guid, registrationId: account.phoneAppDetailId, tenantId: account.tenantId, objectId: account.objectId,
            replicationScope: enhanced.replicationScope, routingHint: enhanced.routingHint, countryCode: enhanced.countryCode,
            dosPreventer: enhanced.dosPreventer, requiresNumberMatching: enhanced.requiresNumberMatching,
            policySupported: true, serverContext: nil, expiresAt: enhanced.expiresAt,
            requiresAppLock: enhanced.requiresAppLock
        )
    }

    func activate(input: MSALNativeAuthMFAActivation, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let result = try await activation(operation: "ActivateNew", endpoint: input.endpoint, fields: [
            XML(name: "activationParams", children: [
                XML(name: "ActivationCode", text: input.code),
                XML(name: "DeviceToken", text: token),
                XML(name: "DeviceName", text: deviceName),
                XML(name: "OathCounter", text: counter),
                XML(name: "Version", text: version)
            ])
        ])
        let info = try result.child("activationInfo")
        return try MSALNativeAuthSASActivationResult(xml: info)
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let result = try await activation(operation: "ConfirmActivation", endpoint: endpoint, fields: [
            XML(name: "confirmationCode", text: code)
        ])
        let registrationId = try result.value("phoneAppDetailId")
        guard !registrationId.isEmpty else { throw Failure.invalidResponse }
        return registrationId
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        let result = try await phoneApp(operation: "PhoneAppValidateDeviceToken", endpoint: endpoint, fields: [
            context(guid: guid, token: token, proof: "", needsDos: true),
            XML(name: "validationResult", text: "yes"), XML(name: "accounts")
        ])
        return try MSALNativeAuthSASValidationResult(xml: result)
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        let result = try await phoneApp(operation: "PhoneAppStartDeviceTokenChangeV2Request", endpoint: endpoint, fields: [
            XML(name: "newDeviceToken", text: token),
            XML(name: "version", text: version), XML(name: "osVersion", text: osVersion),
            XML(name: "appPackageName", text: Bundle.main.bundleIdentifier ?? ""),
            XML(name: "notificationType", text: environment == .sandbox ? "APNS_SANDBOX" : "APNS2")
        ], headers: headers(account))
        try requireSuccess(result, field: "deviceTokenChangeResult", operation: "DeviceTokenChange")
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        let result = try await phoneApp(operation: "PhoneAppCompleteDeviceTokenChangeV2Request", endpoint: endpoint, fields: [
            XML(name: "newDeviceToken", text: token),
            XML(name: "version", text: version), XML(name: "osVersion", text: osVersion),
            XML(name: "accounts", children: [
                XML(name: "account", children: [
                    XML(name: "azureObjectId", text: account.objectId),
                    XML(name: "azureTenantId", text: account.tenantId),
                    XML(name: "phoneAppDetailId", text: account.phoneAppDetailId),
                    XML(name: "oathCode", text: try MSALNativeAuthSASProof.validation(secret: account.secret, counter: counter))
                ])
            ])
        ], headers: headers(account))
        try requireSuccess(result, field: "deviceTokenChangeResult", operation: "CompleteDeviceTokenChange")
        let results = try result.child("accountValidationResults").children
        guard try results.contains(where: {
            try $0.value("phoneAppDetailId") == account.phoneAppDetailId && $0.value("validationResult") == "Success"
        }) else { throw Failure.serviceFailure(operation: "CompleteDeviceTokenChange", code: "AccountRejected") }
    }

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        let result = try await phoneApp(operation: "PhoneAppCheckForAuthentication", endpoint: endpoint, fields: [
            XML(name: "dosPreventer", text: account.dosPreventer),
            XML(name: "deviceToken", text: account.activatedToken, attributes: ["notificationType": "apns"]),
            XML(name: "previousDeviceToken", text: previousToken ?? ""),
            XML(name: "version", text: version), XML(name: "osVersion", text: osVersion)
        ], headers: headers(account))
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
            endpoint: MSALNativeAuthMFAEndpoint.notification(host), username: result.value("username"), counter: counter
        )
    }

    func pendingAuthenticationAccount(
        _ account: MSALNativeAuthMFAAccountRecord, activatedToken: String?
    ) -> MSALNativeAuthMFAAccountRecord {
        guard let activatedToken, !activatedToken.isEmpty else { return account }
        var queryAccount = account
        queryAccount.activatedToken = activatedToken
        return queryAccount
    }

    func canSharePendingAuthenticationQuery(
        _ account: MSALNativeAuthMFAAccountRecord, with other: MSALNativeAuthMFAAccountRecord
    ) -> Bool {
        headers(account) == headers(other)
            && account.activatedToken == other.activatedToken
            && account.dosPreventer == other.dosPreventer
    }

    func shouldSuppressPendingAuthenticationError(_ error: Error) -> Bool {
        guard let failure = error as? Failure else { return false }
        return failure == .serviceFailure(operation: "PhoneAppAuthentication", code: "Expired")
    }

    func fetchAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        let proof: String
        if let account, let counter {
            proof = try MSALNativeAuthSASProof.validation(secret: account.secret, counter: counter)
        } else {
            proof = ""
        }
        let result = try await phoneApp(operation: "PhoneAppAuthentication", endpoint: endpoint, fields: [
            context(guid: guid, token: token, proof: proof, needsDos: true)
        ], headers: account.map(headers) ?? [:])
        let id = try result.value("guid")
        guard let responseID = UUID(uuidString: id),
              guid.isEmpty || UUID(uuidString: guid) == responseID else { throw Failure.invalidResponse }
        let info = try result.child("phoneAppInfo")
        var requiresNumber = !(try info.value("firstEntropyChallenge")).isEmpty
        let policy = try info.optionalValue("userCredentialPolicy") ?? ""
        let appLock = try info.optionalValue("isAppLockRequired") ?? "no"
        var policySupported = try info.attributes["mode"] == "standard"
            && info.value("returnLocationData") == "no"
            && info.value("isSilent") == "no"
            && (appLock == "no" || (appLockEnabled && appLock == "yes"))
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
            accountName: info.optionalValue("phoneAppAccountName"), requiresAppLock: appLock == "yes"
        )
        if try info.optionalValue("username") == "",
           try challenge.registrationId.isEmpty || info.optionalValue("groupKey") == "" {
            throw Failure.serviceFailure(operation: "PhoneAppAuthentication", code: "Expired")
        }
        return challenge
    }

    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed
    ) async throws -> MSALNativeAuthMFADecision {
        let appLockUsed = try appLockUsage(appLockEvidence, challenge: challenge, approving: true)
        let result = try await phoneApp(operation: "PhoneAppPinValidation", endpoint: endpoint, fields: [
            context(guid: challenge.guid, token: token, proof: "", needsDos: false),
            XML(name: "oathCounter", text: counter), XML(name: "completedInteractively", text: "yes"),
            XML(name: "pin", attributes: ["stored": "no"]),
            XML(name: "authenticate", text: "yes"), XML(name: "selectedEntropyNumber", text: number)
        ] + appLockFields(used: appLockUsed), headers: headers(account))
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
        account: MSALNativeAuthMFAAccountRecord, approved: Bool, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed
    ) async throws {
        let appLockUsed = try appLockUsage(appLockEvidence, challenge: challenge, approving: approved)
        let result = try await phoneApp(operation: "PhoneAppAuthenticationResult", endpoint: endpoint, fields: [
            context(guid: challenge.guid, token: token, proof: "", needsDos: false),
            XML(name: "oathCounter", text: counter), XML(name: "completedInteractively", text: "yes"),
            XML(name: "authenticationResult", text: approved ? "1" : "2"),
            XML(name: "newDeviceToken", attributes: ["notificationType": "apns"])
        ] + appLockFields(used: appLockUsed), headers: headers(account))
        try requireSuccess(result, field: "authenticationResultResult", operation: "PhoneAppAuthenticationResult")
    }

    private func appLockUsage(
        _ evidence: MSALNativeAuthMFAAppLockEvidence,
        challenge: MSALNativeAuthSASAuthenticationResult,
        approving: Bool
    ) throws -> Bool {
        let used = try evidence.validatedUsage(for: challenge, approving: approving)
        guard appLockEnabled || (!challenge.requiresAppLock && !used) else { throw Failure.unsupportedPolicy }
        return used
    }

    private func appLockFields(used: Bool) -> [XML] {
        appLockEnabled ? [XML(name: "isAppLockUsed", text: used ? "yes" : "no")] : []
    }

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASEndpoints {
        let result = try await phoneApp(operation: "PhoneAppGetEndpoints", endpoint: endpoint, fields: [])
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

    private func context(guid: String, token: String, proof: String, needsDos: Bool) -> XML {
        XML(name: "phoneAppContext", children: [
            XML(name: "guid", text: guid), XML(name: "oathCode", text: proof),
            XML(name: "needDosPreventer", text: needsDos ? "yes" : "no"),
            XML(name: "deviceToken", text: token),
            XML(name: "version", text: version), XML(name: "osVersion", text: osVersion)
        ])
    }

    private func headers(_ account: MSALNativeAuthMFAAccountRecord) -> [String: String] {
        [
            "x-ms-client-tenant-id": account.tenantId, "x-ms-client-replication-scope": account.replicationScope,
            "x-ms-routing-hint": account.routingHint, "x-ms-client-tenant-country-code": account.countryCode
        ]
    }

    private func requireSuccess(_ xml: XML, field: String, operation: String) throws {
        let code = try xml.value(field)
        guard Int(code) != nil, code.count <= 10 else { throw Failure.invalidResponse }
        guard code == "1" else { throw Failure.serviceFailure(operation: operation, code: code) }
    }

    private func activation(operation: String, endpoint: URL, fields: [XML]) async throws -> XML {
        let method = XML(name: operation, attributes: ["xmlns": namespace], children: fields)
        let envelope = XML(
            name: "soap:Envelope", attributes: ["xmlns:soap": "http://schemas.xmlsoap.org/soap/envelope/"],
            children: [XML(name: "soap:Body", children: [method])]
        )
        var request = try request(endpoint: endpoint, body: envelope, endpointPolicy: .activation)
        request.setValue(namespace + "/" + operation, forHTTPHeaderField: "SOAPAction")
        let response = try XML.parse(await MSALNativeAuthMFAHttpRequest.send(
            request, validate: Policy.activation.validate, acceptsEmptyResponse: { try Policy.activation.acceptsEmptyResponse($0) }
        ))
        let body = try response.child("Body")
        if body.children.contains(where: { $0.name == "Fault" }) {
            throw Failure.serviceFailure(operation: operation, code: "SOAPFault")
        }
        let result = try body.child(operation + "Response")
        let outcome = try result.value(operation + "Result").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["true", "1", "false", "0"].contains(outcome) else { throw Failure.invalidResponse }
        if outcome == "false" || outcome == "0" {
            var code = "Rejected"
            if result.children.contains(where: { $0.name == "error" }),
               let value = try result.child("error").optionalValue("Code") {
                let numericCode = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !numericCode.isEmpty, numericCode.utf8.count <= 10,
                   numericCode.utf8.allSatisfy({ (48...57).contains($0) }) {
                    code = numericCode
                }
            }
            throw Failure.enrollmentRejected(code: code)
        }
        return result
    }

    private func phoneApp(operation: String, endpoint: URL, fields: [XML], headers: [String: String] = [:]) async throws -> XML {
        let tag = operation.prefix(1).lowercased() + operation.dropFirst()
        let body = XML(
            name: "pfpMessage", attributes: ["version": "1.6"],
            children: [
                XML(name: "header", children: [
                    XML(name: "source", children: [
                        XML(name: "component", attributes: ["type": "pfsvc", "role": "master"], children: [
                            XML(name: "host", attributes: ["ip": "", "hostname": "", "serverId": ""])
                        ])
                    ])
                ]),
                XML(name: "request", attributes: [
                    "request-id": UUID().uuidString.lowercased(), "async": "0", "response-url": "", "language": "en"
                ], children: [
                    XML(name: tag.hasSuffix("Request") ? tag : tag + "Request", children: fields)
                ])
            ]
        )
        var request = try request(endpoint: endpoint, body: body, endpointPolicy: .phoneApp)
        request.setValue(operation, forHTTPHeaderField: "x-ms-mac-action")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        try Task.checkCancellation()
        let result = try XML.parse(await sendPhoneAppRequest(request))
        let response = try result.child("response")
        guard try response.child("status").attributes["disposition"] == "success" else {
            throw Failure.serviceFailure(operation: operation, code: "Rejected")
        }
        let expected = tag.hasSuffix("Request") ? String(tag.dropLast(7)) + "Response" : tag + "Response"
        return try response.child(expected)
    }

    private func request(endpoint: URL, body: XML, endpointPolicy: Policy) throws -> URLRequest {
        try endpointPolicy.validate(endpoint)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = Data(body.encoded.utf8)
        request.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        MSALNativeAuthMFARequestHeaders.apply(to: &request)
        return request
    }
}
