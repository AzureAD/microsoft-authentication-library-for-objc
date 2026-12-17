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

/// The service-confirmed outcome of an MFA response submitted through `respond`.
/// Neither outcome means sign-in completed or a token was issued; the hosted flow obtains that outcome separately.
/// A confirmed wrong number returns `denied`; other failures and a thrown `CancellationError` propagate.
/// If the client returns a confirmed decision despite task cancellation, `respond` records and returns that outcome.
/// Cancellation alone does not prove that the service did not apply the decision.
///
/// - Warning: This API is experimental. It may be changed in the future without notice. Do not use in production applications.
public enum MSALNativeAuthMFADecision: Sendable {
    /// The service acknowledged the requested approval.
    case approved

    /// The service acknowledged an explicit denial or rejected the submitted matching number as incorrect.
    /// This completes the local session; it is never a fallback for transport errors or unrecognized service failures.
    case denied
}
