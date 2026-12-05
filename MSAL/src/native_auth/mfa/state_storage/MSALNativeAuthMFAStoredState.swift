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

/// Complete persisted snapshot of MFA registrations and durable operation markers.
///
/// The manager saves this snapshot before operations requiring durable completion tracking or replay protection.
/// Active authentication sessions and endpoint-discovery caches remain in memory and are not serialized here.
/// Contains credentials and personal data through its nested records; never log the snapshot or its encoded form.
internal struct MSALNativeAuthMFAStoredState: Codable, Sendable {
    /// Server-confirmed registrations, each retaining its own validated APNs token.
    var accounts: [MSALNativeAuthMFAAccountRecord] = []

    /// Latest APNs token supplied to the manager, which may not yet be validated for every registration.
    var currentToken: String?

    /// Prior APNs token captured from the most recently completed registration token change, used during polling.
    var previousToken: String?

    /// Legacy decoding compatibility only. The manager ignores this field and omits it on the next successful save.
    /// New enrollments retain their pending state only in memory.
    var pendingEnrollment: MSALNativeAuthMFAPendingEnrollment?

    /// Replay-blocked challenge IDs, recorded before decision submission.
    /// Membership does not prove server success: uncertain outcomes remain blocked to prevent duplicate decisions.
    var completedSessionIds: Set<String> = []

    /// Outstanding token-change attempts keyed by registration ID; retained across uncertain remote outcomes.
    /// A fresh update replaces an abandoned attempt; completion must match the replacement ID and token.
    /// Optional so older stored state without this field decodes without a migration.
    var tokenChangeAttempts: [String: MSALNativeAuthMFATokenChangeAttempt]?
}
