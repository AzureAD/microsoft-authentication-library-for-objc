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

struct MFAAppLockIntegrationEnvironment: MFAAppLockEnvironment {
    private static let expiration = 2_000_000_000
    private static let deadline = Date(timeIntervalSince1970: TimeInterval(expiration))
    private static let objectIdHash = "a83b6af711edf339cc1aef28ee798c11206babce931921301dd2bd0f9f721426"

    let manager: MSALNativeAuthMFAManager
    private let displayedNumbers = MSALNativeAuthMFAMockState<ArraySlice<String>>(["42", "67"])
    private let fixture: any MFAIntegrationFixture
    private let context: MFAIntegrationContext
    private let clock: MSALNativeAuthMFAMockState<Date>
    private let attempts = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAAuthSession]>([])
    var verificationAttempts: [MSALNativeAuthMFAAuthSession] { attempts.snapshot }

    init(fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) throws {
        let context = try fixture.makeContext(keychain: keychain)
        let clock = MSALNativeAuthMFAMockState(Self.deadline.addingTimeInterval(-1))
        self.fixture = fixture
        self.context = context
        self.clock = clock
        manager = context.makeManager(now: { clock.snapshot })
        context.http.state.withValue {
            $0.respondToRequest = { request in
                guard clock.snapshot < Self.deadline else {
                    XCTFail("An expired sign-in must not contact the server")
                    throw URLError(.badServerResponse)
                }
                return try fixture.approvalResponse(for: request)
            }
        }
    }

    func startSignIn(requiresAppLock: Bool) async throws -> (push: MFATestPush, displayedNumber: String) {
        typealias Key = MSALNativeAuthSASNotification.Key
        let displayedNumber = try XCTUnwrap(displayedNumbers.withValue { $0.popFirst() })
        let guid = UUID().uuidString
        let registrationId = fixture.account.phoneAppDetailId
        var payload = fixture.push(guid: guid)
        payload.merge([
            Key.registrationId: registrationId, Key.objectId: Self.objectIdHash, Key.tenant: fixture.account.tenantId,
            "expiration": String(Self.expiration), "mode": "standard", Key.counter: "7",
            "pinChangeRequired": "false", "userCanChangePin": "false", "pinRetries": "0",
            "fraudAllowed": "false", "fraudBlock": "false", "oathTokenEnabled": "false",
            MSALNativeAuthMFANotification.firstEntropyField: displayedNumber, "secondEntropyChallenge": "22", "thirdEntropyChallenge": "33",
            MSALNativeAuthMFANotification.appLockKey: String(requiresAppLock)
        ]) { _, value in value }
        return (MFATestPush(guid: guid, registrationId: registrationId, payload: payload), displayedNumber)
    }

    func appLock(_ outcome: MFAAppLockOutcome) -> MSALNativeAuthMFAAppLockConfiguration {
        MSALNativeAuthMFAAppLockConfiguration(verifier: Verifier(outcome: outcome, attempts: attempts))
    }

    func waitForExpiry() async throws {
        clock.withValue { $0 = Self.deadline.addingTimeInterval(1) }
    }

    func assertVerificationFailed(_ error: MSALNativeAuthMFAError) {
        XCTAssertEqual(error.reason, .appLockVerificationFailed)
    }

    func assertNoDecisions() {
        XCTAssertTrue(context.http.state.snapshot.requests.isEmpty)
    }

    func assertApprovals(_ signIns: [MFATestPush], appLockUsed: Bool) throws {
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, signIns.count)
        let operation = MSALNativeAuthSASPhoneAppOperation.pinValidation
        for (request, signIn) in zip(requests, signIns) {
            XCTAssertEqual(request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader), operation.rawValue)
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let pin = try xml.child("request").child(operation.xmlTags.request)
            XCTAssertEqual(try pin.child("phoneAppContext").value("guid"), signIn.guid)
            let expectedNumber = try XCTUnwrap(signIn.payload[MSALNativeAuthMFANotification.firstEntropyField])
            XCTAssertEqual(try pin.value("selectedEntropyNumber"), expectedNumber)
            XCTAssertEqual(try pin.value("authenticate"), fixture.expectedAuthenticate)
            XCTAssertEqual(try pin.value("isAppLockUsed"), appLockUsed ? "yes" : "no")
        }
    }

    private struct Verifier: MSALNativeAuthMFAAppLockVerifying {
        enum VerificationFailure: Error {
            case mismatch
        }

        let outcome: MFAAppLockOutcome
        let attempts: MSALNativeAuthMFAMockState<[MSALNativeAuthMFAAuthSession]>

        func verifyAppLock(for session: MSALNativeAuthMFAAuthSession) async throws {
            attempts.withValue { $0.append(session) }
            switch outcome {
            case .mismatch: throw VerificationFailure.mismatch
            case .cancelled: throw CancellationError()
            case .verified: return
            }
        }
    }
}
