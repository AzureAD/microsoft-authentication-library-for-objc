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

internal struct MSALNativeAuthSASEEIDResponse: MSALNativeAuthSASResponseHandling {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private typealias Route = MSALNativeAuthSASEEIDRoute
    private static let noServiceError = "0"
    private static let maximumErrorDigits = 10
    private static let entropyFields = ["firstEntropyChallenge", "secondEntropyChallenge", "thirdEntropyChallenge"]
    private static let unsupportedFlags = ["returnLocationData", "pinChangeRequired", "isSilent"]

    struct ChallengeContext: Codable {
        let sessionId: String
        let counter: String
        let endpoint: URL
    }

    func activationResponse(_ result: Response, operation: MSALNativeAuthSASActivationOperation) throws -> Response {
        let response: Response
        do {
            response = try result.activationResponse(for: operation)
        } catch Failure.enrollmentRejected(let code) {
            // A negative SOAP result does not establish that staged enrollment was rolled back.
            throw Failure.serviceFailure(operation: operation.rawValue, code: code)
        }
        guard try response.xml.child("error").value("Code") == Self.noServiceError else {
            throw Failure.serviceFailure(operation: operation.rawValue, code: Response.rejectedCode)
        }
        return response
    }

    func validateStatus(_ status: XML, response: XML, operation: MSALNativeAuthSASPhoneAppOperation, requestId: String) throws {
        guard response.attributes[MSALNativeAuthSASPhoneAppRequest.requestIdKey] == requestId else { throw Failure.invalidResponse }
        let code = try status.value("error-id")
        guard code.count <= Self.maximumErrorDigits, UInt32(code) != nil else { throw Failure.invalidResponse }
        guard code == Self.noServiceError else { throw Failure.serviceFailure(operation: operation.rawValue, code: code) }
        guard response.children.count == 2 else { throw Failure.invalidResponse }
    }

    func activationResult(_ response: Response) throws -> MSALNativeAuthSASActivationResult {
        let parsed = try MSALNativeAuthSASActivationResult(xml: response.xml)
        guard !parsed.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !parsed.confirmationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidResponse }
        return try MSALNativeAuthSASActivationResult(
            username: parsed.username, secret: parsed.secret, confirmationCode: parsed.confirmationCode,
            tenantId: identifier(parsed.tenantId), objectId: identifier(parsed.objectId),
            replicationScope: parsed.replicationScope, routingHint: parsed.routingHint, countryCode: parsed.countryCode
        )
    }

    func confirmationId(_ response: Response) throws -> String {
        return try required(response.xml, "phoneAppDetailId")
    }

    func validationResult(_ response: Response) throws -> MSALNativeAuthSASValidationResult {
        let results = response.xml.children.filter { $0.name == "accountValidationResults" }
        guard results.count <= 1, results.first?.children.isEmpty ?? true else { throw Failure.invalidResponse }
        let validation = try MSALNativeAuthSASValidationResult(xml: response.xml)
        guard !validation.dosPreventer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !validation.accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidResponse }
        return validation
    }

    func validateAccountResults(_ results: [XML]) throws {
        guard results.count == 1, results.first?.name == "accountValidationResult" else { throw Failure.invalidResponse }
    }

    func pendingAuthentication(_ response: Response) throws -> MSALNativeAuthSASPendingAuthentication? {
        // A device lookup failure is not evidence of an empty inbox.
        try response.requireSuccess(field: "checkForAuthenticationResult", operation: "CheckForAuthentication")
        let xml = response.xml
        return try MSALNativeAuthSASPendingAuthentication(
            xml: xml, registrationId: required(xml, "phoneAppDetailId"),
            endpoint: Route.notification(required(xml, "padUrl")), username: required(xml, "username")
        )
    }

    func fetchedChallenge(
        _ response: Response, guid: String, account: MSALNativeAuthMFAAccountRecord?, endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult {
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
            requiresAppLock: lock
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

    private func identifier(_ value: String) throws -> String {
        guard let id = UUID(uuidString: value) else { throw Failure.invalidResponse }
        return id.uuidString.lowercased()
    }

    private func required(_ xml: XML, _ field: String) throws -> String {
        let value = try xml.value(field)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidResponse }
        return value
    }
}
