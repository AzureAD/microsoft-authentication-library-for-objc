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

private typealias Failure = MSALNativeAuthMFAError.Reason

internal struct MSALNativeAuthSASLegacyResponse: MSALNativeAuthSASResponseHandling {
    func pendingAuthentication(_ response: Response) throws -> MSALNativeAuthSASPendingAuthentication? {
        let dosPreventerRejected = "100"
        let noPendingAuthentication = "101"
        let code = try response.resultCode(field: "checkForAuthenticationResult")
        switch code {
        case dosPreventerRejected:
            MSALNativeAuthLogger.log(level: .error, context: nil, format: "Pending MFA discovery rejected the DOS preventer.")
            return nil
        case noPendingAuthentication:
            return nil
        case MSALNativeAuthSASResultCode.success:
            break
        default:
            throw Failure.serviceFailure(operation: "CheckForAuthentication", code: code)
        }

        let xml = response.xml
        let host = try xml.value("padUrl")
        guard !host.isEmpty else { return nil }
        return try MSALNativeAuthSASPendingAuthentication(
            xml: xml, registrationId: response.registrationId(),
            endpoint: MSALNativeAuthSASLegacyEndpointValidator.notification(host),
            username: xml.value("username")
        )
    }
}

internal extension MSALNativeAuthSASAuthenticationResult {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private static let standardMode = "standard"
    private static let disabled = "no"
    private static let enabled = "yes"

    init(xml: MSALNativeAuthMFAXMLElement, expectedGuid: String) throws {
        let guid = try xml.value("guid")
        guard let responseID = UUID(uuidString: guid),
              expectedGuid.isEmpty || UUID(uuidString: expectedGuid) == responseID else {
            throw Failure.invalidResponse
        }

        let info = try xml.child("phoneAppInfo")
        var requiresNumber = !(try info.value("firstEntropyChallenge")).isEmpty
        let policy = try info.optionalValue("userCredentialPolicy") ?? ""
        let appLock = try info.optionalValue(MSALNativeAuthMFANotification.appLockKey) ?? Self.disabled
        var policySupported = try info.attributes["mode"] == Self.standardMode
            && info.value("returnLocationData") == Self.disabled
            && info.value("isSilent") == Self.disabled
            && (appLock == Self.disabled || appLock == Self.enabled)
        do {
            let credentialPolicy = try MSALNativeAuthMFACredentialPolicy(encoded: policy)
            requiresNumber = requiresNumber || credentialPolicy.requiresNumberMatching
        } catch Failure.unsupportedPolicy {
            policySupported = false
        }

        try self.init(
            guid: guid,
            registrationId: info.value("phoneAppDetailId"),
            tenantId: info.value("tenantId"),
            objectId: info.value("azureObjectId"),
            replicationScope: info.value("replicationScope"),
            routingHint: info.optionalValue("routingHint") ?? "",
            countryCode: info.optionalValue("countryCode") ?? "",
            dosPreventer: xml.value("dosPreventer"),
            requiresNumberMatching: requiresNumber,
            policySupported: policySupported,
            serverContext: nil,
            accountName: info.optionalValue("phoneAppAccountName"),
            requiresAppLock: appLock == Self.enabled
        )

        if try info.optionalValue("username") == "",
           try registrationId.isEmpty || info.optionalValue("groupKey") == "" {
            throw Failure.expiredAuthenticationChallenge
        }
    }

    init(enhanced: MSALNativeAuthMFANotification.EnhancedChallenge, guid: String) {
        let account = enhanced.account
        self.init(
            guid: guid,
            registrationId: account.phoneAppDetailId,
            tenantId: account.tenantId,
            objectId: account.objectId,
            replicationScope: enhanced.replicationScope,
            routingHint: enhanced.routingHint,
            countryCode: enhanced.countryCode,
            dosPreventer: enhanced.dosPreventer,
            requiresNumberMatching: enhanced.requiresNumberMatching,
            policySupported: true,
            serverContext: nil,
            expiresAt: enhanced.expiresAt,
            requiresAppLock: enhanced.requiresAppLock
        )
    }
}
