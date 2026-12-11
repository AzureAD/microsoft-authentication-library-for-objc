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

internal enum MSALNativeAuthMFANotification {
    struct EnhancedChallenge {
        let account: MSALNativeAuthMFAAccountRecord
        let expiresAt: Date
        let counter: UInt64
        let requiresNumberMatching: Bool
        let replicationScope: String
        let routingHint: String
        let countryCode: String
        let dosPreventer: String
    }

    private static let enhancedKeys = [
        "userObjectId", "phoneAppDetailId", "groupKey", "expiration", "mode",
        "pinChangeRequired", "userCanChangePin", "pinRetries", "fraudAllowed", "fraudBlock", "oathTokenEnabled",
        "firstEntropyChallenge", "secondEntropyChallenge", "thirdEntropyChallenge",
        "sasSessionId", "userCredentialPolicy", "returnLocationData", "isAppLockRequired", "isSilent",
        "authDetails", "endpointMapVersion", "dosPreventer"
    ]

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

        // Scenario compatibility and empty routing semantics belong to the protocol adapter.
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

    /// Projects complete enhanced pushes without interpreting the endpoint or exposing a session.
    /// Missing data or an unmatched registration returns nil for SAS retrieval; unsupported policy fails closed.
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    static func enhancedChallenge(
        from fields: [String: String],
        guid: String,
        accounts: [MSALNativeAuthMFAAccountRecord],
        allowsDeviceBasedPush: Bool = false
    ) throws -> EnhancedChallenge? {
        guard fields.values.allSatisfy({ $0.utf8.count <= 4096 }) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        if let mode = fields["mode"], mode.lowercased() != "standard" {
            throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
        }
        for key in ["pinChangeRequired", "userCanChangePin", "fraudAllowed", "fraudBlock", "oathTokenEnabled",
                    "returnLocationData", "isAppLockRequired", "isSilent"] {
            if let value = fields[key] {
                guard ["true", "false"].contains(value.lowercased()) else {
                    throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
                }
                if ["pinChangeRequired", "returnLocationData", "isAppLockRequired", "isSilent"].contains(key),
                   value.lowercased() == "true" {
                    throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
                }
            }
        }

        let policy = try MSALNativeAuthMFACredentialPolicy(
            encoded: fields["userCredentialPolicy"] ?? "",
            allowsDeviceBasedPush: allowsDeviceBasedPush
        )
        let entropy = ["firstEntropyChallenge", "secondEntropyChallenge", "thirdEntropyChallenge"].compactMap {
            nonblank(fields[$0])
        }
        guard entropy.isEmpty || (entropy.count == 3 && entropy.allSatisfy({
            $0.utf8.count <= 10 && $0.utf8.allSatisfy({ (48...57).contains($0) })
        })) else {
            throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
        }

        let required = [
            "guid", "url", "expiration", "userObjectId", "mode", "pinChangeRequired", "userCanChangePin",
            "pinRetries", "fraudAllowed", "fraudBlock", "oathTokenEnabled", "oathCounter"
        ]
        guard required.allSatisfy({ fields[$0] != nil }),
              let hash = nonblank(fields["userObjectId"]) else {
            return nil
        }

        guard fields["guid"] == guid,
              UUID(uuidString: guid) != nil,
              nonblank(fields["url"]) != nil,
              let expiration = fields["expiration"].flatMap(UInt64.init),
              let counter = fields["oathCounter"].flatMap(UInt64.init),
              fields["pinRetries"].flatMap(Int32.init) != nil,
              hash.utf8.count == 64, hash.utf8.allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }

        guard let account = try enhancedAccount(fields: fields, hash: hash, accounts: accounts) else {
            return nil
        }
        if let tenant = fields["tenantId"],
           tenant.caseInsensitiveCompare(account.tenantId) != .orderedSame {
            throw MSALNativeAuthMFAError.Reason.unknownAccount
        }

        return EnhancedChallenge(
            account: account,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(expiration)),
            counter: counter,
            requiresNumberMatching: policy.requiresNumberMatching || !entropy.isEmpty,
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
        if let id = nonblank(fields["phoneAppDetailId"]) {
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
            // Authenticator hashes the stored object ID's exact UTF-8 bytes, not a lowercased UUID.
            let digest = SHA256.hash(data: Data(account.objectId.utf8)).map { String(format: "%02x", $0) }.joined()
            return hash.caseInsensitiveCompare(digest) == .orderedSame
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
