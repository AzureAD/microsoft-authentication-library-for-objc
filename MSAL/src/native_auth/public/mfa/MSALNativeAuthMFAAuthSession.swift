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

import os

/// A pending sign-in request and its account display information.
/// Retain the original object for `respond(authSession:action:appLock:)` on the manager that returned it.
/// Every returned session supports both approval and denial; unsupported policies fail during retrieval.
/// Both actions remain subject to service validation and session validity, not guaranteed success.
/// A complete enhanced push can supply this session without an initial details request.
/// The manager checks any supplied expiration before returning/reusing the session and before a response.
/// Duplicate delivery does not extend its deadline; replacing the registration invalidates the original object.
/// Sessions exist only in memory. A new manager must acquire its own session, not reuse this object.
///
/// - Warning: This API is experimental. It may be changed in the future without notice. Do not use in production applications.
public final class MSALNativeAuthMFAAuthSession: Sendable {
    /// Service-issued sign-in request identifier, not a registration ID or sufficient to reconstruct a session.
    public let guid: String

    /// SDK-validated opaque identifier of the associated registered authentication method.
    /// Matches `registrationId` from registration/listing; use this linkage instead of matching names or usernames.
    /// It does not replace `guid` or permit reconstructing a session. Pass the original object to `respond`.
    public let registrationId: String

    /// Display label of the registered account, not a unique identifier. Do not log it.
    public let accountName: String
    /// Username associated with the registered account. May contain personal information; do not log it.
    public let username: String

    /// Whether approval requires the number displayed on the sign-in page. This never exposes the expected number.
    /// False selects ordinary approval. Such sessions are returned only when the policy and backend support it.
    /// Missing, invalid or unsupported policy produces an error instead of a partially actionable session.
    public let requiresNumberMatching: Bool

    /// Whether SAS requires fresh App Lock verification before approval.
    /// Supply a host verifier to `respond`; a local setting cannot override this requirement.
    /// Denial does not require App Lock. The host may additionally require it for all approvals.
    /// A later delivery can strengthen this requirement on the same object, never clear it.
    public var requiresAppLock: Bool { appLockRequirement.withLock { $0 } }

    private let appLockRequirement: OSAllocatedUnfairLock<Bool>

    internal func requireAppLock() {
        appLockRequirement.withLock { $0 = true }
    }

    internal init(
        guid: String, registrationId: String, accountName: String, username: String, requiresNumberMatching: Bool,
        requiresAppLock: Bool = false
    ) {
        self.guid = guid
        self.registrationId = registrationId
        self.accountName = accountName
        self.username = username
        self.requiresNumberMatching = requiresNumberMatching
        appLockRequirement = OSAllocatedUnfairLock(initialState: requiresAppLock)
    }
}
