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

internal protocol MSALNativeAuthSASCompleteTokenChangeBuilding where Self: MSALNativeAuthSASCompleteDeviceTokenChangeRequest {
    associatedtype CompletionResponse: MSALNativeAuthSASCompleteDeviceTokenChangeResponse
}

internal class MSALNativeAuthSASCompleteDeviceTokenChangeRequest: MSALNativeAuthSASPhoneAppRequest {
    required init(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64,
        applicationFields: [XML], endpoint: URL, route: any MSALNativeAuthMFASASRoute, makeSessionManager: SessionFactory
    ) throws {
        let proof = try MSALNativeAuthSASOath.getValidationCode(secret: account.secret, counter: counter)
        let fields = [
            XML(name: "azureObjectId", text: account.objectId),
            XML(name: "azureTenantId", text: account.tenantId),
            XML(name: "phoneAppDetailId", text: account.phoneAppDetailId),
            XML(name: "oathCode", text: proof)
        ]
        let accounts = XML(name: "accounts", children: [XML(name: "account", children: fields)])
        let device = [XML(name: "newDeviceToken", text: token)] + Self.versionFields
        try super.init(
            operation: .completeDeviceTokenChange, endpoint: endpoint, fields: device + [accounts] + applicationFields,
            headers: Self.routingHeaders(account), route: route, makeSessionManager: makeSessionManager
        )
    }
}
