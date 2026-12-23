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

    static func validateDuringActivation(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws {
        let context = try fixture.makeContext(keychain: keychain, initialState: .init(accounts: [], activatedToken: fixture.token))
        let manager = context.makeManager()
        let account = fixture.account
        defer { context.http.state.withValue { $0.respondToRequest = nil } }
        context.http.state.withValue {
            $0.respondToRequest = { [storage = context.storage] request in
                XCTAssertEqual(storage.saveAttempts, 0)
                return try await fixture.enrollmentResponse(for: request, manager: manager, account: account)
            }
        }

        let result = try await manager.registerAuthMethod(
            registrationParameters: .init(activationCode: fixture.activationCode, activationURL: fixture.activationURL)
        )

        let requests = context.http.state.snapshot.requests
        let actions = requests.map {
            $0.value(forHTTPHeaderField: soapAction) ?? $0.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader)
        }
        let expectedActions: [String?] = [activate, validate, confirm]
        XCTAssertEqual(actions, expectedActions)
        guard requests.count == expectedActions.count else { return }
        try checkRequests(activation: requests[0], validation: requests[1], confirmation: requests[2], fixture: fixture)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        let state = try context.storage.load()
        XCTAssertEqual(context.storage.saveAttempts, 1)
        XCTAssertEqual(state.accounts.count, 1)
        let saved = try XCTUnwrap(state.accounts.first)
        XCTAssertEqual(saved.phoneAppDetailId, result.registrationId)
        XCTAssertEqual(saved.username, account.username)
        XCTAssertEqual(saved.secret, account.secret)
        XCTAssertEqual(saved.groupKey, account.groupKey)
        XCTAssertEqual(saved.activatedToken, fixture.token)
        XCTAssertEqual(saved.endpoint, account.endpoint)
    }

    private static func checkRequests(
        activation: URLRequest,
        validation: URLRequest,
        confirmation: URLRequest,
        fixture: any MFAIntegrationFixture
    ) throws {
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

    static func negativeActivationResult(
        _ fixture: any MFAIntegrationFixture,
        keychain: MFAIntegrationKeychain,
        expectedReason: MSALNativeAuthMFAError.Reason
    ) async throws {
        let context = try fixture.makeContext(keychain: keychain, initialState: .init(accounts: [], activatedToken: fixture.token))
        let manager = context.makeManager()
        context.http.state.withValue {
            $0.responseBody = Data("""
            <Envelope><Body><ActivateNewResponse><ActivateNewResult>false</ActivateNewResult>
            <error><Code>\(negativeResultCode)</Code></error></ActivateNewResponse></Body></Envelope>
            """.utf8)
        }

        do {
            _ = try await manager.registerAuthMethod(
                registrationParameters: .init(activationCode: fixture.activationCode, activationURL: fixture.activationURL)
            )
            XCTFail("A negative ActivateNew result must not complete enrollment")
        } catch let error as MSALNativeAuthMFAError {
            XCTAssertEqual(error.reason, expectedReason)
        }

        XCTAssertEqual(context.http.state.snapshot.requests.map { $0.value(forHTTPHeaderField: soapAction) }, [activate])
        XCTAssertEqual(context.storage.saveAttempts, 0)
        XCTAssertTrue(try context.storage.load().accounts.isEmpty)
    }
}
