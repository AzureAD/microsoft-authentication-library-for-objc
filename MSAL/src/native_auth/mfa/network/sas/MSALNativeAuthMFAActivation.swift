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
/// Converts manual or QR registration input into the code and trusted destination used by the activation request.
internal struct MSALNativeAuthMFAActivation: Equatable, Sendable {
    private static let maximumCodeBytes = 1024
    private static let maximumQRBytes = 8192
    private static let activationHost = "activate_account"
    private static let loginHost = "login.microsoftonline.com"
    private static let activationPath = "/authenticatorApp/activateAccount"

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

    init(code: String, url: String) throws {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, code.utf8.count <= Self.maximumCodeBytes,
              !code.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw MSALNativeAuthMFAError.Reason.invalidActivationInput
        }

        self.code = code
        self.endpoint = try MSALNativeAuthMFASASEndpoint.validate(url.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    init(qrCode: String) throws {
        guard qrCode.utf8.count <= Self.maximumQRBytes,
              let parts = URLComponents(string: qrCode),
              parts.user == nil,
              parts.password == nil,
              parts.fragment == nil,
              let items = parts.queryItems else {
            throw MSALNativeAuthMFAError.Reason.invalidActivationInput
        }

        let isLegacyActivation = parts.host?.lowercased() == Self.activationHost
        let accountTypes = items.filter { $0.name == "accountType" }
        let isHTTPSActivation = parts.scheme?.lowercased() == "https"
            && parts.host?.lowercased() == Self.loginHost
            && (parts.port == nil || parts.port == 443)
            && parts.percentEncodedPath == Self.activationPath
            && accountTypes.count == 1
            && accountTypes.first?.value == "mfa"
        guard isLegacyActivation || isHTTPSActivation else {
            throw MSALNativeAuthMFAError.Reason.invalidActivationInput
        }

        let codes = items.filter { $0.name == "code" }
        let urls = items.filter { $0.name == "url" }
        guard codes.count == 1, urls.count == 1,
              let code = codes.first?.value, let url = urls.first?.value else {
            throw MSALNativeAuthMFAError.Reason.invalidActivationInput
        }

        try self.init(code: code, url: url)
    }
}
