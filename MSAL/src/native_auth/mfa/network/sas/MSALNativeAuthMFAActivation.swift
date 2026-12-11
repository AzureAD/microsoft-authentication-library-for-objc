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

/// Activation input passed from the SAS client's registration-parameter conversion to its enrollment request.
///
/// This immutable value carries the activation code and destination; it does not parse registration parameters,
/// validate either value, or perform network requests. Those responsibilities belong to the SAS client.
internal struct MSALNativeAuthMFAActivation: Equatable, Sendable {
    /// Sensitive activation material used to initiate enrollment. Do not include it in logs or diagnostics.
    let code: String

    /// The SAS destination for the activation request.
    let endpoint: URL

    /// Creates activation input without modifying or validating the supplied values.
    /// - Parameters:
    ///   - code: Activation code obtained from the registration input.
    ///   - endpoint: Activation destination whose routing and trust requirements must be checked by the SAS client.
    init(code: String, endpoint: URL) {
        self.code = code
        self.endpoint = endpoint
    }
}
