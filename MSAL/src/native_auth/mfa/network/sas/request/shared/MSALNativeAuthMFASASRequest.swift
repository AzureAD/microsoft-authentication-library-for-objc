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
@_implementationOnly import MSAL_Private

internal protocol MSALNativeAuthMFASASRoute: Sendable {
    static var activation: Self { get }
    static var phoneApp: Self { get }

    func url(_ value: String) throws -> URL
}

internal struct MSALNativeAuthSASEndpoint {
    private static let httpsScheme = "https"
    private static let httpsPort = 443
    private static let forbiddenCharacters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)

    let url: URL
    let host: String
    let components: URLComponents

    init(_ value: String, notification: Bool = false) throws {
        let absolute = notification && !value.contains("://") ? Self.httpsScheme + "://" + value : value
        guard !absolute.contains("\\"),
              !absolute.unicodeScalars.contains(where: Self.forbiddenCharacters.contains),
              let parts = URLComponents(string: absolute), parts.scheme?.lowercased() == Self.httpsScheme,
              parts.port == nil || parts.port == Self.httpsPort,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let host = parts.host?.lowercased(), !host.isEmpty, parts.percentEncodedHost?.lowercased() == host,
              parts.query?.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = parts.url else {
            throw MSALNativeAuthMFAError.Reason.untrustedEndpoint
        }
        self.url = url
        self.host = host
        self.components = parts
    }
}

internal class MSALNativeAuthMFASASRequest: MSALNativeAuthMFAHttpRequest {
    typealias XML = MSALNativeAuthMFAXMLElement
    typealias SessionFactory = () throws -> MSIDURLSessionManager
    private static let postMethod = "POST"

    init(
        endpoint: URL,
        envelope: XML,
        headers: [String: String],
        route: any MSALNativeAuthMFASASRoute,
        correlationId: UUID,
        makeSessionManager: SessionFactory = MSALNativeAuthMFARequestConfigurator.makeSessionManager
    ) throws {
        let validatedEndpoint = try route.url(endpoint.absoluteString)
        var urlRequest = URLRequest(url: validatedEndpoint)
        urlRequest.httpMethod = Self.postMethod
        urlRequest.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        urlRequest.httpBody = Data(envelope.encoded.utf8)

        super.init()

        try MSALNativeAuthMFARequestConfigurator.configure(
            self,
            urlRequest: urlRequest,
            correlationId: correlationId,
            responseSerializer: MSALNativeAuthMFASASResponseSerializer(),
            makeSessionManager: makeSessionManager
        )
    }
}
