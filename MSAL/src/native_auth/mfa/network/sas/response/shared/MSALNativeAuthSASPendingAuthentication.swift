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

/// Discovery result identifying a pending authentication and the registration to which it belongs.
///
/// This is not yet an actionable session. The manager matches registration identity and then retrieves
/// authoritative challenge details through `authentication`.
internal struct MSALNativeAuthSASPendingAuthentication: Sendable {
    /// Challenge identifier supplied by discovery.
    let guid: String
    /// Identifier used to locate the corresponding local registration.
    let registrationId: String
    /// Grouping value checked against the matched registration.
    let groupKey: String
    /// Destination used to retrieve the challenge, subject to client endpoint validation.
    let endpoint: URL
    /// Username checked alongside the registration identifier and grouping value.
    let username: String
    /// Optional server counter passed to challenge retrieval when supplied by the protocol.
    let counter: UInt64?
}

internal extension MSALNativeAuthSASPendingAuthentication {
    init(xml: MSALNativeAuthMFAXMLElement, registrationId: String, endpoint: URL, username: String) throws {
        guard let counter = UInt64(try xml.value("oathCounter")) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        try self.init(
            guid: "",
            registrationId: registrationId,
            groupKey: xml.optionalValue("groupKey") ?? "",
            endpoint: endpoint,
            username: username,
            counter: counter
        )
    }
}
