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

enum MFAEnrollmentScenario {
    static let negativeResultCode = "15"
    private static let soapAction = "SOAPAction"
    private static let activate = "http://www.phonefactor.com/PfPaWs/ActivateNew"
    private static let confirm = "http://www.phonefactor.com/PfPaWs/ConfirmActivation"
    private static let validate = "PhoneAppValidateDeviceToken"

    static func confirmAfterInFlightValidation(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws {
        // Given a device with a push token but no registrations in its isolated Keychain.
        let context = try fixture.makeContext(keychain: keychain, initialState: .init(accounts: [], activatedToken: fixture.token))
        let manager = context.makeManager()
        let account = fixture.account
        XCTAssertTrue(try context.storage.load().accounts.isEmpty)

        // 1. Set the server to send a validation push while ActivateNew is open. Complete validation
        //    before returning activation success, then accept ConfirmActivation (both true, code 0).
        simulateValidationBeforeActivationReturns(context, fixture: fixture) { [storage = context.storage] in
            let sessions = try await manager.handlePushNotification(payload: fixture.validationPush(for: account))
            XCTAssertTrue(sessions.isEmpty)
            XCTAssertEqual(storage.saveAttempts, 0, "Validation alone must not persist enrollment")
        }
        defer { context.http.state.withValue { $0.respondToRequest = nil } }

        // 2. Enter the activation code and URL manually. Expect the registration ID from confirmation.
        let result = try await manager.registerAuthMethod(
            registrationParameters: .init(activationCode: fixture.activationCode, activationURL: fixture.activationURL)
        )
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)

        // 3. Expect exactly three requests: activate, validate the push token, then confirm.
        try checkEnrollmentRequests(context.http.state.snapshot.requests, fixture: fixture)

        // 4. Read the registration back from Keychain. Only confirmation may trigger a save.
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

    static func stopAfterNegativeActivation(
        _ fixture: any MFAIntegrationFixture,
        keychain: MFAIntegrationKeychain,
        expectedReason: MSALNativeAuthMFAError.Reason
    ) async throws {
        // Given a device with a push token but no registrations in its isolated Keychain.
        let context = try fixture.makeContext(keychain: keychain, initialState: .init(accounts: [], activatedToken: fixture.token))
        let manager = context.makeManager()
        XCTAssertTrue(try context.storage.load().accounts.isEmpty)

        // 1. Return HTTP 200 with ActivateNewResult=false and code 15. Do not send a validation push.
        simulateNegativeActivation(context)

        // 2. Submit the manual code and URL. Entra rejects the code; the synthetic EEID response
        //    only establishes a service failure, not an incorrect code or a server rollback.
        do {
            _ = try await manager.registerAuthMethod(
                registrationParameters: .init(activationCode: fixture.activationCode, activationURL: fixture.activationURL)
            )
            XCTFail("A negative ActivateNew result must not complete enrollment")
        } catch let error as MSALNativeAuthMFAError {
            XCTAssertEqual(error.reason, expectedReason)
        }

        // 3. Expect only the original ActivateNew request: no retry, validation or confirmation.
        checkOnlyActivationRequested(context.http.state.snapshot.requests)

        // 4. Verify that the SDK never attempted a save and Keychain still has no registrations.
        XCTAssertEqual(context.storage.saveAttempts, 0)
        XCTAssertTrue(try context.storage.load().accounts.isEmpty)
    }

    private static func simulateValidationBeforeActivationReturns(
        _ context: MFAIntegrationContext,
        fixture: any MFAIntegrationFixture,
        deliverValidationPush: @escaping @Sendable () async throws -> Void
    ) {
        context.http.state.withValue {
            $0.respondToRequest = { [storage = context.storage] request in
                XCTAssertEqual(storage.saveAttempts, 0, "Enrollment must not be saved before confirmation succeeds")
                return try await fixture.enrollmentResponse(for: request, account: fixture.account, deliverValidationPush: deliverValidationPush)
            }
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

    private static func checkEnrollmentRequests(_ requests: [URLRequest], fixture: any MFAIntegrationFixture) throws {
        let actions = requests.map {
            $0.value(forHTTPHeaderField: soapAction) ?? $0.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader)
        }
        let expectedActions: [String?] = [activate, validate, confirm]
        XCTAssertEqual(actions, expectedActions)
        guard requests.count == expectedActions.count else { return }
        let activation = requests[0]
        let validation = requests[1]
        let confirmation = requests[2]
        let activationXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(activation.httpBody))
        let params = try activationXML.child("Body").child("ActivateNew").child("activationParams")
        XCTAssertEqual(try params.value("ActivationCode"), fixture.activationCode)
        XCTAssertEqual(try params.value("DeviceToken"), fixture.token)

        XCTAssertNil(validation.value(forHTTPHeaderField: soapAction))
        XCTAssertEqual(validation.url, fixture.account.endpoint)
        let validationXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(validation.httpBody))
        let operation = try validationXML.child("request").child("phoneAppValidateDeviceTokenRequest")
        let context = try operation.child("phoneAppContext")
        XCTAssertEqual(try context.value("guid"), fixture.guid)
        XCTAssertEqual(try context.value("deviceToken"), fixture.token)
        XCTAssertEqual(try operation.value("validationResult"), "yes")

        let confirmationXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(confirmation.httpBody))
        let method = try confirmationXML.child("Body").child("ConfirmActivation")
        XCTAssertEqual(try method.value("confirmationCode"), fixture.confirmationCode)
    }
}
