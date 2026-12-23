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

import XCTest
@testable import MSAL

struct MFAEnrollmentIntegrationEnvironment: MFAEnrollmentEnvironment {
    let manager: MSALNativeAuthMFAManager
    private let context: MFAIntegrationContext
    private let fixture: any MFAIntegrationFixture

    init(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) throws {
        let context = try fixture.makeContext(keychain: keychain, initialState: .init(accounts: [], activatedToken: fixture.token))
        self.context = context
        self.fixture = fixture
        manager = context.makeManager()
        XCTAssertTrue(try context.storage.load().accounts.isEmpty)
    }

    var manualRegistration: MSALNativeAuthMFARegistrationParameters {
        .init(activationCode: fixture.activationCode, activationURL: fixture.activationURL)
    }

    static let negativeResultCode = "15"
    private static let soapAction = "SOAPAction"
    private static let activate = "http://www.phonefactor.com/PfPaWs/ActivateNew"
    private static let confirm = "http://www.phonefactor.com/PfPaWs/ConfirmActivation"
    private static let validate = "PhoneAppValidateDeviceToken"

    func receiveValidationPush(_ handler: @escaping @Sendable ([String: String]) async throws -> Void) {
        let account = fixture.account
        let payload = fixture.validationPush(for: account)
        // Keep ActivateNew open until validation completes, then return success for activation and confirmation.
        context.http.state.withValue {
            $0.respondToRequest = { [storage = context.storage, fixture] request in
                XCTAssertEqual(storage.saveAttempts, 0, "Enrollment must not be saved before confirmation succeeds")
                return try await fixture.enrollmentResponse(for: request, account: account) {
                    try await handler(payload)
                    XCTAssertEqual(storage.saveAttempts, 0, "Validation alone must not persist enrollment")
                }
            }
        }
    }

    func stopReceivingValidationPushes() {
        context.http.state.withValue { $0.respondToRequest = nil }
    }

    func verifyConfirmedEnrollment(
        _ result: MSALNativeAuthMFARegistrationResult,
        checkActivationParams: ((MSALNativeAuthMFAXMLElement) throws -> Void)? = nil
    ) throws {
        let account = fixture.account
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        let requests = context.http.state.snapshot.requests
        try Self.checkEnrollmentRequests(requests, fixture: fixture, checkActivationParams: checkActivationParams)

        XCTAssertEqual(context.storage.saveAttempts, 1)
        let state = try context.storage.load()
        XCTAssertEqual(state.accounts.count, 1)
        let saved = try XCTUnwrap(state.accounts.first)
        XCTAssertEqual(saved.phoneAppDetailId, result.registrationId)
        XCTAssertEqual(saved.username, account.username)
        XCTAssertEqual(saved.secret, account.secret)
        XCTAssertEqual(saved.groupKey, account.groupKey)
        XCTAssertEqual(saved.activatedToken, fixture.token)
        XCTAssertEqual(saved.endpoint, account.endpoint)
    }

    @MainActor
    func stopAfterNegativeActivation(expectedReason: MSALNativeAuthMFAError.Reason) async throws {
        // Given a device with a push token but no registrations in its isolated Keychain.
        XCTContext.runActivity(named: "1. Return HTTP 200 with ActivateNewResult=false and code 15. Do not send a validation push") { _ in
            Self.simulateNegativeActivation(context)
        }

        try await runMFAStep("2. Submit the manual code and URL and verify the client-specific failure", expecting: MSALNativeAuthMFAError.self) {
            _ = try await manager.registerAuthMethod(registrationParameters: manualRegistration)
        } verify: { error in
            XCTAssertEqual(error.reason, expectedReason)
        }

        XCTContext.runActivity(named: "3. Expect only the original ActivateNew request: no retry, validation or confirmation") { _ in
            Self.checkOnlyActivationRequested(context.http.state.snapshot.requests)
        }

        try XCTContext.runActivity(named: "4. Verify that the SDK never attempted a save and Keychain still has no registrations") { _ in
            XCTAssertEqual(context.storage.saveAttempts, 0)
            XCTAssertTrue(try context.storage.load().accounts.isEmpty)
        }
    }

    private static func simulateNegativeActivation(_ context: MFAIntegrationContext) {
        context.http.state.withValue {
            $0.responseBody = Data("""
            <Envelope><Body><ActivateNewResponse><ActivateNewResult>false</ActivateNewResult>
            <error><Code>\(negativeResultCode)</Code></error></ActivateNewResponse></Body></Envelope>
            """.utf8)
        }
    }

    private static func checkOnlyActivationRequested(_ requests: [URLRequest]) {
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: soapAction) }, [activate])
    }

    private static func checkEnrollmentRequests(
        _ requests: [URLRequest],
        fixture: any MFAIntegrationFixture,
        checkActivationParams: ((MSALNativeAuthMFAXMLElement) throws -> Void)?
    ) throws {
        let actions = requests.map {
            $0.value(forHTTPHeaderField: soapAction) ?? $0.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader)
        }
        let expectedActions: [String?] = [activate, validate, confirm]
        XCTAssertEqual(actions, expectedActions)
        guard requests.count == expectedActions.count else { return }
        let activation = requests[0]
        let validation = requests[1]
        let confirmation = requests[2]
        XCTAssertEqual(activation.url?.absoluteString, fixture.activationURL)
        let activationXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(activation.httpBody))
        let params = try activationXML.child("Body").child("ActivateNew").child("activationParams")
        XCTAssertEqual(try params.value("ActivationCode"), fixture.activationCode)
        XCTAssertEqual(try params.value("DeviceToken"), fixture.token)
        try checkActivationParams?(params)

        XCTAssertNil(validation.value(forHTTPHeaderField: soapAction))
        XCTAssertEqual(validation.url, fixture.account.endpoint)
        let validationXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(validation.httpBody))
        let operation = try validationXML.child("request").child("phoneAppValidateDeviceTokenRequest")
        let context = try operation.child("phoneAppContext")
        XCTAssertEqual(try context.value("guid"), fixture.guid)
        XCTAssertEqual(try context.value("deviceToken"), fixture.token)
        XCTAssertEqual(try operation.value("validationResult"), "yes")

        XCTAssertEqual(confirmation.url?.absoluteString, fixture.activationURL)
        let confirmationXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(confirmation.httpBody))
        let method = try confirmationXML.child("Body").child("ConfirmActivation")
        XCTAssertEqual(try method.value("confirmationCode"), fixture.confirmationCode)
    }
}
