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

internal enum MSALNativeAuthSASDecision {
    case number(String)
    case result(approved: Bool)

    var operation: MSALNativeAuthSASPhoneAppOperation {
        switch self {
        case .number: return .pinValidation
        case .result: return .authenticationResult
        }
    }

    var approving: Bool {
        switch self {
        case .number: return true
        case .result(let approved): return approved
        }
    }

    func fields(authenticate: Bool) -> [MSALNativeAuthMFAXMLElement] {
        typealias XML = MSALNativeAuthMFAXMLElement
        switch self {
        case .number(let number):
            return [XML(name: "authenticate", text: authenticate ? "yes" : "no"), XML(name: "selectedEntropyNumber", text: number)]
        case .result(let approved):
            return [XML(name: "authenticationResult", text: approved ? "1" : "2")]
        }
    }
}

internal protocol MSALNativeAuthSASRequestFormat: Sendable {
    associatedtype Responses: MSALNativeAuthSASResponseHandling
    var responses: Responses { get }
    var appLockEnabled: Bool { get }
    typealias XML = MSALNativeAuthMFAXMLElement
    typealias PhoneApp = MSALNativeAuthSASPhoneAppRequest
    var activationRoute: any MSALNativeAuthMFASASRoute { get }
    var phoneAppRoute: any MSALNativeAuthMFASASRoute { get }
    func activationBase(_ url: URL) throws -> URL
    func activationHeaders(action: String) -> [String: String]
    func activationBinding(token: String) throws -> [XML]
    var rotationBinding: [XML] { get }
    func routingHeaders(_ headers: [String: String]) throws -> [String: String]
    func validateDevice(guid: String, token: String) throws
    func validateDiscovery(_ account: MSALNativeAuthMFAAccountRecord) throws
    func packageName() throws -> String
    func validateRotation(account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment?) throws
    func decisionPayload(_ decision: MSALNativeAuthSASDecision) -> [XML]
}

internal extension MSALNativeAuthSASRequestFormat {
    func decisionFields(
        _ decision: MSALNativeAuthSASDecision, challenge: MSALNativeAuthSASAuthenticationResult, account: MSALNativeAuthMFAAccountRecord,
        evidence: MSALNativeAuthMFAAppLockEvidence, token: String
    ) throws -> [XML] {
        typealias Failure = MSALNativeAuthMFAError.Reason
        guard challenge.matches(account) else { throw Failure.invalidSession }
        guard challenge.policySupported else { throw Failure.unsupportedPolicy }
        switch decision {
        case .number(let number):
            guard challenge.requiresNumberMatching else { throw Failure.unsupportedPolicy }
            guard MSALNativeAuthMFANotification.isEntropyNumber(number) else { throw Failure.invalidNumber }
        case .result(let approved):
            guard !approved || !challenge.requiresNumberMatching else { throw Failure.unsupportedPolicy }
        }
        let used = try evidence.validatedUsage(for: challenge, approving: decision.approving)
        guard appLockEnabled || (!challenge.requiresAppLock && !used) else {
            throw Failure.unsupportedPolicy
        }
        return PhoneApp.decisionContext(guid: challenge.guid, token: token)
            + decisionPayload(decision) + PhoneApp.appLockFields(used: appLockEnabled ? used : nil)
    }

    func activationBase(_ url: URL) throws -> URL { url }
    func activationHeaders(action: String) -> [String: String] { [:] }
    func activationBinding(token: String) throws -> [XML] { [] }
    var rotationBinding: [XML] { [] }
    func validateDevice(guid: String, token: String) throws {}
    func routingHeaders(_ headers: [String: String]) throws -> [String: String] { headers }
    func validateDiscovery(_ account: MSALNativeAuthMFAAccountRecord) throws {}
    func validateRotation(account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment?) throws {}
}
