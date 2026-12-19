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
import CryptoKit
@_implementationOnly import MSAL_Private

/// Normalized SAS push content that can cross actor boundaries. Receipt alone never approves a sign-in.
internal enum MSALNativeAuthSASNotification: Sendable {
    /// Complete enhanced fields can supply a bound challenge; incomplete data falls back to SAS retrieval.
    case authentication(guid: String, endpoint: URL, fields: [String: String] = [:])

    /// The manager matches callback fields against its pending enrollment or token-change operation.
    case validation(MSALNativeAuthSASValidationNotification)

    private enum Kind: String {
        case auth, validate
    }

    enum Key {
        static let type = "type"
        static let data = "data"
        static let guid = "guid"
        static let url = "url"
        static let counter = "oathCounter"
        static let sessionId = "sasSessionId"
        static let objectId = "userObjectId"
        static let registrationId = "phoneAppDetailId"
        static let policy = "userCredentialPolicy"
        static let tenant = "tenantId"
        static let scope = "replicationScope"
        static let hint = "routingHint"
        static let country = "countryCode"
        static let scenario = "validationScenario"
        static let version = "deviceTokenChangeVersion"
    }

    private static let enhancedKeys = MSALNativeAuthMFANotification.entropyFields + [
        Key.scope, Key.hint, Key.country,
        Key.objectId, Key.registrationId, "groupKey", "expiration", "mode",
        "pinChangeRequired", "userCanChangePin", "pinRetries", "fraudAllowed", "fraudBlock", "oathTokenEnabled",
        Key.sessionId, Key.policy, "returnLocationData", MSALNativeAuthMFANotification.appLockKey, "isSilent",
        "authDetails", "endpointMapVersion", "dosPreventer"
    ]

    static func parse(_ payload: [AnyHashable: Any], client: any MSALNativeAuthSASClient) throws -> Self? {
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
        let endpoint = try client.notificationEndpoint(url)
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
                replicationScope: string(Key.scope), routingHint: string(Key.hint), countryCode: string(Key.country),
                objectId: string(Key.objectId, allowsEmpty: false)
            ))
        }
    }
}

internal enum MSALNativeAuthMFANotification {
    private typealias Key = MSALNativeAuthSASNotification.Key
    static let appLockKey = "isAppLockRequired"
    static let firstEntropyField = "firstEntropyChallenge"
    static let entropyFields = [firstEntropyField, "secondEntropyChallenge", "thirdEntropyChallenge"]

    static func requiresAppLock(_ fields: [String: String]) -> Bool {
        fields[appLockKey]?.lowercased() == "true"
    }

    static func isEntropyNumber(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 10 && value.utf8.allSatisfy({ (48...57).contains($0) })
    }

    static func matchesIdentifier(_ received: String, _ expected: String) -> Bool {
        if received == expected { return true }
        guard let id = UUID(uuidString: received) else { return false }
        return id == UUID(uuidString: expected)
    }

    static func matchesObjectIdHash(_ hash: String, objectId: String) -> Bool {
        // Authenticator hashes the stored object ID's exact UTF-8 bytes.
        let digest = SHA256.hash(data: Data(objectId.utf8))
        return hash.caseInsensitiveCompare((Data(digest) as NSData).msidHexString()) == .orderedSame
    }

    struct EnhancedChallenge {
        let account: MSALNativeAuthMFAAccountRecord
        let expiresAt: Date
        let counter: UInt64
        let requiresNumberMatching: Bool
        let requiresAppLock: Bool
        let replicationScope: String
        let routingHint: String
        let countryCode: String
        let dosPreventer: String
    }

    private static func validatedPushPolicy(
        _ fields: [String: String], allowsDeviceBasedPush: Bool, allowsAppLock: Bool
    ) throws -> Bool {
        guard fields.values.allSatisfy({ $0.utf8.count <= 4096 }) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        if let mode = fields["mode"], mode.lowercased() != "standard" {
            throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
        }
        for key in ["pinChangeRequired", "userCanChangePin", "fraudAllowed", "fraudBlock", "oathTokenEnabled",
                    "returnLocationData", appLockKey, "isSilent"] {
            if let value = fields[key] {
                guard ["true", "false"].contains(value.lowercased()) else {
                    throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
                }
                if (["pinChangeRequired", "returnLocationData", "isSilent"].contains(key) || (key == appLockKey && !allowsAppLock)),
                   value.lowercased() == "true" {
                    throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
                }
            }
        }

        return try requiresNumberMatching(
            entropy: entropyFields.compactMap { fields[$0] }, policy: fields[Key.policy] ?? "", allowsDeviceBasedPush: allowsDeviceBasedPush
        )
    }

    static func requiresNumberMatching(entropy: [String], policy: String, allowsDeviceBasedPush: Bool) throws -> Bool {
        let numbers = entropy.filter { !$0.isEmpty }
        guard numbers.isEmpty || (numbers.count == entropyFields.count && numbers.allSatisfy(isEntropyNumber)) else {
            throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
        }
        let credentials = try MSALNativeAuthMFACredentialPolicy(encoded: policy, allowsDeviceBasedPush: allowsDeviceBasedPush)
        return credentials.requiresNumberMatching || !numbers.isEmpty
    }

    static func enhancedChallenge(
        from fields: [String: String],
        guid: String,
        accounts: [MSALNativeAuthMFAAccountRecord],
        allowsDeviceBasedPush: Bool = false,
        allowsAppLock: Bool = false
    ) throws -> EnhancedChallenge? {
        let requiresNumber = try validatedPushPolicy(fields, allowsDeviceBasedPush: allowsDeviceBasedPush, allowsAppLock: allowsAppLock)
        let required = [
            Key.guid, Key.url, "expiration", "mode", Key.counter, "pinChangeRequired", "userCanChangePin",
            "pinRetries", "fraudAllowed", "fraudBlock", "oathTokenEnabled"
        ]
        guard required.allSatisfy({ fields[$0] != nil }), let hash = nonblank(fields[Key.objectId]) else { return nil }
        guard fields[Key.guid] == guid,
              UUID(uuidString: guid) != nil,
              nonblank(fields[Key.url]) != nil,
              let expiration = fields["expiration"].flatMap(UInt64.init),
              let counter = fields[Key.counter].flatMap(UInt64.init),
              fields["pinRetries"].flatMap(Int32.init) != nil,
              hash.utf8.count == 64, hash.utf8.allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }

        guard let account = try enhancedAccount(fields: fields, hash: hash, accounts: accounts) else {
            return nil
        }
        if let tenant = fields[Key.tenant],
           tenant.caseInsensitiveCompare(account.tenantId) != .orderedSame {
            throw MSALNativeAuthMFAError.Reason.unknownAccount
        }

        return EnhancedChallenge(
            account: account,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(expiration)),
            counter: counter,
            requiresNumberMatching: requiresNumber,
            requiresAppLock: requiresAppLock(fields),
            replicationScope: nonblank(fields["replicationScope"]) ?? account.replicationScope,
            routingHint: nonblank(fields["routingHint"]) ?? account.routingHint,
            countryCode: nonblank(fields["countryCode"]) ?? account.countryCode,
            dosPreventer: nonblank(fields["dosPreventer"]) ?? account.dosPreventer
        )
    }

    private static func enhancedAccount(
        fields: [String: String],
        hash: String,
        accounts: [MSALNativeAuthMFAAccountRecord]
    ) throws -> MSALNativeAuthMFAAccountRecord? {
        if let id = nonblank(fields[Key.registrationId]) {
            let matches = accounts.filter { id.caseInsensitiveCompare($0.phoneAppDetailId) == .orderedSame }
            guard matches.count <= 1 else {
                throw MSALNativeAuthMFAError.Reason.unknownAccount
            }
            if let account = matches.first {
                return account
            }
        }

        guard let groupKey = nonblank(fields["groupKey"]),
              groupKey.caseInsensitiveCompare("EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE") != .orderedSame else {
            return nil
        }

        let matches = accounts.filter { account in
            guard groupKey.caseInsensitiveCompare(account.groupKey) == .orderedSame else {
                return false
            }
            return matchesObjectIdHash(hash, objectId: account.objectId)
        }
        guard matches.count <= 1 else {
            throw MSALNativeAuthMFAError.Reason.unknownAccount
        }
        return matches.first
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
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
