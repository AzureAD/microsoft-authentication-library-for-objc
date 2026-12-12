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

/// Internal persisted state for one server-confirmed MFA registration, not an MSAL token-cache account.
///
/// Created after enrollment confirmation and stored in `MSALNativeAuthMFAStoredState.accounts`.
/// The manager refreshes SAS routing metadata after fetching a challenge and updates the APNs token
/// after validation or migration of a missing legacy token. Public results expose only the ID and display fields.
///
/// Contains credentials and personal data. Never log the record or its encoded representation.
/// `Codable` provides serialization, not encryption; protection at rest is the storage implementation's responsibility.
internal struct MSALNativeAuthMFAAccountRecord: Codable, Sendable, Equatable {
    /// SAS server registration ID, distinct from the user's directory object ID.
    var phoneAppDetailId: String

    /// Account display name returned by enrollment validation.
    var name: String

    /// Username returned by activation; also used when matching pending authentication to this registration.
    var username: String

    /// Shared secret returned by activation, used to generate SAS OATH validation proofs.
    var secret: String

    /// Opaque SAS value checked alongside registration ID and username when matching pending authentication.
    var groupKey: String

    /// Directory tenant containing the registered user.
    var tenantId: String

    /// User's directory object ID within `tenantId`, used with the registration ID for identity checks and Graph deletion.
    var objectId: String

    /// Last SAS endpoint associated with enrollment validation or challenge retrieval; also seeds endpoint discovery.
    var endpoint: URL

    /// Server-provided scope used to select a discovered SAS endpoint; initially empty until challenge retrieval.
    var replicationScope: String

    /// Server-provided SAS routing-header value; empty until supplied by a challenge response.
    var routingHint: String

    /// Server-provided tenant country code for SAS routing, not a device locale; empty when unavailable.
    var countryCode: String

    /// APNs device token validated for this registration, not an OAuth access token.
    /// May differ from the current device token while a per-registration token change is pending.
    /// Empty represents a missing legacy value; same-global-token updates migrate it without a network request.
    var activatedToken: String

    /// Opaque SAS anti-abuse value returned by validation or challenge retrieval and sent when polling for authentication.
    var dosPreventer: String

    // Absent in legacy registrations; never infer an EEID binding from the current app.
    var bundleId: String?

    enum CodingKeys: String, CodingKey {
        case phoneAppDetailId = "id"
        case name
        case username
        case secret
        case groupKey
        case tenantId
        case objectId
        case endpoint
        case replicationScope
        case routingHint
        case countryCode
        case activatedToken
        case dosPreventer
        case bundleId
    }
}

internal extension MSALNativeAuthMFAAccountRecord {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        phoneAppDetailId = try values.decode(String.self, forKey: .phoneAppDetailId)
        name = try values.decode(String.self, forKey: .name)
        username = try values.decode(String.self, forKey: .username)
        secret = try values.decode(String.self, forKey: .secret)
        groupKey = try values.decode(String.self, forKey: .groupKey)
        tenantId = try values.decode(String.self, forKey: .tenantId)
        objectId = try values.decode(String.self, forKey: .objectId)
        endpoint = try values.decode(URL.self, forKey: .endpoint)
        replicationScope = try values.decode(String.self, forKey: .replicationScope)
        routingHint = try values.decode(String.self, forKey: .routingHint)
        countryCode = try values.decode(String.self, forKey: .countryCode)
        activatedToken = try values.decodeIfPresent(String.self, forKey: .activatedToken) ?? ""
        dosPreventer = try values.decode(String.self, forKey: .dosPreventer)
        bundleId = try values.decodeIfPresent(String.self, forKey: .bundleId)
    }
}

internal extension MSALNativeAuthMFAAccountRecord {
    func pendingQueryAccount(activatedToken: String?) -> Self {
        guard let activatedToken, !activatedToken.isEmpty else { return self }
        var account = self
        account.activatedToken = activatedToken
        return account
    }

    func hasSamePendingQueryInputs(as other: Self) -> Bool {
        tenantId == other.tenantId && replicationScope == other.replicationScope
            && routingHint == other.routingHint && countryCode == other.countryCode
            && activatedToken == other.activatedToken && dosPreventer == other.dosPreventer
    }
}
