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

internal struct MSALNativeAuthSASEEIDRequestFormat: MSALNativeAuthSASRequestFormat {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private typealias Route = MSALNativeAuthSASEEIDRoute
    let responses = MSALNativeAuthSASEEIDResponse()
    let clientId: UUID
    private static let maximumRoutingBytes = 4096
    var activationRoute: any MSALNativeAuthMFASASRoute { Route.activation }
    var phoneAppRoute: any MSALNativeAuthMFASASRoute { Route.phoneApp }

    func activationBinding(token: String) throws -> [XML] {
        _ = try MSALNativeAuthMFADeviceToken.environment(of: token)
        return [XML(name: "BundleId", text: try packageName())]
    }

    var phoneAppHeader: XML { XML(name: "header") }
    var requestAttributes: [String: String] { ["language": "en_us", "synthetic": "0"] }

    func routingHeaders(_ headers: [String: String]) throws -> [String: String] {
        let headers = headers.filter { !$0.value.isEmpty }
        guard headers.values.allSatisfy({ $0.utf8.count <= Self.maximumRoutingBytes && $0.utf8.allSatisfy { (33...126).contains($0) } }) else {
            throw Failure.invalidResponse
        }
        return headers
    }

    func validationFields(guid: String, token: String, fields: [XML], accounts: XML) throws -> [XML] {
        guard UUID(uuidString: guid) != nil else { throw Failure.unexpectedNotification }
        _ = try MSALNativeAuthMFADeviceToken.environment(of: token)
        return [accounts] + fields
    }

    func validateDiscovery(_ account: MSALNativeAuthMFAAccountRecord) throws {
        guard !account.dosPreventer.isEmpty else { throw Failure.invalidResponse }
    }

    private var customerAppId: XML {
        XML(name: "customerAppId", text: clientId.uuidString.lowercased())
    }

    func packageName() throws -> String {
        guard let identifier = Bundle.main.bundleIdentifier,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidActivationInput }
        return identifier
    }

    func startFields(device: XML, package: [XML], version: [XML]) -> [XML] {
        [customerAppId, device] + package + version
    }

    func validateRotation(account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment?) throws {
        let replacement = try MSALNativeAuthMFADeviceToken.environment(of: token)
        guard environment == nil || environment == replacement,
              try MSALNativeAuthMFADeviceToken.environment(of: account.activatedToken) == replacement else {
            throw Failure.invalidDeviceToken
        }
    }

    func rotationAccount(_ account: MSALNativeAuthMFAAccountRecord, proof: XML, registration: XML) -> [XML] {
        [XML(name: "groupKey", text: account.groupKey), proof, registration, XML(name: "username", text: account.username)]
    }

    func completionFields(accounts: XML, device: [XML]) -> [XML] { [accounts] + device + [customerAppId] }

    func decisionFields(
        _ decision: MSALNativeAuthSASDecision, challenge: MSALNativeAuthSASAuthenticationResult, account: MSALNativeAuthMFAAccountRecord,
        endpoint: URL, evidence: MSALNativeAuthMFAAppLockEvidence, token: String
    ) throws -> [XML] {
        switch decision {
        case .number(let number):
            guard MSALNativeAuthMFANotification.isEntropyNumber(number) else { throw Failure.invalidNumber }
        case .result(let approved):
            guard !approved else { throw Failure.unsupportedPolicy }
        }
        let used = try evidence.validatedUsage(for: challenge, approving: decision.approving)
        guard challenge.policySupported, challenge.requiresNumberMatching, challenge.registrationId == account.phoneAppDetailId,
              challenge.tenantId == account.tenantId, challenge.objectId == account.objectId, let data = challenge.serverContext,
              let context = try? JSONDecoder().decode(MSALNativeAuthSASEEIDResponse.ChallengeContext.self, from: data),
              context.endpoint == endpoint, !context.sessionId.isEmpty, UInt64(context.counter) != nil else { throw Failure.invalidSession }
        return PhoneApp.decisionContext(guid: challenge.guid, token: token, counter: context.counter)
            + PhoneApp.appLockFields(used: used) + decision.fields(authenticate: false)
    }
}
