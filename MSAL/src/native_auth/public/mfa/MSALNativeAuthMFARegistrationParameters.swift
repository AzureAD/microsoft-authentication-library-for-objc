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

/// Work/school account-registration input supplied as decoded QR text or an activation code and URL.
/// Both properties are nil for malformed input. Registration verifies that the URL is a trusted service destination.
///
/// - Warning: This API is experimental. It may be changed in the future without notice. Do not use in production applications.
public final class MSALNativeAuthMFARegistrationParameters: Sendable {
    /// Activation code from either input format. Do not log this value.
    public let activationCode: String?

    /// Activation URL from either input format, before service-specific routing. Do not log this value.
    public let activationURL: URL?

    private static let maximumCodeBytes = 1024
    private static let maximumQRBytes = 8192
    private static let activationHost = "activate_account"
    private static let loginHost = "login.microsoftonline.com"
    private static let activationPath = "/authenticatorApp/activateAccount"

    /// Creates activation parameters without requiring account sign-in.
    /// Supply the push destination separately through the manager's `updatePushRegistration` operation.
    public convenience init(qrCode: String) {
        let fields = Self.activationFields(in: qrCode)
        self.init(code: fields?.code, url: fields?.url)
    }

    /// Creates the same activation input as a QR code without requiring a camera.
    /// The URL is the activation URL provided by the enrollment page, not an authority or tenant URL.
    public convenience init(activationCode: String, activationURL: String) {
        self.init(code: activationCode, url: activationURL)
    }

    private init(code: String?, url: String?) {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty, code.utf8.count <= Self.maximumCodeBytes,
              !code.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let text = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let endpoint = URL(string: text), endpoint.scheme != nil, endpoint.host != nil,
              endpoint.absoluteString == text else {
            activationCode = nil
            activationURL = nil
            return
        }
        activationCode = code
        activationURL = endpoint
    }

    private static func activationFields(in qrCode: String) -> (code: String, url: String)? {
        guard qrCode.utf8.count <= maximumQRBytes, let parts = URLComponents(string: qrCode),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let items = parts.queryItems else { return nil }
        let accountTypes = items.filter { $0.name == "accountType" }
        let isHTTPSActivation = parts.scheme?.lowercased() == "https" && parts.host?.lowercased() == loginHost
            && (parts.port == nil || parts.port == 443) && parts.percentEncodedPath == activationPath
            && accountTypes.count == 1 && accountTypes.first?.value == "mfa"
        guard parts.host?.lowercased() == activationHost || isHTTPSActivation else { return nil }

        let codes = items.filter { $0.name == "code" }
        let urls = items.filter { $0.name == "url" }
        guard codes.count == 1, urls.count == 1, let code = codes.first?.value, let url = urls.first?.value else { return nil }
        return (code, url)
    }
}
