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

/// Host-owned local authentication invoked by the SDK for one explicit approval.
/// The host owns UI and must marshal presentation to its UI actor.
///
/// - Warning: Experimental API; do not use in production applications.
public protocol MSALNativeAuthMFAAppLockVerifying: Sendable {
    /// Perform fresh biometric or device-passcode verification for this exact SDK-issued session.
    /// Return only after successful verification; throw on failure, unavailable UI, or cancellation.
    /// Do not reuse an earlier verification result. This does not itself approve the sign-in.
    /// The SDK checks cancellation and session validity again after this call returns.
    /// Non-cancellation errors are sanitized into a general `MSALNativeAuthMFAError`;
    /// cancellation propagates separately. Neither submits a server decision.
    func verifyAppLock(for session: MSALNativeAuthMFAAuthSession) async throws
}

/// App-owned approval protection, captured for a single `respond` call.
/// A server-required App Lock cannot be disabled by this configuration.
///
/// - Warning: Experimental API; do not use in production applications.
public struct MSALNativeAuthMFAAppLockConfiguration: Sendable {
    /// Require local verification even when the server does not require it. Defaults to false.
    public let requiresAppLock: Bool

    /// Invoked only for approval requiring local or server App Lock, never for denial.
    /// A missing verifier when required fails before any decision request is sent.
    public let verifier: (any MSALNativeAuthMFAAppLockVerifying)?

    public init(requiresAppLock: Bool = false, verifier: (any MSALNativeAuthMFAAppLockVerifying)? = nil) {
        self.requiresAppLock = requiresAppLock
        self.verifier = verifier
    }
}
