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

internal enum MSALNativeAuthSASLegacyEndpointValidator {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private static let maximumURLBytes = MSALNativeAuthMFASASRequest.maximumURLBytes
    private static let httpsScheme = "https"
    private static let httpsPort = 443
    private static let microsoftDomains = ["microsoft.com", "microsoft.us", "microsoft.cn"]
    private static let padDomains = microsoftDomains + ["phonefactor.net"]
    private static let padPath = "/pad"
    private static let communicatorPath = "/mac/MobileAppCommunicator.svc"
    private static let communicatorQueryNames: Set<String> = ["su", "ignored"]
    private static let forbiddenCharacters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)

    static func activation(_ value: String) throws -> URL {
        guard value.utf8.count <= maximumURLBytes,
              let parts = URLComponents(string: value), parts.query == nil,
              !parts.path.lowercased().hasPrefix("/eeid/") else {
            throw Failure.untrustedEndpoint
        }
        return try trustedURL(parts, domains: microsoftDomains)
    }

    static func notification(_ value: String) throws -> URL {
        guard value.utf8.count <= maximumURLBytes else { throw Failure.untrustedEndpoint }
        let absolute = value.contains("://") ? value : httpsScheme + "://" + value
        return try phoneApp(absolute, defaultToPad: true)
    }

    static func phoneApp(_ value: String) throws -> URL {
        try phoneApp(value, defaultToPad: false)
    }

    private static func phoneApp(_ value: String, defaultToPad: Bool) throws -> URL {
        guard value.utf8.count <= maximumURLBytes, !value.contains("\\"),
              !value.unicodeScalars.contains(where: forbiddenCharacters.contains),
              var parts = URLComponents(string: value),
              parts.url?.absoluteString == value,
              let hostRange = parts.rangeOfHost, !value[hostRange].contains("%") else {
            throw Failure.untrustedEndpoint
        }

        if defaultToPad, parts.percentEncodedPath.isEmpty, parts.query == nil, parts.fragment == nil {
            guard value.utf8.count + padPath.utf8.count <= maximumURLBytes else { throw Failure.untrustedEndpoint }
            parts.percentEncodedPath = padPath
        }

        switch parts.percentEncodedPath {
        case padPath:
            guard parts.query == nil else { throw Failure.untrustedEndpoint }
            return try trustedURL(parts, domains: padDomains)
        case communicatorPath, communicatorPath + "/":
            if let items = parts.queryItems {
                try validateCommunicatorQuery(items)
            }
            return try trustedURL(parts, domains: microsoftDomains)
        default:
            throw Failure.untrustedEndpoint
        }
    }

    private static func validateCommunicatorQuery(_ items: [URLQueryItem]) throws {
        guard !items.isEmpty else { throw Failure.untrustedEndpoint }
        var seen = Set<String>()
        for item in items {
            guard communicatorQueryNames.contains(item.name), seen.insert(item.name).inserted,
                  let value = item.value, !value.isEmpty,
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw Failure.untrustedEndpoint
            }
        }
    }

    private static func trustedURL(_ parts: URLComponents, domains: [String]) throws -> URL {
        guard parts.scheme?.lowercased() == httpsScheme,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == httpsPort,
              let host = parts.host?.lowercased(),
              domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              let url = parts.url else {
            throw Failure.untrustedEndpoint
        }
        return url
    }
}

internal enum MSALNativeAuthSASLegacyRoute: MSALNativeAuthMFASASRoute {
    case activation
    case phoneApp

    func url(_ value: String) throws -> URL {
        switch self {
        case .activation: return try MSALNativeAuthSASLegacyEndpointValidator.activation(value)
        case .phoneApp: return try MSALNativeAuthSASLegacyEndpointValidator.phoneApp(value)
        }
    }

    func validateHeaders(_ response: HTTPURLResponse) throws {}
}
