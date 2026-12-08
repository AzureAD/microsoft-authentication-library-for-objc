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

/// Persisted MFA registrations and the global activated/previous APNs token pair.
///
/// Latest observations, token-change attempts, authentication sessions and decision history stay in memory.
/// Legacy current-token observations and attempt/decision markers are ignored and omitted on the next save.
/// Contains credentials and personal data through its nested records; never log the snapshot or its encoded form.
internal struct MSALNativeAuthMFAStoredState: Codable, Sendable {
    /// Server-confirmed registrations, each retaining its own validated APNs token.
    var accounts: [MSALNativeAuthMFAAccountRecord] = []

    /// Device-level publication checkpoint, advanced even after reported V2 account failures.
    /// This does not imply every registration was updated successfully.
    var activatedToken: String?

    /// Predecessor of the global activated token, not the last account's previous token.
    var previousToken: String?

    /// Legacy decoding compatibility only. The manager ignores this field and omits it on the next successful save.
    /// New enrollments retain their pending state only in memory.
    var pendingEnrollment: MSALNativeAuthMFAPendingEnrollment?

    enum CodingKeys: String, CodingKey {
        case accounts, activatedToken, previousToken, pendingEnrollment
    }
}

internal extension MSALNativeAuthMFAStoredState {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try values.decode([MSALNativeAuthMFAAccountRecord].self, forKey: .accounts)
        activatedToken = try values.decodeIfPresent(String.self, forKey: .activatedToken)
        if activatedToken?.isEmpty == true { activatedToken = nil }
        // Old currentToken was merely observed, and old previousToken was account-order dependent.
        // Neither can establish the new global publication history.
        if activatedToken != nil {
            previousToken = try values.decodeIfPresent(String.self, forKey: .previousToken)
        }
        pendingEnrollment = try values.decodeIfPresent(MSALNativeAuthMFAPendingEnrollment.self, forKey: .pendingEnrollment)
    }
}
