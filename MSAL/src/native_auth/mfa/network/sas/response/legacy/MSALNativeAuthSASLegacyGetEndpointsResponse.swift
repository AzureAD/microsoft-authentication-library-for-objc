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

/// Server-provided SAS destinations indexed by replication scope.
///
/// Values remain strings until the SAS client selects and validates a destination for an operation.
internal struct MSALNativeAuthSASLegacyGetEndpointsResponse: Sendable {
    /// Default destination supplied by discovery; its use depends on the client's routing rules.
    let defaultURL: String
    /// Mapping from replication-scope identifiers to destination strings.
    let urlsByReplicationScope: [String: String]
}

internal extension MSALNativeAuthSASLegacyGetEndpointsResponse {
    init(xml: MSALNativeAuthMFAXMLElement) throws {
        _ = try xml.value("version")
        let defaultURL = try xml.value("defaultUrl")
        guard !defaultURL.isEmpty else { throw MSALNativeAuthMFAError.Reason.invalidResponse }

        var urlsByReplicationScope: [String: String] = [:]
        for item in try xml.child("endpoints").children {
            let url = try item.value("url")
            let scopes = try item.value("replicationScopes").split(separator: ",", omittingEmptySubsequences: false)
            for scope in scopes {
                let scope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !scope.isEmpty, urlsByReplicationScope[scope] == nil else { throw MSALNativeAuthMFAError.Reason.invalidResponse }
                urlsByReplicationScope[scope] = url
            }
        }
        self.init(defaultURL: defaultURL, urlsByReplicationScope: urlsByReplicationScope)
    }
}
