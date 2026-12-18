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
        guard value.utf8.count <= MSALNativeAuthMFASASRequest.maximumURLBytes, let parts = URLComponents(string: value),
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

    func validateHeaders(_ response: HTTPURLResponse) throws {
        if let flag = response.value(forHTTPHeaderField: Self.validationOnlyHeader) {
            guard ["false", "0"].contains(flag.lowercased()) else { throw Failure.invalidResponse }
        }
        guard let mime = response.mimeType, ["text/xml", "application/xml"].contains(mime.lowercased()) else {
            throw Failure.invalidResponse
        }
    }
}
