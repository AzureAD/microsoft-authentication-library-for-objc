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

/// Normalized SAS push content that can cross actor boundaries. Receipt alone never approves a sign-in.
internal enum MSALNativeAuthSASNotification: Sendable {
    /// Complete enhanced fields can supply a bound challenge; incomplete data falls back to SAS retrieval.
    case authentication(guid: String, endpoint: URL, fields: [String: String] = [:])

    /// The manager matches callback fields against its pending enrollment or token-change operation.
    case validation(MSALNativeAuthSASValidationNotification)

    private enum Kind: String {
        case auth, validate
    }

    private enum Key {
        static let type = "type"
        static let data = "data"
        static let guid = "guid"
        static let url = "url"
        static let counter = "oathCounter"
        static let tenant = "tenantId"
        static let scope = "replicationScope"
        static let hint = "routingHint"
        static let country = "countryCode"
        static let scenario = "validationScenario"
        static let version = "deviceTokenChangeVersion"
    }

    private static let enhancedKeys = [
        Key.scope, Key.hint, Key.country,
        "userObjectId", "phoneAppDetailId", "groupKey", "expiration", "mode",
        "pinChangeRequired", "userCanChangePin", "pinRetries", "fraudAllowed", "fraudBlock", "oathTokenEnabled",
        "firstEntropyChallenge", "secondEntropyChallenge", "thirdEntropyChallenge",
        "sasSessionId", "userCredentialPolicy", "returnLocationData", "isAppLockRequired", "isSilent",
        "authDetails", "endpointMapVersion", "dosPreventer"
    ]

    static func parse(_ payload: [AnyHashable: Any]) throws -> Self? {
        let source = payload[Key.type] == nil ? (payload[Key.data] as? [AnyHashable: Any] ?? payload) : payload
        let invalid = MSALNativeAuthMFAError.Reason.unexpectedNotification
        func string(_ key: String, allowsEmpty: Bool = true) throws -> String? {
            guard let value = source[key] else { return nil }
            guard let text = value as? String, allowsEmpty || !text.isEmpty else { throw invalid }
            return text
        }

        guard let type = try string(Key.type), let kind = Kind(rawValue: type) else { return nil }
        guard let guid = try string(Key.guid), UUID(uuidString: guid) != nil,
              let url = try string(Key.url, allowsEmpty: false) else { throw invalid }
        let endpoint = try MSALNativeAuthMFASASEndpoint.notification(url)
        let counter = try string(Key.counter, allowsEmpty: false)
        let tenant = try string(Key.tenant, allowsEmpty: false)

        switch kind {
        case .auth:
            var fields = [Key.type: type, Key.guid: guid, Key.url: url]
            fields[Key.counter] = counter
            fields[Key.tenant] = tenant
            for key in enhancedKeys {
                fields[key] = try string(key)
            }
            return .authentication(guid: guid, endpoint: endpoint, fields: fields)
        case .validate:
            let scenario: MSALNativeAuthSASValidationScenario?
            switch try string(Key.scenario)?.lowercased() {
            case nil, "":
                scenario = try string(Key.version)?.lowercased() == "v2" ? .tokenChange : nil
            case "qrregistration": scenario = .enrollment
            case "devicetokenchangev2": scenario = .tokenChange
            default: throw invalid
            }
            return try .validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: scenario, counter: counter.flatMap { UInt64($0) }, tenantId: tenant,
                replicationScope: string(Key.scope), routingHint: string(Key.hint), countryCode: string(Key.country)
            ))
        }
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
