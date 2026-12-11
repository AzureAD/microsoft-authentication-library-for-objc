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

/// Parsed push fields used to correlate enrollment or token-change validation with a pending operation.
///
/// Parsing alone does not establish that the callback belongs to the active operation. The manager checks
/// scenario, routing, and required account metadata before submitting validation to SAS.
internal struct MSALNativeAuthSASValidationNotification: Sendable {
    /// Notification identifier used to retrieve enrollment validation.
    let guid: String
    /// Callback destination subject to client trust checks and manager routing checks.
    let endpoint: URL
    /// Protocol-identified scenario. An absent scenario can identify enrollment, but never a V2 token change.
    let scenario: MSALNativeAuthSASValidationScenario?
    /// Server counter required by the manager for token-change completion.
    let counter: UInt64?
    /// Tenant identifier required to match the pending account for token-change validation.
    let tenantId: String?
    /// Optional routing evidence retained by the parser; requiredness is specific to the SAS protocol.
    var replicationScope: String?
    var routingHint: String?
    var countryCode: String?

    /// Checks the captured account context without treating local attempt IDs as server correlation.
    /// Legacy V2 compares the full routing tuple with absent values treated as empty.
    /// EEID may omit routing fields, but any supplied value must match the pending account.
    func validateTokenChange(
        for account: MSALNativeAuthMFAAccountRecord,
        requireRoutingMetadata: Bool = true
    ) throws {
        guard scenario == .tokenChange, counter != nil, tenantId == account.tenantId else {
            throw MSALNativeAuthMFAError.Reason.unexpectedNotification
        }
        let routing = [
            (replicationScope, account.replicationScope),
            (routingHint, account.routingHint),
            (countryCode, account.countryCode)
        ]
        guard routing.allSatisfy({ received, expected in
            (!requireRoutingMetadata && received == nil) || (received ?? "") == expected
        }) else {
            throw MSALNativeAuthMFAError.Reason.unexpectedNotification
        }
    }
}
