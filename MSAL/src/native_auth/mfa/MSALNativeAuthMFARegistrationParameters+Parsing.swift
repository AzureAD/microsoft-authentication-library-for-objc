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

internal extension MSALNativeAuthMFARegistrationParameters {
    private enum ActivationLink {
        static let legacyHost = "activate_account"
        static let loginHosts: Set<String> = ["login.microsoftonline.com", "login.microsoftonline.us", "login.chinacloudapi.cn"]
        static let path = "/authenticatorApp/activateAccount"
        static let scheme = "https"
        static let port = 443
        static let accountType = "accountType"
        static let mfa = "mfa"
        static let code = "code"
        static let url = "url"
    }

    func parseActivation() throws -> (String, URL) {
        let rawCode: String?
        let rawURL: String?
        if let qrCode {
            guard let parts = URLComponents(string: qrCode), let host = parts.host?.lowercased(),
                  parts.user == nil, parts.password == nil, parts.fragment == nil,
                  let items = parts.queryItems else { throw MSALNativeAuthMFAError.Reason.invalidActivationInput }

            func uniqueValue(_ name: String) -> String? {
                let matches = items.filter { $0.name == name }
                return matches.count == 1 ? matches.first?.value : nil
            }

            guard host == ActivationLink.legacyHost ||
                    (parts.scheme?.lowercased() == ActivationLink.scheme && ActivationLink.loginHosts.contains(host) &&
                     (parts.port == nil || parts.port == ActivationLink.port) &&
                     parts.percentEncodedPath.caseInsensitiveCompare(ActivationLink.path) == .orderedSame &&
                     uniqueValue(ActivationLink.accountType)?.lowercased() == ActivationLink.mfa) else {
                throw MSALNativeAuthMFAError.Reason.invalidActivationInput
            }
            rawCode = uniqueValue(ActivationLink.code)
            rawURL = uniqueValue(ActivationLink.url)
        } else {
            rawCode = activationCode
            rawURL = activationURL
        }

        guard let code = rawCode?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty,
              !code.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let text = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let endpoint = URL(string: text), endpoint.scheme != nil, let host = endpoint.host, !host.isEmpty else {
            throw MSALNativeAuthMFAError.Reason.invalidActivationInput
        }
        return (code, endpoint)
    }
}
