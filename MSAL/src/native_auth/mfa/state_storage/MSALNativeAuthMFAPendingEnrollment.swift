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

/// Persisted checkpoint for an enrollment that has not yet been saved as a confirmed registration.
///
/// Written before activation so an interrupted request cannot be retried as if it never reached SAS.
/// Saved activation and validation results allow continuation only for matching input and APNs token;
/// missing activation or an outstanding confirmation is treated as an unknown outcome rather than retried.
/// Contains activation credentials and personal data; never log the checkpoint or its encoded representation.
internal struct MSALNativeAuthMFAPendingEnrollment: Codable, Sendable {
    /// Local operation ID tying validation callbacks and state updates to this enrollment attempt.
    let id: UUID

    /// Hex-encoded SHA-256 of the activation endpoint, newline, and activation code, used to match retry input.
    let inputDigest: String

    /// APNs token used for activation; continuation requires the same token.
    let token: String

    /// Saved activation response, including credentials; nil means activation has no durably recorded result.
    var activation: MSALNativeAuthSASActivationResult?

    /// Saved enrollment push-validation response, reusable with `validationEndpoint` when resuming.
    var validation: MSALNativeAuthSASValidationResult?

    /// SAS endpoint associated with the saved validation response.
    var validationEndpoint: URL?

    /// Set and persisted before confirmation is sent, blocking retries if its outcome is uncertain.
    /// A definitive confirmation rejection clears this flag; successful enrollment removes the checkpoint.
    var confirming = false

    enum CodingKeys: String, CodingKey {
        case id, inputDigest, token, activation, validation, validationEndpoint, confirming
    }
}

// Decode earlier persisted XML without requiring a live SAS client.
extension MSALNativeAuthMFAPendingEnrollment {
    private enum LegacyResponseKey: String, CodingKey { case name }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        inputDigest = try values.decode(String.self, forKey: .inputDigest)
        token = try values.decode(String.self, forKey: .token)
        confirming = try values.decode(Bool.self, forKey: .confirming)
        validationEndpoint = try values.decodeIfPresent(URL.self, forKey: .validationEndpoint)
        if values.contains(.activation), try !values.decodeNil(forKey: .activation) {
            let nested = try values.superDecoder(forKey: .activation)
            if try nested.container(keyedBy: LegacyResponseKey.self).contains(.name) {
                activation = try MSALNativeAuthSASActivationResult(legacyXML: MSALNativeAuthMFAXml(from: nested))
            } else {
                activation = try MSALNativeAuthSASActivationResult(from: nested)
            }
        }
        if values.contains(.validation), try !values.decodeNil(forKey: .validation) {
            let nested = try values.superDecoder(forKey: .validation)
            if try nested.container(keyedBy: LegacyResponseKey.self).contains(.name) {
                validation = try MSALNativeAuthSASValidationResult(legacyXML: MSALNativeAuthMFAXml(from: nested))
            } else {
                validation = try MSALNativeAuthSASValidationResult(from: nested)
            }
        }
    }
}
