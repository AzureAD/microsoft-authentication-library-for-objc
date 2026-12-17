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

/// Registration metadata returned after validating delivery of an enrollment push.
///
/// The manager reconciles this response with the activation identity before confirming enrollment.
/// Retained only for the current flow; a later enrollment must validate again.
internal struct MSALNativeAuthSASValidationResult: Codable, Sendable {
    /// Username to compare with activation; an empty value leaves activation as the identity source.
    let username: String
    /// Account display name used in the registration result.
    let accountName: String
    /// Server-provided grouping value retained with the registration for discovery identity matching.
    let groupKey: String
    /// Opaque SAS anti-abuse value retained for subsequent requests.
    let dosPreventer: String
}

internal extension MSALNativeAuthSASValidationResult {
    init(xml: MSALNativeAuthMFAXMLElement) throws {
        let accountName = try xml.value("accountName")
        guard !accountName.isEmpty else { throw MSALNativeAuthMFAError.Reason.invalidResponse }
        self.init(
            username: try xml.value("username"), accountName: accountName,
            groupKey: try xml.optionalValue("groupKey") ?? "", dosPreventer: try xml.value("dosPreventer")
        )
    }
}
