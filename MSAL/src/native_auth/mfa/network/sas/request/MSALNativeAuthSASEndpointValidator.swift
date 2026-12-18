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

internal enum MSALNativeAuthSASEndpointValidator {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    fileprivate static let maximumURLBytes = 4096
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

internal enum MSALNativeAuthSASEEIDRoute: MSALNativeAuthMFASASRoute {
    case activation
    case phoneApp

    private typealias Failure = MSALNativeAuthMFAError.Reason
    private static let gateway = "mobileappcommunicator.auth.microsoft.com"
    private static let macPath = "/eeid/mac/MobileAppCommunicator.svc"
    private static let activationPrefix = "/eeid/activatev2/"
    private static let service = "PfPaWs.asmx"
    private static let validationOnlyHeader = "X-MS-EEID-Validation-Only"

    static func notification(_ value: String) throws -> URL {
        try phoneApp.url(value.contains("://") ? value : "https://" + value)
    }

    func url(_ value: String) throws -> URL {
        guard value.utf8.count <= MSALNativeAuthSASEndpointValidator.maximumURLBytes, let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == Self.gateway,
              parts.percentEncodedHost?.lowercased() == Self.gateway,
              parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil,
              parts.fragment == nil, let url = parts.url, url.absoluteString == value else {
            throw Failure.untrustedEndpoint
        }
        if let items = parts.queryItems {
            guard !items.isEmpty, Set(items.map(\.name)).count == items.count,
                  items.allSatisfy({ item in
                      guard let value = item.value else { return false }
                      if item.name == "ts" { return value == "true" || value == "false" }
                      return item.name == "su" && Self.isSegment(value)
                  }) else { throw Failure.untrustedEndpoint }
        }
        let path = parts.percentEncodedPath
        switch self {
        case .phoneApp:
            guard path == Self.macPath else { throw Failure.untrustedEndpoint }
        case .activation:
            let segments = path.dropFirst(Self.activationPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
            guard path.hasPrefix(Self.activationPrefix), segments.count == 3, segments[2] == Self.service,
                  segments.prefix(2).allSatisfy({ Self.isSegment(String($0)) }) else { throw Failure.untrustedEndpoint }
        }
        return url
    }

    private static func isSegment(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    func validate(_ request: URLRequest) throws {
        guard let endpoint = request.url, request.httpMethod == "POST", request.httpBody != nil else {
            throw Failure.invalidResponse
        }
        _ = try url(endpoint.absoluteString)
    }

    func validateSASResponse(_ response: HTTPURLResponse) throws {
        guard response.statusCode == 200 else { throw Failure.httpFailure(statusCode: response.statusCode) }
        if let flag = response.value(forHTTPHeaderField: Self.validationOnlyHeader) {
            guard ["false", "0"].contains(flag.lowercased()) else { throw Failure.invalidResponse }
        }
        guard let mime = response.mimeType, ["text/xml", "application/xml"].contains(mime.lowercased()) else {
            throw Failure.invalidResponse
        }
    }
}
