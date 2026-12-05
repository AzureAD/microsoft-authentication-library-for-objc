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

internal enum MSALNativeAuthMFANotification {
    static func fields(_ payload: [AnyHashable: Any]) throws -> [String: String] {
        let source = payload["data"] as? [AnyHashable: Any] ?? payload
        guard let type = source["type"] else { return [:] }
        guard let type = type as? String else { throw MSALNativeAuthMFAError.Reason.unexpectedNotification }
        guard ["auth", "validate"].contains(type) else { return [:] }
        var fields = ["type": type]
        for key in ["guid", "url", "oathCounter", "tenantId", "deviceToken"] {
            if let value = source[key] {
                guard let text = value as? String, !text.isEmpty, text.utf8.count <= 4096 else {
                    throw MSALNativeAuthMFAError.Reason.unexpectedNotification
                }
                fields[key] = text
            }
        }
        // Scenario compatibility and empty routing semantics belong to the protocol adapter.
        for key in ["validationScenario", "replicationScope", "routingHint", "countryCode", "deviceTokenChangeVersion"] {
            if let value = source[key] {
                guard let text = value as? String, text.utf8.count <= 4096 else {
                    throw MSALNativeAuthMFAError.Reason.unexpectedNotification
                }
                fields[key] = text
            }
        }
        return fields
    }
}
