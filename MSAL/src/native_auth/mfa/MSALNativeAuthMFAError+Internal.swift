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

internal extension MSALNativeAuthMFAError {
    /// Internal operation conditions, translated at the manager boundary into the public error classifiers.
    ///
    /// Reasons describe SDK state, not application recovery instructions. Unless explicitly mapped otherwise
    /// by `from(_:correlationId:)`, they become general errors without permission to retry a submitted operation.
    /// Associated values must contain only bounded service codes, SDK-defined categories, or numeric status values,
    /// never credentials, personal data, raw payloads, or underlying error descriptions.
    enum Reason: Error, Equatable, Sendable {
        /// Supplied APNs token data is invalid, rather than absent.
        case invalidDeviceToken

        /// No current APNs token has been supplied; maps to `isPushTokenMissing`.
        case missingPushRegistration

        /// A registration has no usable shared secret for SAS validation proofs.
        case missingSecretKey

        /// The enrollment activation code or URL cannot be used.
        case invalidActivationInput

        /// A destination fails endpoint trust or routing checks; callers must not bypass validation.
        case untrustedEndpoint

        /// Required response or account data is missing, malformed, or inconsistent.
        case invalidResponse

        /// Transport failed without establishing whether a submitted operation completed remotely.
        case transportFailure

        case transportTimedOut
        case connectivityFailure
        case validationInterrupted
        case internalFailure

        /// HTTP response status was rejected by the operation's response policy; carries no response body.
        case httpFailure(statusCode: Int)

        /// A service rejection with a bounded numeric code or SDK-defined category, never a raw service description.
        case serviceFailure(operation: String, code: String)
        case expiredAuthenticationChallenge

        /// A definitive enrollment rejection, not an uncertain transport or service-fault outcome.
        /// Maps to a general error; fresh enrollment remains an explicit host action.
        case enrollmentRejected(code: String)

        /// The selected SAS client does not implement the requested operation.
        case sasClientUnavailable
        /// The endpoint validated the request contract without executing the MFA workflow.
        case validationOnlyEndpoint

        /// The required networking implementation is not included.
        case networkUnavailable

        /// The required persistence implementation is not included.
        case storageUnavailable

        /// Persistence failed; the numeric storage status is retained without underlying error details.
        case storageFailure(status: Int32)

        /// Conflicting work is active, or a newer APNs token has superseded the current update.
        case operationInProgress

        /// The expected push-validation result did not arrive within the wait period; does not imply server rollback.
        case validationTimedOut

        /// A notification or validation result does not match the currently pending operation.
        case unexpectedNotification

        /// Internal account association failed or the registration changed during an operation.
        /// Unlike an explicit missing-registration lookup, this maps to a general error.
        case unknownAccount

        /// An explicitly requested registration is absent locally; maps to `isRegistrationNotFound`.
        case registrationNotFound

        /// The supplied session is not a usable session owned by this manager; no authoritative completion is established.
        case invalidSession

        /// The service reports completion, or a manager-issued session is expired, submitting or cached complete.
        /// Maps to `isInvalidChallenge`.
        case completedSession

        /// The challenge requires policy that this implementation cannot satisfy.
        case unsupportedPolicy

        /// Required local verification is unavailable; no server decision was submitted.
        case appLockVerificationRequired

        /// The host verifier failed; no server decision was submitted and no raw host error is retained.
        case appLockVerificationFailed

        /// Number-matching input failed pre-submission validation, leaving the session available for correction.
        /// Maps to `isInvalidCode`; does not represent an uncertain server rejection.
        case invalidNumber

        /// Durable state or operation context cannot establish a prior remote outcome; automatic replay is unsafe.
        case outcomeUnknown

        /// Graph deletion is not configured for this registration's cloud.
        case unsupportedDeletionCloud

        /// The provider returned an expired, empty, or unsuitable Graph token.
        /// Describes invalid returned data, not an error thrown by the provider.
        case invalidDeletionToken

        /// The sign-in result does not belong to the registration's tenant and user.
        /// Maps to `isUserSignedInWithMismatchedAccount` before submitting deletion.
        case deletionAccountMismatch
    }
}

/// Internal transport wrapper preserving a provider-thrown error through MFA orchestration.
///
/// The manager unwraps this before SDK error conversion and rethrows the original error unchanged.
/// This wrapper must not escape through the public API or be logged as an SDK diagnostic.
internal struct MSALNativeAuthMFATokenProviderError: Error {
    /// Original provider-owned error, retained without interpreting or sanitizing its contents.
    let underlying: Error
}

internal extension MSALNativeAuthMFAError {
    /// Converts SDK failures into a public classifier and SDK-controlled diagnostic text.
    ///
    /// Existing MFA errors are returned unchanged, including their correlation ID. Recognized reasons retain
    /// their internal value but expose only the mapped description; unrecognized errors become generic failures
    /// without copying their description or underlying details. This conversion does not establish retry safety.
    /// The manager must handle provider failures and cancellation separately before calling this method.
    /// - Parameters:
    ///   - error: SDK failure to classify, not a provider wrapper or cancellation.
    ///   - correlationId: Operation identifier used when creating a new MFA error.
    /// - Returns: The existing MFA error, or a new error with exactly one public classifier set.
    // swiftlint:disable:next function_body_length cyclomatic_complexity
    static func from(_ error: Error, correlationId: UUID) -> MSALNativeAuthMFAError {
        if let error = error as? MSALNativeAuthMFAError { return error }
        guard let reason = error as? Reason else {
            return MSALNativeAuthMFAError(
                type: .generalError, errorDescription: "Unable to complete the MFA operation.", correlationId: correlationId
            )
        }
        let type: ErrorType
        let message: String
        switch reason {
        case .invalidActivationInput:
            type = .generalError
            message = "The activation code or URL is invalid."
        case .invalidNumber:
            type = .invalidCode
            message = "Enter 1-10 ASCII digits for number matching."
        case .untrustedEndpoint:
            type = .generalError
            message = "The MFA service destination was rejected. Do not bypass destination validation."
        case .invalidDeviceToken:
            type = .generalError
            message = "The APNs device token is invalid."
        case .missingPushRegistration:
            type = .pushTokenMissing
            message = "Supply the current APNs token through updatePushRegistration before continuing."
        case .registrationNotFound:
            type = .registrationNotFound
            message = "The requested registration does not exist locally. Reload the registration list."
        case .unknownAccount:
            type = .generalError
            message = "The registered account is no longer available."
        case .invalidResponse:
            type = .generalError
            message = "Required MFA response or account data is missing or invalid."
        case .transportFailure:
            type = .generalError
            message = "Communication with the MFA service failed. A submitted operation may already have completed."
        case .transportTimedOut:
            type = .generalError
            message = "The MFA service request timed out. A submitted operation may already have completed."
        case .connectivityFailure:
            type = .generalError
            message = "The MFA service connection failed. A submitted operation may already have completed."
        case .validationInterrupted:
            type = .generalError
            message = "MFA validation was interrupted. The submitted outcome is not established."
        case .internalFailure:
            type = .generalError
            message = "An internal MFA operation failed. The submitted outcome is not established."
        case .httpFailure(let status):
            type = .generalError
            message = "The MFA service returned HTTP \(status). A submitted operation may already have completed."
        case .serviceFailure, .expiredAuthenticationChallenge:
            type = .generalError
            message = "The MFA service reported a failure. A submitted operation may already have completed."
        case .enrollmentRejected:
            type = .generalError
            message = "The MFA service rejected the operation. Do not automatically replay a submitted request."
        case .sasClientUnavailable:
            type = .generalError
            message = "MFA API is not implemented."
        case .validationOnlyEndpoint:
            type = .generalError
            message = "The EEID endpoint only validated the contract; it did not execute the MFA workflow."
        case .networkUnavailable:
            type = .generalError
            message = "MFA networking is not implemented."
        case .storageUnavailable:
            type = .generalError
            message = "MFA persistence is not implemented."
        case .storageFailure(let status):
            type = .generalError
            message = "Unable to read or persist MFA registration state (storage status \(status))."
        case .missingSecretKey:
            type = .generalError
            message = "The registered account has no usable signing secret."
        case .operationInProgress:
            type = .generalError
            message = "Another operation is active or a newer push token superseded this update. Wait for active work to finish."
        case .outcomeUnknown:
            type = .generalError
            message = "A submitted operation has an unresolved outcome. Do not replay it without service-defined recovery."
        case .unsupportedDeletionCloud:
            type = .generalError
            message = "Server deletion currently supports commercial-cloud registrations only."
        case .validationTimedOut:
            type = .generalError
            message = "MFA validation timed out. Check push delivery and forwarding before reconciling."
        case .unexpectedNotification:
            type = .generalError
            message = "The notification is malformed or does not match the pending validation."
        case .invalidSession:
            type = .generalError
            message = "The session is invalid or already submitted. Do not reuse it."
        case .completedSession:
            type = .invalidChallenge
            message = "The challenge is expired or completed, or a decision is already being submitted."
        case .unsupportedPolicy:
            type = .generalError
            message = "The session requires unsupported policy. No actionable session was returned."
        case .appLockVerificationRequired:
            type = .generalError
            message = "Approval requires an available App Lock verifier. No response was submitted."
        case .appLockVerificationFailed:
            type = .generalError
            message = "App Lock verification did not succeed. No response was submitted."
        case .invalidDeletionToken:
            type = .generalError
            message = "Token acquisition did not provide a valid delegated Graph token for deletion."
        case .deletionAccountMismatch:
            type = .userSignedInWithMismatchedAccount
            message = "Sign in with the account being deleted and its expected authority. No deletion request was sent."
        }
        return MSALNativeAuthMFAError(type: type, errorDescription: message, correlationId: correlationId, reason: reason)
    }
}
