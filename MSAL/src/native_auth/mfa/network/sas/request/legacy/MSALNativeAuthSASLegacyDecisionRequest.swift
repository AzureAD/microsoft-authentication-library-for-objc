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

internal final class MSALNativeAuthSASLegacyDecisionRequest: MSALNativeAuthSASDecisionRequest, MSALNativeAuthSASDecisionBuilding {
    init(
        decision: MSALNativeAuthSASDecision, guid: String, token: String, account: MSALNativeAuthMFAAccountRecord,
        appLockUsed: Bool?, endpoint: URL, makeSessionManager: SessionFactory
    ) throws {
        let fields = Self.decisionContext(guid: guid, token: token)
            + Self.decisionPayload(decision) + Self.appLockFields(used: appLockUsed)
        try super.init(
            decision: decision, fields: fields, account: account, endpoint: endpoint,
            route: MSALNativeAuthSASLegacyRoute.phoneApp, makeSessionManager: makeSessionManager
        )
    }

    private static func decisionPayload(_ decision: MSALNativeAuthSASDecision) -> [XML] {
        let fields = decision.fields(authenticate: true)
        switch decision {
        case .number:
            return [XML(name: "pin", attributes: ["stored": "no"])] + fields
        case .result:
            return fields + [XML(name: "newDeviceToken", attributes: ["notificationType": "apns"])]
        }
    }
}
