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

/// Defines the SAS operations used by MFA orchestration for enrollment, token updates, and authentication.
///
/// Implementations own input and endpoint validation, token encoding, request proofs, wire formats, and policy decoding.
/// Implementations also own endpoint discovery and any routing cache, including concurrent access and invalidation.
/// Results expose normalized values rather than wire envelopes or service result codes. Registration persistence,
/// duplicate suppression, callback coordination, and public error mapping remain the caller's responsibility.
///
/// Operations throw internal MFA failure reasons or propagate underlying operation errors. Only a definitive enrollment
/// rejection may use `enrollmentRejected`; cancellation or transport failure does not establish a safe-to-retry outcome.
/// Unsupported operations must fail explicitly rather than fabricate success or silently use another SAS protocol.
internal protocol MSALNativeAuthSASClient: Sendable {
    /// Converts public enrollment parameters into activation input for this SAS protocol.
    /// - Parameter parameters: Registration input supplied by the app.
    /// - Returns: The activation code and destination to pass to `activate`.
    /// - Throws: Invalid or unsupported input, an untrusted destination, or an unavailable implementation.
    func activationInput(_ parameters: MSALNativeAuthMFARegistrationParameters) throws -> MSALNativeAuthMFAActivation

    /// Encodes an APNs token using this client's wire representation.
    /// - Parameters:
    ///   - data: Raw device-token bytes supplied by APNs.
    ///   - environment: APNs environment associated with the app's signed entitlement.
    /// - Returns: The encoded token used by subsequent SAS operations.
    /// - Throws: Invalid token input or an unavailable implementation.
    func deviceToken(_ data: Data, environment: MSALNativeAuthMFAAPNsEnvironment) throws -> String

    /// Parses an Apple notification payload without fetching its challenge or completing validation.
    /// - Parameter payload: The raw notification dictionary received from Apple.
    /// - Returns: Normalized SAS notification fields, or `nil` for an unrelated notification.
    /// - Throws: Malformed SAS content, an untrusted endpoint, or an unavailable implementation.
    func notification(_ payload: [AnyHashable: Any]) throws -> MSALNativeAuthSASNotification?

    /// Validates a V2 callback against the account snapshot captured before Start.
    /// The default follows legacy SAS's exact routing-tuple comparison. Protocols with optional routing echoes
    /// must still reject supplied mismatches and require V2 identification, tenant equality, and a counter.
    /// - Throws: `unexpectedNotification` without consuming the pending attempt when the callback does not match.
    func validateTokenChangeNotification(
        _ notification: MSALNativeAuthSASValidationNotification,
        for account: MSALNativeAuthMFAAccountRecord
    ) throws

    /// Resolves the validated destination for a new operation, using this protocol's discovery/cache policy.
    /// The caller retains the returned route for the operation; later resolution must not redirect active work.
    /// - Throws: Invalid or untrusted routing information, cancellation, or discovery failures.
    func resolveEndpoint(for account: MSALNativeAuthMFAAccountRecord) async throws -> URL

    /// Invalidates derived routing state associated with a removed registration's endpoint.
    /// This does not remove credentials or change issued-session routes. Stateless clients do nothing.
    /// Must synchronize with concurrent resolution and prevent invalidated in-flight results from refilling the cache.
    func invalidateEndpoints(for account: MSALNativeAuthMFAAccountRecord)

    /// Selects and validates a destination from a discovered SAS endpoint map.
    /// - Parameters:
    ///   - scope: The account's replication scope.
    ///   - endpoints: The server-provided routing map.
    /// - Returns: The destination selected according to this client's routing rules.
    /// - Throws: Missing, invalid, untrusted, or unsupported routing information.
    func endpoint(for scope: String, in endpoints: MSALNativeAuthSASEndpoints) throws -> URL

    /// Starts enrollment and retrieves the account identity and credentials needed for confirmation.
    /// Returning successfully does not mean enrollment has been confirmed or persisted.
    /// - Parameters:
    ///   - input: Activation code and endpoint produced by `activationInput`.
    ///   - token: APNs token encoded by `deviceToken`.
    ///   - deviceName: Device metadata included in the activation request.
    /// - Returns: Activation identity, secret, and confirmation code; these must not be logged.
    /// - Throws: Invalid input/response, enrollment rejection, or an operation error.
    func activate(
        input: MSALNativeAuthMFAActivation, token: String, deviceName: String
    ) async throws -> MSALNativeAuthSASActivationResult

    /// Confirms activation after enrollment push validation has completed.
    /// - Parameters:
    ///   - code: Confirmation code returned by `activate`.
    ///   - endpoint: The activation destination.
    /// - Returns: The server-issued registration identifier.
    /// - Throws: Enrollment rejection, an invalid response, or an operation error.
    func confirmActivation(code: String, endpoint: URL) async throws -> String

    /// Validates delivery of an enrollment push and retrieves its registration metadata.
    /// - Parameters:
    ///   - guid: Validation identifier supplied by the push notification.
    ///   - token: Encoded APNs token for the pending enrollment.
    ///   - endpoint: Validation destination supplied by the notification and checked by the client.
    /// - Returns: Metadata for the caller to reconcile with the pending activation before confirmation.
    /// - Throws: Invalid notification/response data or an operation error.
    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult

    /// Initiates a registered account's APNs destination change; completion requires a later validation callback.
    /// - Parameters:
    ///   - account: Existing registration and credentials authorizing the change.
    ///   - token: Encoded replacement APNs token.
    ///   - environment: APNs environment for the replacement token.
    ///   - endpoint: Routed SAS destination for the account.
    /// - Throws: Invalid account/token data, a rejected response, or an operation error.
    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws

    /// Completes a token change using the matching validation push; the caller persists the confirmed token afterward.
    /// - Parameters:
    ///   - account: Registration associated with the pending change.
    ///   - token: Encoded replacement token recorded for that change.
    ///   - counter: Server counter supplied by the matching validation notification.
    ///   - endpoint: Validated callback destination.
    /// - Throws: Invalid or mismatched completion data, a rejected response, or an operation error.
    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws

    /// Projects protocol-specific polling token inputs without changing the stored account or challenge identity.
    /// Legacy clients substitute the global activated token; other protocols retain their account token.
    func pendingAuthenticationAccount(
        _ account: MSALNativeAuthMFAAccountRecord, activatedToken: String?
    ) -> MSALNativeAuthMFAAccountRecord

    /// Discovers pending authentication without treating discovery itself as an actionable challenge.
    /// - Parameters:
    ///   - account: Registration used to query SAS.
    ///   - previousToken: Previous encoded APNs token, when available for protocol-specific reconciliation.
    ///   - endpoint: Routed SAS destination for discovery.
    /// - Returns: Pending challenge and registration identity, or `nil` only for a recognized no-work response.
    /// - Throws: Invalid discovery data or an operation error; unknown result codes must not be mapped to no work.
    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication?

    /// Whether two registrations produce equivalent discovery requests at the same destination.
    /// The manager separately compares exact URLs and supplies the same previous token for the whole pass.
    /// Implementations must compare all remaining wire inputs, including credentials and routing metadata.
    func canSharePendingAuthenticationQuery(
        _ account: MSALNativeAuthMFAAccountRecord, with other: MSALNativeAuthMFAAccountRecord
    ) -> Bool

    /// Classifies only protocol-specific auth-details failures that end a polling pass without a session.
    /// Must not suppress transport, cancellation, malformed responses, or account/endpoint binding failures.
    /// This classification is not used for push processing or authentication decisions.
    func shouldSuppressPendingAuthenticationError(_ error: Error) -> Bool

    /// Fetches authoritative challenge details for account binding and decision submission.
    /// - Parameters:
    ///   - guid: Expected challenge identifier; empty lookup is permitted only when supported by the SAS protocol.
    ///   - token: Current encoded APNs token.
    ///   - account: Expected registration, when known from discovery; may be absent for a push lookup.
    ///   - counter: Optional server counter from discovery.
    ///   - endpoint: Validated challenge-retrieval destination.
    /// - Returns: Challenge identity, policy, routing metadata, and opaque context to retain for the decision.
    /// - Throws: Invalid or unsupported lookup data, an invalid response, or an operation error.
    func fetchAuthenticationChallenge(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL
    ) async throws -> MSALNativeAuthSASAuthenticationResult

    /// Projects a complete enhanced push into a challenge bound to a local registration, without a network request.
    /// Returns nil when required data or a matching account is unavailable, so the caller fetches details from SAS.
    /// Implementations validate the endpoint, identity, supported policy and protocol-specific decision context.
    /// Expiration comes only from the push's Unix timestamp, never notification arrival or a guessed lifetime.
    /// - Throws: Invalid binding or unsupported policy; a rejected policy must not become a weaker challenge.
    func authenticationChallenge(
        from fields: [String: String], guid: String, token: String,
        accounts: [MSALNativeAuthMFAAccountRecord], endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult?

    /// Submits the number-matching response using this protocol's authentication semantics.
    /// - Parameters:
    ///   - challenge: Validated fetched or enhanced-push challenge, including unchanged client-owned context.
    ///   - token: Encoded APNs token associated with the session.
    ///   - account: Registration bound to the challenge.
    ///   - number: User-entered matching number.
    ///   - endpoint: Destination retained when the challenge was issued.
    ///   - appLockEvidence: Fresh manager-owned evidence; validate binding and required usage before dispatch.
    /// - Returns: Approval for a correct number, or denial for the protocol's confirmed wrong-number response.
    /// No additional authentication-result request is sent for a wrong number.
    /// - Throws: Malformed input/response, an inactive challenge, other service rejections, or an operation error.
    func submitNumberMatchingResponse(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence
    ) async throws -> MSALNativeAuthMFADecision

    /// Submits approval without number matching, or denial, for a validated challenge.
    /// A successful acknowledgment is not an access token or proof that the relying application completed sign-in.
    /// - Parameters:
    ///   - challenge: Fetched or enhanced-push challenge and its unchanged client-owned context.
    ///   - token: Encoded APNs token associated with the session.
    ///   - account: Registration bound to the challenge.
    ///   - approved: Whether to approve rather than deny; unsupported decisions must fail explicitly.
    ///   - endpoint: Destination retained when the challenge was issued.
    ///   - appLockEvidence: Fresh manager-owned evidence; denial must use `.notUsed`.
    /// - Throws: Invalid or unsupported decision data, a rejected response, or an operation error.
    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, approved: Bool, endpoint: URL,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence
    ) async throws

    /// Retrieves a replication-scope routing map when supported by this SAS protocol.
    /// - Parameter endpoint: The account's existing destination used for discovery.
    /// - Returns: Routing values to pass to `endpoint(for:in:)` before use.
    /// - Throws: Unsupported discovery, invalid routing data, or an operation error.
    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASEndpoints
}

internal extension MSALNativeAuthSASClient {
    func pendingAuthenticationAccount(
        _ account: MSALNativeAuthMFAAccountRecord, activatedToken: String?
    ) -> MSALNativeAuthMFAAccountRecord {
        account
    }

    func canSharePendingAuthenticationQuery(
        _ account: MSALNativeAuthMFAAccountRecord, with other: MSALNativeAuthMFAAccountRecord
    ) -> Bool {
        false
    }

    func shouldSuppressPendingAuthenticationError(_ error: Error) -> Bool {
        false
    }

    func authenticationChallenge(
        from fields: [String: String], guid: String, token: String,
        accounts: [MSALNativeAuthMFAAccountRecord], endpoint: URL
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        // Clients opt into enhanced pushes only when they can preserve their decision binding.
        return nil
    }

    func validateTokenChangeNotification(
        _ notification: MSALNativeAuthSASValidationNotification,
        for account: MSALNativeAuthMFAAccountRecord
    ) throws {
        try notification.validateTokenChange(for: account)
    }
}

/// Identifies why an APNs device token is being validated, not a user's approval or denial of a sign-in.
/// The manager records the expected scenario when starting an operation and checks any scenario supplied by the push.
internal enum MSALNativeAuthSASValidationScenario: Equatable, Sendable {
    /// Validates push delivery for a new registration before confirming its activation.
    case enrollment

    /// Validates a replacement APNs token for an existing registration without reenrolling the account.
    case tokenChange
}

/// Normalized SAS push content returned by `MSALNativeAuthSASClient.notification(_:)`.
///
/// Unlike the raw Apple payload, this value can cross actor boundaries. It tells the manager which SAS operation
/// to perform; parsing or receiving it does not complete enrollment, validate a token, or approve a sign-in.
internal enum MSALNativeAuthSASNotification: Sendable {
    /// Signals a sign-in challenge. Complete enhanced fields can avoid the initial SAS details request.
    /// The client validates policy and local account binding; incomplete data falls back to SAS retrieval.
    case authentication(guid: String, endpoint: URL, fields: [String: String] = [:])

    /// Carries callback fields for enrollment or device-token change validation.
    /// The manager checks them against its pending context before performing the corresponding SAS validation request.
    case validation(MSALNativeAuthSASValidationNotification)
}
