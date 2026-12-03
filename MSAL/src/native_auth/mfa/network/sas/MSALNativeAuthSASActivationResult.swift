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

/// Account identity and credentials returned by activation, before enrollment is confirmed.
///
/// Saved with the pending enrollment so confirmation can resume without repeating activation.
/// Contains sensitive identity and credential material; do not log the result.
internal struct MSALNativeAuthSASActivationResult: Codable, Sendable {
    /// Account username used as the enrollment identity source.
    let username: String
    /// Registration secret retained for subsequent SAS request proofs.
    let secret: String
    /// Server-issued code submitted to confirm activation.
    let confirmationCode: String
    /// Tenant identifier associated with the activated account.
    let tenantId: String
    /// User object identifier within the tenant.
    let objectId: String
    /// Bundle identity returned by EEID; absent for legacy registrations.
    var bundleId: String?
    /// Optional initial routing metadata, retained when later EEID responses omit it.
    var replicationScope: String?
    /// Optional initial routing hint.
    var routingHint: String?
    /// Optional initial routing country code.
    var countryCode: String?
}
