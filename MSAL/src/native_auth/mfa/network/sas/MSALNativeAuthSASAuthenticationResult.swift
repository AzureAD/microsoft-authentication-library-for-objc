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

/// Validated SAS response or enhanced-push details used to bind a session and submit its decision.
///
/// The manager checks identity and policy before exposing a session, persists account routing metadata,
/// and retains client-owned context only for the lifetime of the in-memory session.
internal struct MSALNativeAuthSASAuthenticationResult: Sendable {
    /// Server challenge identifier used for session lookup and in-memory duplicate suppression.
    let guid: String
    /// Registration identifier to bind to a locally stored account.
    let registrationId: String
    /// Tenant identifier checked against the local registration.
    let tenantId: String
    /// User object identifier checked against the local registration.
    let objectId: String
    /// Replication scope used to select a destination; nil preserves the stored scope.
    let replicationScope: String?
    /// Server-provided routing hint; nil preserves the stored hint.
    let routingHint: String?
    /// Server-provided country code; nil preserves the stored routing metadata.
    let countryCode: String?
    /// Opaque SAS anti-abuse value used for the challenge and subsequent account requests.
    let dosPreventer: String
    /// Whether approval requires a user-entered matching number.
    let requiresNumberMatching: Bool
    /// Whether the client supports the challenge's decoded policy.
    let policySupported: Bool
    /// Client-owned challenge metadata, held only in memory and passed back unchanged for decisions.
    let serverContext: Data?
    /// Server-provided enhanced-push deadline. Nil means unknown, not unlimited validity.
    var expiresAt: Date? = nil
    /// Optional display-name refresh; absent or blank values preserve the stored name.
    var accountName: String? = nil
    /// Server-required local authentication, independent of app-owned approval protection.
    var requiresAppLock: Bool = false
}

/// Ephemeral evidence minted after the manager's session-specific verifier completes.
/// Never persisted, accepted from public callers, or reused for another session.
internal enum MSALNativeAuthMFAAppLockEvidence: Equatable, Sendable {
    case notUsed
    case verified(guid: String, registrationId: String)

    func validatedUsage(for challenge: MSALNativeAuthSASAuthenticationResult, approving: Bool) throws -> Bool {
        switch self {
        case .notUsed:
            guard !approving || !challenge.requiresAppLock else {
                throw MSALNativeAuthMFAError.Reason.appLockVerificationRequired
            }
            return false
        case .verified(let guid, let registrationId):
            guard approving, guid == challenge.guid, registrationId == challenge.registrationId else {
                throw MSALNativeAuthMFAError.Reason.invalidSession
            }
            return true
        }
    }
}
