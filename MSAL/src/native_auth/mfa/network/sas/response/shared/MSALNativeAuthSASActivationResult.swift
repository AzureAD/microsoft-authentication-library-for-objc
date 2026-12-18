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

/// Account identity and credentials returned by activation, before enrollment is confirmed.
///
/// Retained in memory for the current enrollment flow; not saved as a resumable checkpoint.
/// Contains sensitive identity and credential material; do not log the result.
internal struct MSALNativeAuthSASActivationResult: Codable, Sendable {
    /// Account username used as the enrollment identity source.
    let username: String
    /// Registration secret retained for subsequent SAS request proofs.
    let secret: String
    /// Server-issued code submitted to confirm activation.
    let confirmationCode: String
    /// Tenant identifier associated with the activated account.
    let tenantId: String
    /// User object identifier within the tenant.
    let objectId: String
    /// Optional server routing metadata; absent or empty XML fields remain nil.
    let replicationScope: String?
    let routingHint: String?
    let countryCode: String?

    init(
        username: String, secret: String, confirmationCode: String, tenantId: String, objectId: String,
        replicationScope: String? = nil, routingHint: String? = nil, countryCode: String? = nil
    ) {
        self.username = username
        self.secret = secret
        self.confirmationCode = confirmationCode
        self.tenantId = tenantId
        self.objectId = objectId
        self.replicationScope = replicationScope
        self.routingHint = routingHint
        self.countryCode = countryCode
    }
}

internal extension MSALNativeAuthSASActivationResult {
    init(xml: MSALNativeAuthMFAXMLElement) throws {
        let info = try xml.child("activationInfo")
        let username = try info.value("Username")
        let secret = try info.value("OathTokenSecretKey")
        let confirmationCode = try info.value("ConfirmationCode")
        let tenantId = try info.value("TenantId")
        let objectId = try info.value("AzureObjectId")
        guard [username, confirmationCode, tenantId, objectId].allSatisfy({ !$0.isEmpty }) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        _ = try MSALNativeAuthSASBase32.decode(secret)
        self.init(
            username: username, secret: secret, confirmationCode: confirmationCode, tenantId: tenantId, objectId: objectId,
            replicationScope: try info.optionalValue("ReplicationScope").flatMap { $0.isEmpty ? nil : $0 },
            routingHint: try info.optionalValue("RoutingHint").flatMap { $0.isEmpty ? nil : $0 },
            countryCode: try info.optionalValue("CountryCode").flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}
