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

internal struct MSALNativeAuthSASEEIDResponse: MSALNativeAuthSASResponseHandling {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private typealias Route = MSALNativeAuthSASEEIDRoute
    private static let noServiceError = "0"
    private static let maximumErrorDigits = 10

    let allowsDeviceBasedPush = true

    func activationResponse(_ result: Response, operation: MSALNativeAuthSASActivationOperation) throws -> Response {
        let response: Response
        do {
            response = try result.activationResponse(for: operation)
        } catch Failure.enrollmentRejected(let code) {
            // A negative SOAP result does not establish that staged enrollment was rolled back.
            throw Failure.serviceFailure(operation: operation.rawValue, code: code)
        }
        guard try response.xml.child("error").value("Code") == Self.noServiceError else {
            throw Failure.serviceFailure(operation: operation.rawValue, code: Response.rejectedCode)
        }
        return response
    }

    func validateStatus(_ status: XML, response: XML, operation: MSALNativeAuthSASPhoneAppOperation, requestId: String) throws {
        guard response.attributes[MSALNativeAuthSASPhoneAppRequest.requestIdKey] == requestId else { throw Failure.invalidResponse }
        let code = try status.value("error-id")
        guard code.count <= Self.maximumErrorDigits, UInt32(code) != nil else { throw Failure.invalidResponse }
        guard code == Self.noServiceError else { throw Failure.serviceFailure(operation: operation.rawValue, code: code) }
        guard response.children.count == 2 else { throw Failure.invalidResponse }
    }

    func activationResult(_ response: Response) throws -> MSALNativeAuthSASActivationResult {
        let parsed = try MSALNativeAuthSASActivationResult(xml: response.xml)
        try validateIdentity(tenantId: parsed.tenantId, objectId: parsed.objectId)
        return parsed
    }

    func validationResult(_ response: Response) throws -> MSALNativeAuthSASValidationResult {
        let results = response.xml.children.filter { $0.name == "accountValidationResults" }
        guard results.count <= 1, results.first?.children.isEmpty ?? true else { throw Failure.invalidResponse }
        let validation = try MSALNativeAuthSASValidationResult(xml: response.xml)
        guard !validation.dosPreventer.isEmpty else { throw Failure.invalidResponse }
        return validation
    }

    func validateAccountResults(_ results: [XML]) throws {
        guard results.count == 1, results.first?.name == "accountValidationResult" else { throw Failure.invalidResponse }
    }

    func pendingAuthentication(_ response: Response) throws -> MSALNativeAuthSASPendingAuthentication? {
        // A device lookup failure is not evidence of an empty inbox.
        try response.requireSuccess(field: "checkForAuthenticationResult", operation: "CheckForAuthentication")
        let xml = response.xml
        let username = try xml.value("username")
        guard !username.isEmpty else { throw Failure.invalidResponse }
        return try MSALNativeAuthSASPendingAuthentication(
            xml: xml, registrationId: response.registrationId(),
            endpoint: Route.notification(xml.value("padUrl")), username: username
        )
    }

    func fetchedChallenge(
        _ response: Response, guid: String, account: MSALNativeAuthMFAAccountRecord?
    ) throws -> MSALNativeAuthSASAuthenticationResult {
        let xml = response.xml
        let info = try xml.child("phoneAppInfo")
        let challenge = try MSALNativeAuthSASAuthenticationResult(
            xml: xml, info: info, expectedGuid: guid, replicationScope: info.optionalValue("replicationScope") ?? "",
            allowsDeviceBasedPush: allowsDeviceBasedPush
        )
        try validateIdentity(tenantId: challenge.tenantId, objectId: challenge.objectId)
        guard !challenge.registrationId.isEmpty, !challenge.dosPreventer.isEmpty else { throw Failure.invalidResponse }
        if let account, !challenge.matches(account) { throw Failure.unknownAccount }
        return challenge
    }

    private func validateIdentity(tenantId: String, objectId: String) throws {
        guard UUID(uuidString: tenantId) != nil, UUID(uuidString: objectId) != nil else {
            throw Failure.invalidResponse
        }
    }
}
