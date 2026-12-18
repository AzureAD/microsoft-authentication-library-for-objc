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

/// Parsed push fields used to correlate enrollment or token-change validation with a pending operation.
///
/// Parsing alone does not establish that the callback belongs to the active operation. The manager checks
/// scenario, routing, and required account metadata before submitting validation to SAS.
internal struct MSALNativeAuthSASValidationNotification: Sendable {
    /// Notification identifier used to retrieve enrollment validation.
    let guid: String
    /// Trusted callback destination, matched against the account or captured Start host for token changes.
    let endpoint: URL
    /// Protocol-identified scenario. An absent scenario can identify enrollment, but never a V2 token change.
    let scenario: MSALNativeAuthSASValidationScenario?
    /// Server counter required by the manager for token-change completion.
    let counter: UInt64?
    /// Tenant identifier required to match the pending account for token-change validation.
    let tenantId: String?
    /// Routing fields omitted by the push compare as empty strings during token-change validation.
    var replicationScope: String?
    var routingHint: String?
    var countryCode: String?
    var objectId: String?

    func matchesObjectId(_ expected: String) -> Bool {
        guard let objectId else { return true }
        return objectId.caseInsensitiveCompare(expected) == .orderedSame ||
            MSALNativeAuthMFANotification.matchesObjectIdHash(objectId, objectId: expected)
    }

    static func matchesTenant(_ received: String, _ expected: String) -> Bool {
        if received == expected { return true }
        guard let id = UUID(uuidString: received) else { return false }
        return id == UUID(uuidString: expected)
    }

    /// Checks the captured account context without treating local attempt IDs as server correlation.
    func validateTokenChange(for account: MSALNativeAuthMFAAccountRecord, startEndpoint: URL? = nil) throws {
        guard scenario == .tokenChange, counter != nil, let tenantId, Self.matchesTenant(tenantId, account.tenantId),
              matchesObjectId(account.objectId) else {
            throw MSALNativeAuthMFAError.Reason.unexpectedNotification
        }
        let routing = [
            (replicationScope, account.replicationScope),
            (routingHint, account.routingHint),
            (countryCode, account.countryCode)
        ]
        guard routing.allSatisfy({ received, expected in
            (received ?? "") == expected
        }) else {
            throw MSALNativeAuthMFAError.Reason.unexpectedNotification
        }
        guard let callbackHost = endpoint.host?.lowercased(),
              callbackHost == account.endpoint.host?.lowercased() || callbackHost == startEndpoint?.host?.lowercased() else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }
    }
}
