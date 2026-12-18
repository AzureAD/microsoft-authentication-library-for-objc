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

internal struct MSALNativeAuthSASLegacyRequestFormat: MSALNativeAuthSASRequestFormat {
    let responses = MSALNativeAuthSASLegacyResponse()
    let appLockEnabled: Bool

    var activationRoute: any MSALNativeAuthMFASASRoute { MSALNativeAuthSASLegacyRoute.activation }
    var phoneAppRoute: any MSALNativeAuthMFASASRoute { MSALNativeAuthSASLegacyRoute.phoneApp }

    func activationBase(_ url: URL) throws -> URL {
        try activationRoute.url(url.absoluteString)
    }

    func activationHeaders(action: String) -> [String: String] { ["SOAPAction": action] }

    var phoneAppHeader: XML {
        XML(name: "header", children: [
            XML(name: "source", children: [
                XML(name: "component", attributes: ["type": "pfsvc", "role": "master"], children: [
                    XML(name: "host", attributes: ["ip": "", "hostname": "", "serverId": ""])
                ])
            ])
        ])
    }

    var requestAttributes: [String: String] { ["language": "en"] }

    func validationFields(guid: String, token: String, fields: [XML], accounts: XML) -> [XML] {
        fields + [accounts]
    }

    func packageName() -> String { Bundle.main.bundleIdentifier ?? "" }

    func startFields(device: XML, package: [XML], version: [XML]) -> [XML] {
        [device] + version + package
    }

    func rotationAccount(_ account: MSALNativeAuthMFAAccountRecord, proof: XML, registration: XML) -> [XML] {
        [registration, proof]
    }

    func completionFields(accounts: XML, device: [XML]) -> [XML] { device + [accounts] }

    func decisionFields(
        _ decision: MSALNativeAuthSASDecision, challenge: MSALNativeAuthSASAuthenticationResult, account: MSALNativeAuthMFAAccountRecord,
        endpoint: URL, evidence: MSALNativeAuthMFAAppLockEvidence, token: String
    ) throws -> [XML] {
        let used = try appLockUsage(evidence, challenge: challenge, approving: decision.approving)
        var fields = PhoneApp.decisionContext(guid: challenge.guid, token: token, counter: MSALNativeAuthSASDeviceMetadata.counter)
        switch decision {
        case .number:
            fields.append(XML(name: "pin", attributes: ["stored": "no"]))
            fields += decision.fields(authenticate: true)
        case .result:
            fields += decision.fields(authenticate: true)
            fields.append(XML(name: "newDeviceToken", attributes: ["notificationType": "apns"]))
        }
        return fields + PhoneApp.appLockFields(used: used)
    }

    private func appLockUsage(
        _ evidence: MSALNativeAuthMFAAppLockEvidence,
        challenge: MSALNativeAuthSASAuthenticationResult,
        approving: Bool
    ) throws -> Bool? {
        let used = try evidence.validatedUsage(for: challenge, approving: approving)
        guard appLockEnabled || (!challenge.requiresAppLock && !used) else {
            throw MSALNativeAuthMFAError.Reason.unsupportedPolicy
        }
        return appLockEnabled ? used : nil
    }
}
