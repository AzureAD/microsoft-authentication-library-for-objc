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
    private static let unsafeSegmentCharacters = CharacterSet(charactersIn: "/\\%").union(.controlCharacters)

    static func notification(_ value: String) throws -> URL {
        try phoneApp.url(MSALNativeAuthSASEndpoint(value, notification: true))
    }

    func url(_ value: String) throws -> URL {
        try url(MSALNativeAuthSASEndpoint(value))
    }

    private func url(_ endpoint: MSALNativeAuthSASEndpoint) throws -> URL {
        guard endpoint.host == Self.gateway else { throw Failure.untrustedEndpoint }
        let path = endpoint.components.percentEncodedPath
        switch self {
        case .phoneApp:
            guard path == Self.macPath else { throw Failure.untrustedEndpoint }
        case .activation:
            let segments = path.dropFirst(Self.activationPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
            guard path.hasPrefix(Self.activationPrefix), segments.count == 3,
                  segments.last == Substring(MSALNativeAuthSASActivationRequest.activationService),
                  segments.dropLast().allSatisfy(Self.isSegment) else { throw Failure.untrustedEndpoint }
        }
        return endpoint.url
    }

    private static func isSegment(_ segment: Substring) -> Bool {
        guard let text = String(segment).removingPercentEncoding, !text.isEmpty, text != ".", text != ".." else { return false }
        return text.rangeOfCharacter(from: unsafeSegmentCharacters) == nil
    }
}
