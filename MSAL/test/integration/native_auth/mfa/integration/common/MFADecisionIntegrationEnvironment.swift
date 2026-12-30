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

struct MFADecisionIntegrationEnvironment: MFADecisionEnvironment {
    private enum ExpectedAction: String {
        static let header = "x-ms-mac-action"

        case authentication = "PhoneAppAuthentication"
        case pinValidation = "PhoneAppPinValidation"
        case authenticationResult = "PhoneAppAuthenticationResult"

        var requestTag: String {
            switch self {
            case .authentication: return "phoneAppAuthenticationRequest"
            case .pinValidation: return "phoneAppPinValidationRequest"
            case .authenticationResult: return "phoneAppAuthenticationResultRequest"
            }
        }
    }

    private let fixture: any MFAIntegrationFixture
    private let context: MFAIntegrationContext
    let manager: MSALNativeAuthMFAManager
    private let freshGuid = "22222222-3333-4444-5555-666666666666"
    private let incorrectNumber = "22"
    private let correctNumber = "11"

    init(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) throws {
        self.fixture = fixture
        let context = try fixture.makeContext(keychain: keychain)
        self.context = context
        manager = context.makeManager()
    }

    func startSignIn() async throws -> MFANumberMatchingSignIn {
        let guid = context.http.state.snapshot.requests.isEmpty ? fixture.guid : freshGuid
        context.http.state.withValue {
            $0.respondToRequest = { [fixture, correctNumber] request in
                let header = try XCTUnwrap(request.value(forHTTPHeaderField: ExpectedAction.header))
                switch try XCTUnwrap(ExpectedAction(rawValue: header)) {
                case .authentication:
                    return try fixture.challengeResponse(for: request, guid: guid)
                case .authenticationResult:
                    let acknowledgement = "<authenticationResultResult>1</authenticationResultResult>"
                    return try fixture.phoneAppResponse(for: request, operation: .authenticationResult, fields: acknowledgement)
                case .pinValidation:
                    let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
                    let validation = try xml.child("request").child(ExpectedAction.pinValidation.requestTag)
                    if try validation.value("selectedEntropyNumber") == correctNumber {
                        return try fixture.approvalResponse(for: request)
                    }
                    let rejected = "<validationResult>7</validationResult>"
                    return try fixture.phoneAppResponse(for: request, operation: .pinValidation, fields: rejected)
                }
            }
        }
        let push = MFATestPush(guid: guid, registrationId: fixture.account.phoneAppDetailId, payload: fixture.push(guid: guid))
        return MFANumberMatchingSignIn(push: push, displayedNumber: correctNumber, incorrectNumber: incorrectNumber)
    }

    func verifyChallenge(_ push: MFATestPush) throws {
        if push.guid == fixture.guid {
            assertRequests([.authentication])
        } else {
            assertRequests([.authentication, .pinValidation, .authentication])
        }
        _ = try lastOperation(expected: .authentication, guid: push.guid)
    }

    func verifyRejectedNumber() throws {
        assertRequests([.authentication, .pinValidation])
        try assertPinRequest(guid: fixture.guid, number: incorrectNumber)
    }

    func verifyFreshApproval() throws {
        assertRequests([.authentication, .pinValidation, .authentication, .pinValidation])
        try assertPinRequest(guid: freshGuid, number: correctNumber)
    }

    func verifyExplicitDenial() throws {
        assertRequests([.authentication, .authenticationResult])
        try assertDenialWithoutPin(guid: fixture.guid)
    }

    private func assertRequests(_ expected: [ExpectedAction], file: StaticString = #filePath, line: UInt = #line) {
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, expected.count, file: file, line: line)
        let actions = requests.map { $0.value(forHTTPHeaderField: ExpectedAction.header) }
        XCTAssertEqual(actions, expected.map { $0.rawValue }, file: file, line: line)
    }

    private func assertPinRequest(guid: String, number: String) throws {
        let validation = try lastOperation(expected: .pinValidation, guid: guid)
        XCTAssertEqual(try validation.value("authenticate"), fixture.expectedAuthenticate)
        XCTAssertEqual(try validation.value("selectedEntropyNumber"), number)
        XCTAssertNil(try validation.optionalValue("authenticationResult"))
    }

    private func assertDenialWithoutPin(guid: String) throws {
        let result = try lastOperation(expected: .authenticationResult, guid: guid)
        XCTAssertEqual(try result.value("authenticationResult"), "2")
        XCTAssertNil(try result.optionalValue("pin"))
        XCTAssertNil(try result.optionalValue("selectedEntropyNumber"))
        XCTAssertNil(try result.optionalValue("authenticate"))
    }

    private func lastOperation(expected: ExpectedAction, guid: String) throws -> MSALNativeAuthMFAXMLElement {
        let request = try XCTUnwrap(context.http.state.snapshot.requests.last)
        XCTAssertEqual(request.url, fixture.account.endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: ExpectedAction.header), expected.rawValue)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let envelope = try xml.child("request")
        XCTAssertEqual(envelope.children.count, 1)
        let operation = try envelope.child(expected.requestTag)
        let phoneAppContext = try operation.child("phoneAppContext")
        XCTAssertEqual(try phoneAppContext.value("guid"), guid)
        XCTAssertEqual(try phoneAppContext.value("deviceToken"), fixture.token)
        return operation
    }
}
