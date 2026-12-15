// ------------------------------------------------------------------------------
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
// ------------------------------------------------------------------------------

import Foundation

internal enum MSALNativeAuthMFANotification {
    private static let enhancedKeys = [
        "userObjectId", "phoneAppDetailId", "groupKey", "expiration", "mode",
        "pinChangeRequired", "userCanChangePin", "pinRetries", "fraudAllowed", "fraudBlock", "oathTokenEnabled",
        "firstEntropyChallenge", "secondEntropyChallenge", "thirdEntropyChallenge",
        "sasSessionId", "userCredentialPolicy", "returnLocationData", "isAppLockRequired", "isSilent",
        "authDetails", "endpointMapVersion", "dosPreventer"
    ]

    static func parse(
        _ payload: [AnyHashable: Any], validateEndpoint: (String) throws -> URL
    ) throws -> MSALNativeAuthSASNotification? {
        let fields = try Self.fields(payload)
        guard let type = fields["type"] else { return nil }
        guard let guid = fields["guid"], UUID(uuidString: guid) != nil, let url = fields["url"] else {
            throw MSALNativeAuthMFAError.Reason.unexpectedNotification
        }
        let endpoint = try validateEndpoint(url)
        if type == "auth" { return .authentication(guid: guid, endpoint: endpoint, fields: fields) }
        let scenario: MSALNativeAuthSASValidationScenario?
        switch fields["validationScenario"]?.lowercased() {
        case nil, "":
            scenario = fields["deviceTokenChangeVersion"]?.lowercased() == "v2" ? .tokenChange : nil
        case "qrregistration": scenario = .enrollment
        case "devicetokenchangev2": scenario = .tokenChange
        default: throw MSALNativeAuthMFAError.Reason.unexpectedNotification
        }
        return .validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: scenario,
            counter: fields["oathCounter"].flatMap { UInt64($0) }, tenantId: fields["tenantId"],
            replicationScope: fields["replicationScope"], routingHint: fields["routingHint"], countryCode: fields["countryCode"]
        ))
    }

    static func fields(_ payload: [AnyHashable: Any]) throws -> [String: String] {
        let source = payload["data"] as? [AnyHashable: Any] ?? payload
        guard let type = source["type"] else {
            return [:]
        }
        guard let type = type as? String else {
            throw MSALNativeAuthMFAError.Reason.unexpectedNotification
        }
        guard ["auth", "validate"].contains(type) else {
            return [:]
        }

        var fields = ["type": type]
        for key in ["guid", "url", "oathCounter", "tenantId", "deviceToken"] {
            if let value = source[key] {
                guard let text = value as? String, !text.isEmpty, text.utf8.count <= 4096 else {
                    throw MSALNativeAuthMFAError.Reason.unexpectedNotification
                }
                fields[key] = text
            }
        }

        for key in ["validationScenario", "replicationScope", "routingHint", "countryCode", "deviceTokenChangeVersion"] {
            if let value = source[key] {
                guard let text = value as? String, text.utf8.count <= 4096 else {
                    throw MSALNativeAuthMFAError.Reason.unexpectedNotification
                }
                fields[key] = text
            }
        }

        if type == "auth" {
            for key in enhancedKeys {
                if let value = source[key] {
                    guard let text = value as? String, text.utf8.count <= 4096 else {
                        throw MSALNativeAuthMFAError.Reason.unexpectedNotification
                    }
                    fields[key] = text
                }
            }
        }

        return fields
    }
}

/// Identifies why an APNs device token is being validated, not a user's approval or denial of a sign-in.
/// The manager records the expected scenario when starting an operation and checks any scenario supplied by the push.
internal enum MSALNativeAuthSASValidationScenario: Equatable, Sendable {
    /// Validates push delivery for a new registration before confirming its activation.
    case enrollment

    /// Validates a replacement APNs token for an existing registration without reenrolling the account.
    case tokenChange
}

/// Normalized SAS push content returned by the shared notification parser.
///
/// Unlike the raw Apple payload, this value can cross actor boundaries. It tells the manager which SAS operation
/// to perform; parsing or receiving it does not complete enrollment, validate a token, or approve a sign-in.
internal enum MSALNativeAuthSASNotification: Sendable {
    /// Signals a sign-in challenge. Complete enhanced fields can avoid the initial SAS details request.
    /// The client validates policy and local account binding; incomplete data falls back to SAS retrieval.
    case authentication(guid: String, endpoint: URL, fields: [String: String] = [:])

    /// Carries callback fields for enrollment or device-token change validation.
    /// The manager checks them against its pending context before performing the corresponding SAS validation request.
    case validation(MSALNativeAuthSASValidationNotification)
}
