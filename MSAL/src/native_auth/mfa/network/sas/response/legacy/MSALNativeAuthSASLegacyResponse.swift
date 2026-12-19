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

private typealias Failure = MSALNativeAuthMFAError.Reason

internal struct MSALNativeAuthSASLegacyResponse: MSALNativeAuthSASResponseHandling {
    func fetchedChallenge(
        _ response: Response, guid: String, account _: MSALNativeAuthMFAAccountRecord?
    ) throws -> MSALNativeAuthSASAuthenticationResult {
        let info = try response.xml.child("phoneAppInfo")
        let challenge = try MSALNativeAuthSASAuthenticationResult(
            xml: response.xml, info: info, expectedGuid: guid, replicationScope: info.value("replicationScope"),
            allowsDeviceBasedPush: allowsDeviceBasedPush
        )
        if try info.optionalValue("username") == "",
           try challenge.registrationId.isEmpty || info.optionalValue("groupKey") == "" {
            throw Failure.expiredAuthenticationChallenge
        }
        return challenge
    }

    func pendingAuthentication(_ response: Response) throws -> MSALNativeAuthSASPendingAuthentication? {
        let dosPreventerRejected = "100"
        let noPendingAuthentication = "101"
        let code = try response.resultCode(field: "checkForAuthenticationResult")
        switch code {
        case dosPreventerRejected:
            MSALNativeAuthLogger.log(level: .error, context: nil, format: "Pending MFA discovery rejected the DOS preventer.")
            return nil
        case noPendingAuthentication:
            return nil
        case MSALNativeAuthSASResultCode.success:
            break
        default:
            throw Failure.serviceFailure(operation: "CheckForAuthentication", code: code)
        }

        let xml = response.xml
        let host = try xml.value("padUrl")
        guard !host.isEmpty else { return nil }
        return try MSALNativeAuthSASPendingAuthentication(
            xml: xml, registrationId: response.registrationId(),
            endpoint: MSALNativeAuthSASLegacyEndpointValidator.notification(host),
            username: xml.value("username")
        )
    }
}
