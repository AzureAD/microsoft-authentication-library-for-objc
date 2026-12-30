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

internal final class MSALNativeAuthSASEEIDCheckForAuthenticationResponse:
    MSALNativeAuthSASCheckForAuthenticationResponse, MSALNativeAuthSASDiscoveryParsing {
    private typealias Failure = MSALNativeAuthMFAError.Reason

    static func parse(_ response: Response) throws -> MSALNativeAuthSASPendingAuthentication? {
        // A device lookup failure is not evidence of an empty inbox.
        try requireSuccess(response.resultCode(field: resultField))
        let xml = response.xml
        let username = try xml.value("username")
        guard !username.isEmpty else { throw Failure.invalidResponse }
        return try MSALNativeAuthSASPendingAuthentication(
            xml: xml,
            registrationId: response.registrationId(),
            endpoint: MSALNativeAuthSASEEIDRoute.notification(xml.value("padUrl")),
            username: username
        )
    }
}
