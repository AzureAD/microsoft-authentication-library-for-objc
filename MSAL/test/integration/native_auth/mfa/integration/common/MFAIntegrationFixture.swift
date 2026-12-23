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
// furnished to do so, subject to the following conditions:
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

import XCTest
@testable import MSAL

extension MSALNativeAuthSASPhoneAppOperation {
    var fixtureResponseTag: String {
        // Keep challenge and decision responses independent of the SDK parser's expected tags.
        switch rawValue {
        case Self.authentication.rawValue: return "phoneAppAuthenticationResponse"
        case Self.pinValidation.rawValue: return "phoneAppPinValidationResponse"
        case Self.authenticationResult.rawValue: return "phoneAppAuthenticationResultResponse"
        default: return xmlTags.response
        }
    }
}

protocol MFAIntegrationFixture: Sendable {
    var account: MSALNativeAuthMFAAccountRecord { get }
    var activationURL: String { get }
    var expectedAuthenticate: String { get }

    func makeClient(http: MSALNativeAuthMFAURLSessionMock) -> any MSALNativeAuthSASClient
    func phoneAppResponse(for request: URLRequest, operation: MSALNativeAuthSASPhoneAppOperation, fields: String) throws -> Data
    func challengeResponse(for request: URLRequest, guid: String) throws -> Data
    func validationResponse(for request: URLRequest, account: MSALNativeAuthMFAAccountRecord) throws -> Data
}

extension MFAIntegrationFixture {
    var guid: String { "11111111-2222-3333-4444-555555555555" }
    var token: String { account.activatedToken }
    var activationCode: String { "test-activation" }
    var confirmationCode: String { "test-confirmation" }

    static func makeAccount(endpoint: String, registrationId: String, groupKey: String) throws -> MSALNativeAuthMFAAccountRecord {
        MSALNativeAuthMFAAccountRecord(
            phoneAppDetailId: registrationId, name: "Test account", username: "user@example.test",
            secret: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", groupKey: groupKey,
            tenantId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", objectId: "11111111-aaaa-bbbb-cccc-222222222222",
            endpoint: try XCTUnwrap(URL(string: endpoint)), replicationScope: "", routingHint: "", countryCode: "",
            activatedToken: "apns2-00", dosPreventer: "test-dos"
        )
    }

    func makeContext(keychain: MFAIntegrationKeychain, initialState: MSALNativeAuthMFAStoredState? = nil) throws -> MFAIntegrationContext {
        let state = initialState ?? MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token)
        return try MFAIntegrationContext(fixture: self, keychain: keychain, initialState: state)
    }

    func push(guid: String) -> [String: String] {
        ["type": "auth", "guid": guid, "url": account.endpoint.absoluteString]
    }

    func approvalResponse(for request: URLRequest) throws -> Data {
        let approved = "<validationResult>6</validationResult>"
        return try phoneAppResponse(for: request, operation: .pinValidation, fields: approved)
    }

    func validationPush(for account: MSALNativeAuthMFAAccountRecord) -> [String: String] {
        [
            "type": "validate", "guid": guid, "url": account.endpoint.absoluteString,
            "validationScenario": "QrRegistration", "tenantId": account.tenantId, "userObjectId": account.objectId
        ]
    }

    func enrollmentResponse(
        for request: URLRequest,
        account: MSALNativeAuthMFAAccountRecord,
        deliverValidationPush: @Sendable () async throws -> Void
    ) async throws -> Data {
        if request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader)
            == MSALNativeAuthSASPhoneAppOperation.validateDeviceToken.rawValue {
            return try validationResponse(for: request, account: account)
        }

        let envelope = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let method = try XCTUnwrap(envelope.child("Body").children.first)
        let operation = try XCTUnwrap(MSALNativeAuthSASActivationOperation(rawValue: method.name))
        let fields: String
        switch operation {
        case .activateNew:
            // Deliver validation while the activation HTTP request is still in flight.
            try await deliverValidationPush()
            fields = """
            <activationInfo><Username>\(account.username)</Username><TenantId>\(account.tenantId)</TenantId>
            <AzureObjectId>\(account.objectId)</AzureObjectId><OathTokenSecretKey>\(account.secret)</OathTokenSecretKey>
            <ConfirmationCode>\(confirmationCode)</ConfirmationCode></activationInfo>
            """
        case .confirmActivation:
            fields = "<phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId>"
        }
        return Data("""
        <Envelope><Body><\(method.name)Response><\(method.name)Result>true</\(method.name)Result>
        \(fields)<error><Code>\(MSALNativeAuthSASResultCode.noServiceError)</Code></error></\(method.name)Response></Body></Envelope>
        """.utf8)
    }
}
