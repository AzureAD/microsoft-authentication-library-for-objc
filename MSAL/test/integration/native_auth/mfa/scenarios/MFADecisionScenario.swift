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
@_spi(MFA) @testable import MSAL

struct MFADecisionScenario {
    private let fixture: any MFAIntegrationFixture
    private let context: MFAIntegrationContext
    private let manager: MSALNativeAuthMFAManager

    init(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) throws {
        self.fixture = fixture
        let context = try fixture.makeContext(keychain: keychain)
        self.context = context
        manager = context.makeManager()
    }

    func rejectThenApproveFreshChallenge() async throws {
        let freshGuid = "22222222-3333-4444-5555-666666666666"
        let incorrectNumber = "22"
        let correctNumber = "11"
        let first = try await fetchMatchingSession(guid: fixture.guid)
        context.http.state.withValue {
            $0.respondToRequest = { [fixture] request in
                let rejected = "<validationResult>7</validationResult>"
                return try fixture.phoneAppResponse(for: request, operation: .pinValidation, fields: rejected)
            }
        }

        let denial = try await manager.respond(authSession: first, action: .approve(number: incorrectNumber))

        XCTAssertEqual(denial, .denied)
        let firstStillActive = await manager.isActiveSession(first)
        XCTAssertFalse(firstStillActive)
        XCTAssertEqual(context.http.state.snapshot.requests.count, 2)
        try assertPinRequest(guid: fixture.guid, number: incorrectNumber)

        let second = try await fetchMatchingSession(guid: freshGuid)
        context.http.state.withValue {
            $0.respondToRequest = { [fixture] request in
                try fixture.approvalResponse(for: request)
            }
        }

        let approval = try await manager.respond(authSession: second, action: .approve(number: correctNumber))

        XCTAssertEqual(approval, .approved)
        XCTAssertEqual(context.http.state.snapshot.requests.count, 4)
        try assertPinRequest(guid: freshGuid, number: correctNumber)
    }

    func denyWithoutPin() async throws {
        let session = try await fetchMatchingSession(guid: fixture.guid)
        context.http.state.withValue {
            $0.respondToRequest = { [fixture] request in
                let acknowledgement = "<authenticationResultResult>1</authenticationResultResult>"
                return try fixture.phoneAppResponse(for: request, operation: .authenticationResult, fields: acknowledgement)
            }
        }

        let decision = try await manager.respond(authSession: session, action: .deny)

        XCTAssertEqual(decision, .denied)
        XCTAssertEqual(context.http.state.snapshot.requests.count, 2)
        let result = try lastOperation(expected: .authenticationResult, guid: fixture.guid)
        XCTAssertEqual(try result.value("authenticationResult"), "2")
        XCTAssertNil(try result.optionalValue("pin"))
        XCTAssertNil(try result.optionalValue("selectedEntropyNumber"))
        XCTAssertNil(try result.optionalValue("authenticate"))
    }

    private func fetchMatchingSession(guid: String) async throws -> MSALNativeAuthMFAAuthSession {
        context.http.state.withValue {
            $0.respondToRequest = { [fixture] request in
                try fixture.challengeResponse(for: request, guid: guid)
            }
        }

        let sessions = try await manager.handlePushNotification(payload: fixture.push(guid: guid))

        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.guid, guid)
        XCTAssertEqual(session.registrationId, fixture.account.phoneAppDetailId)
        XCTAssertTrue(session.requiresNumberMatching)
        _ = try lastOperation(expected: .authentication, guid: guid)
        return session
    }

    private func assertPinRequest(guid: String, number: String) throws {
        let validation = try lastOperation(expected: .pinValidation, guid: guid)
        XCTAssertEqual(try validation.value("authenticate"), fixture.expectedAuthenticate)
        XCTAssertEqual(try validation.value("selectedEntropyNumber"), number)
        XCTAssertNil(try validation.optionalValue("authenticationResult"))
    }

    private func lastOperation(expected: MSALNativeAuthSASPhoneAppOperation, guid: String) throws -> MSALNativeAuthMFAXMLElement {
        let request = try XCTUnwrap(context.http.state.snapshot.requests.last)
        XCTAssertEqual(request.url, fixture.account.endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader), expected.rawValue)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let envelope = try xml.child("request")
        XCTAssertEqual(envelope.children.count, 1)
        let operation = try envelope.child(expected.xmlTags.request)
        let phoneAppContext = try operation.child("phoneAppContext")
        XCTAssertEqual(try phoneAppContext.value("guid"), guid)
        XCTAssertEqual(try phoneAppContext.value("deviceToken"), fixture.token)
        return operation
    }
}
