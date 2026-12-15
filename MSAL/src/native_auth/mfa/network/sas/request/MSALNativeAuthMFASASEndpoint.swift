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

internal enum MSALNativeAuthMFASASEndpoint {
    private static let maximumURLBytes = 4096
    private static let padPath = "/pad"
    private static let communicatorPath = "/mac/MobileAppCommunicator.svc"
    enum Route: MSALNativeAuthMFASASRoute {
        case activation, phoneApp

        func validate(_ request: URLRequest) throws {
            guard let url = request.url, request.httpMethod == "POST", request.httpBody != nil else {
                throw MSALNativeAuthMFAError.Reason.invalidResponse
            }

            switch self {
            case .activation:
                _ = try MSALNativeAuthMFASASEndpoint.validate(url.absoluteString)
            case .phoneApp:
                _ = try MSALNativeAuthMFASASEndpoint.phoneApp(url.absoluteString)
            }
        }

        func validateSASResponse(_ response: HTTPURLResponse) throws {
            guard response.statusCode == 200 else {
                throw MSALNativeAuthMFAError.Reason.httpFailure(statusCode: response.statusCode)
            }
        }
    }

    static func validate(_ value: String, allowsLegacyService: Bool = false) throws -> URL {
        try validate(value, allowsLegacyService: allowsLegacyService, allowsQuery: false)
    }

    private static func validate(_ value: String, allowsLegacyService: Bool, allowsQuery: Bool) throws -> URL {
        let trustedDomains = ["microsoft.com", "microsoft.us", "microsoft.cn"] + (allowsLegacyService ? ["phonefactor.net"] : [])
        guard value.utf8.count <= maximumURLBytes,
              let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https",
              parts.user == nil,
              parts.password == nil,
              parts.fragment == nil,
              (allowsQuery || parts.query == nil),
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(),
              trustedDomains.contains(where: { domain in host == domain || host.hasSuffix("." + domain) }),
              let url = parts.url else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }
        return url
    }

    static func notification(_ value: String) throws -> URL {
        guard value.utf8.count <= maximumURLBytes else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }

        let absolute = value.contains("://") ? value : "https://" + value
        guard let parts = URLComponents(string: absolute) else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }

        if parts.percentEncodedPath.isEmpty, parts.query == nil, parts.fragment == nil {
            return try phoneApp(absolute + padPath)
        }
        return try phoneApp(absolute)
    }

    static func phoneApp(_ value: String) throws -> URL {
        guard value.utf8.count <= maximumURLBytes, !value.contains("\\"),
              !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              let parts = URLComponents(string: value),
              parts.url?.absoluteString == value,
              let hostRange = parts.rangeOfHost, !value[hostRange].contains("%"),
              [padPath, communicatorPath, communicatorPath + "/"].contains(parts.percentEncodedPath) else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }

        let isMAC = parts.percentEncodedPath != padPath
        if let items = parts.queryItems {
            guard isMAC, !items.isEmpty,
                  Set(items.map(\.name)).count == items.count,
                  items.allSatisfy({ item in
                      guard ["su", "ignored"].contains(item.name), let value = item.value, !value.isEmpty else {
                          return false
                      }
                      return !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                  }) else {
                throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
            }
        }

        return try validate(value, allowsLegacyService: !isMAC, allowsQuery: isMAC)
    }
}
