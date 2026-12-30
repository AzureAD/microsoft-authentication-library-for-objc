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
    private typealias Endpoint = MSALNativeAuthSASEndpoint
    private static let microsoftDomains = ["microsoft.com", "microsoft.us", "microsoft.cn"]
    private static let padDomains = microsoftDomains + ["phonefactor.net"]
    private static let padPath = "/pad"
    private static let communicatorPath = "/mac/MobileAppCommunicator.svc"

    static func activation(_ value: String) throws -> URL {
        let endpoint = try Endpoint(value)
        guard endpoint.components.query == nil, !endpoint.components.path.lowercased().hasPrefix("/eeid/") else {
            throw Failure.untrustedEndpoint
        }
        try validateHost(endpoint.host, domains: microsoftDomains)
        return endpoint.url
    }

    static func notification(_ value: String) throws -> URL {
        try phoneApp(value, defaultToPad: true)
    }

    static func phoneApp(_ value: String) throws -> URL {
        try phoneApp(value, defaultToPad: false)
    }

    private static func phoneApp(_ value: String, defaultToPad: Bool) throws -> URL {
        let endpoint = try Endpoint(value, notification: defaultToPad)
        var parts = endpoint.components
        if defaultToPad, parts.percentEncodedPath.isEmpty, parts.query == nil {
            parts.percentEncodedPath = padPath
        }

        switch parts.percentEncodedPath {
        case padPath:
            guard parts.query == nil else { throw Failure.untrustedEndpoint }
            try validateHost(endpoint.host, domains: padDomains)
        case communicatorPath, communicatorPath + "/":
            try validateHost(endpoint.host, domains: microsoftDomains)
        default:
            throw Failure.untrustedEndpoint
        }
        guard let url = parts.url else { throw Failure.untrustedEndpoint }
        return url
    }

    private static func validateHost(_ host: String, domains: [String]) throws {
        guard domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            throw Failure.untrustedEndpoint
        }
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
}
