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
// furnished to do so, subject to the following conditions:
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

import Foundation

/// A standalone SDK-originated MFA operation failure shared by all MFA manager methods.
///
/// Exactly one classifier is true. Use its documented caller action, not diagnostic text or service codes.
/// This type does not inherit from Native Auth errors or expose browser/interaction-required properties.
/// Providers own authentication fallback and their error types. Thrown provider errors propagate unchanged,
/// without wrapping, classification or logging by MFA, and are not represented by this type.
/// SDK-created errors never include raw underlying errors, response bodies, claims, notification payloads or credentials.
///
/// Recovery does not automatically authorize replay. Failure or cancellation does not imply rollback;
/// preserve confirmed partial outcomes and do not retry automatically. Swift `CancellationError` propagates separately.
///
/// - Warning: This API is experimental. It may be changed in the future without notice. Do not use in production applications.
@objcMembers
public final class MSALNativeAuthMFAError: NSObject, LocalizedError {
    /// Mutually exclusive application-facing categories backing the public Boolean classifiers.
    /// Internal failure reasons may share a category when they do not establish a distinct safe recovery action.
    enum ErrorType: CaseIterable, Sendable {
        case pushTokenMissing
        case registrationNotFound
        case invalidChallenge
        case invalidCode
        case userSignedInWithMismatchedAccount
        case generalError
    }

    private let type: ErrorType
    private let message: String?

    /// SDK-internal condition retained for diagnostics; absent when the source error has no recognized reason.
    /// Not a public recovery contract and never a container for the original underlying error.
    @nonobjc internal let reason: Reason?

    /// Optional bounded, sanitized SDK-controlled diagnostics, not necessarily a verbatim service message.
    /// Do not parse this description for control flow.
    public var errorDescription: String? { message }

    /// SDK-generated operation correlation ID, available even for local failures before a request is sent.
    /// Propagated through requests where supported; not a server-generated error field or session GUID.
    public let correlationId: UUID

    /// Creates an SDK error from already-classified, sanitized metadata.
    ///
    /// This initializer stores the supplied description verbatim; callers must not pass raw service or provider messages.
    /// - Parameters:
    ///   - type: The single application-facing recovery category.
    ///   - errorDescription: Optional SDK-controlled diagnostic text, not intended for programmatic parsing.
    ///   - correlationId: Identifier of the SDK operation that produced the error.
    ///   - reason: Optional internal condition associated with the failure.
    @nonobjc init(
        type: ErrorType,
        errorDescription: String?,
        correlationId: UUID,
        reason: Reason? = nil
    ) {
        self.type = type
        self.message = errorDescription
        self.correlationId = correlationId
        self.reason = reason
        super.init()
    }

    /// A required push token has not been supplied. Supply it through `updatePushRegistration`.
    /// Invalid token data, storage failures and unsuccessful rotation are not missing-token conditions.
    public var isPushTokenMissing: Bool { type == .pushTokenMissing }

    /// The explicitly requested registration does not exist locally. Reload the registered-auth-method list.
    /// An empty list is successful; storage failures and in-flight context mismatches are general errors.
    public var isRegistrationNotFound: Bool { type == .registrationNotFound }

    /// The service reports an unusable challenge, or this manager detects local expiration, cached completion or an in-flight decision.
    /// A known deadline at or before the current time fails locally, without contacting the service. Discard expired prompts.
    /// Do not submit concurrently or reuse a known completed session. Malformed or untrusted context is a general error.
    public var isInvalidChallenge: Bool { type == .invalidChallenge }

    /// The matching number is invalid and another attempt on the same session is permitted. Ask for the number again.
    /// Pre-submission format failures can qualify; service rejections require confirmed continuation semantics.
    /// An uncertain submission outcome is a general error, not permission to retry.
    public var isInvalidCode: Bool { type == .invalidCode }

    /// The SDK detects that a successfully returned token-provider identity differs from the registration.
    /// Request sign-in with the expected account. A mismatch error thrown by the provider instead propagates unchanged.
    /// Internal notification/registration association failures are general errors.
    public var isUserSignedInWithMismatchedAccount: Bool { type == .userSignedInWithMismatchedAccount }

    /// No supported application recovery is established. End the operation and record only safe diagnostics.
    /// Includes unexpected data/protocol, storage, configuration, busy/partial-write and uncertain-outcome failures,
    /// plus unclassified service failures and invalid returned provider data. Thrown provider errors are not classified here.
    /// Do not automatically retry; this does not prove permanent failure.
    public var isGeneralError: Bool { type == .generalError }
}
