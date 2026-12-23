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

enum MFAAppLockScenario {
    private static let number = "42"
    private static let expiration = 2_000_000_000
    private static let deadline = Date(timeIntervalSince1970: TimeInterval(expiration))
    private static let objectIdHash = "a83b6af711edf339cc1aef28ee798c11206babce931921301dd2bd0f9f721426"

    private struct Verifier: MSALNativeAuthMFAAppLockVerifying {
        let verify: @Sendable (MSALNativeAuthMFAAuthSession) throws -> Void

        func verifyAppLock(for session: MSALNativeAuthMFAAuthSession) async throws {
            try verify(session)
        }
    }

    static func approveWithoutAppLock(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws {
        // Given a registered account in the isolated Keychain, the sign-in page shows 42.
        let context = try fixture.makeContext(keychain: keychain)
        let manager = context.makeManager(now: { deadline.addingTimeInterval(-1) })
        simulateServerAcceptingNumberApprovals(context, fixture: fixture)

        // 1. Open the notification. It should show number matching without App Lock or a server fetch.
        let payload = enhancedPush(fixture, guid: fixture.guid, requiresAppLock: false)
        let sessions = try await manager.handlePushNotification(payload: payload)
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertFalse(session.requiresAppLock)
        XCTAssertTrue(session.requiresNumberMatching)
        XCTAssertTrue(requests(in: context).isEmpty)

        // 2. Approve with the displayed number. Expect one approval reporting that App Lock was not used.
        let decision = try await manager.respond(authSession: session, action: .approve(number: number))
        XCTAssertEqual(decision, .approved)
        let approvals = requests(in: context)
        XCTAssertEqual(approvals.count, 1)
        try assertApproval(XCTUnwrap(approvals.first), fixture: fixture, guid: fixture.guid, appLockUsed: false)
    }

    static func retryAndVerifyNextChallenge(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws {
        // Given a registered account in the isolated Keychain, both sign-ins require App Lock and show 42.
        let context = try fixture.makeContext(keychain: keychain)
        let manager = context.makeManager(now: { deadline.addingTimeInterval(-1) })
        simulateServerAcceptingNumberApprovals(context, fixture: fixture)
        let attempts = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAAuthSession]>([])
        let verifier = mismatchThenCancelThenSucceed(recording: attempts)
        let config = MSALNativeAuthMFAAppLockConfiguration(verifier: verifier)
        let action = MSALNativeAuthMFAAction.approve(number: number)

        // 1. Open the first notification. Showing the prompt should not contact the server or start verification.
        let payload = enhancedPush(fixture, guid: fixture.guid, requiresAppLock: true)
        let sessions = try await manager.handlePushNotification(payload: payload)
        XCTAssertEqual(sessions.count, 1)
        let original = try XCTUnwrap(sessions.first)
        XCTAssertTrue(original.requiresAppLock)
        XCTAssertTrue(original.requiresNumberMatching)
        XCTAssertTrue(attempts.snapshot.isEmpty)
        XCTAssertTrue(requests(in: context).isEmpty)

        // 2. Tap Approve and fail biometric verification. Neither approval nor denial should leave the device.
        do {
            _ = try await manager.respond(authSession: original, action: action, appLock: config)
            XCTFail("A local mismatch must not approve the challenge")
        } catch let error as MSALNativeAuthMFAError {
            XCTAssertEqual(error.reason, .appLockVerificationFailed)
        }
        XCTAssertEqual(attempts.snapshot.count, 1)
        XCTAssertTrue(attempts.snapshot.first === original)
        XCTAssertTrue(requests(in: context).isEmpty)

        // 3. Tap Approve on the same prompt and cancel App Lock. The sign-in should still be pending.
        do {
            _ = try await manager.respond(authSession: original, action: action, appLock: config)
            XCTFail("App Lock cancellation must propagate")
        } catch is CancellationError {
            XCTAssertEqual(attempts.snapshot.count, 2)
        }
        XCTAssertTrue(attempts.snapshot.last === original)
        XCTAssertTrue(requests(in: context).isEmpty)

        // 4. Retry on the original prompt and pass App Lock. Only now should the server receive one verified approval.
        let retry = try await manager.respond(authSession: original, action: action, appLock: config)
        XCTAssertEqual(retry, .approved)
        XCTAssertEqual(attempts.snapshot.count, 3)
        XCTAssertTrue(attempts.snapshot.allSatisfy { $0 === original })
        let firstRequests = requests(in: context)
        XCTAssertEqual(firstRequests.count, 1)
        try assertApproval(XCTUnwrap(firstRequests.first), fixture: fixture, guid: fixture.guid, appLockUsed: true)

        // 5. Start another sign-in and open its notification. The first approval must not carry over.
        let nextGuid = "00000000-0000-0000-0000-000000000006"
        let nextPayload = enhancedPush(fixture, guid: nextGuid, requiresAppLock: true)
        let nextSessions = try await manager.handlePushNotification(payload: nextPayload)
        XCTAssertEqual(nextSessions.count, 1)
        let next = try XCTUnwrap(nextSessions.first)
        XCTAssertEqual(next.guid, nextGuid)
        XCTAssertTrue(next.requiresAppLock)
        XCTAssertTrue(next.requiresNumberMatching)
        XCTAssertEqual(attempts.snapshot.count, 3)
        XCTAssertEqual(requests(in: context).count, 1)

        // 6. Approve and pass App Lock again. Expect a second approval for the new sign-in and no other requests.
        let decision = try await manager.respond(authSession: next, action: action, appLock: config)
        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(attempts.snapshot.count, 4)
        XCTAssertTrue(attempts.snapshot.last === next)
        let approvals = requests(in: context)
        XCTAssertEqual(approvals.count, 2)
        try assertApproval(XCTUnwrap(approvals.last), fixture: fixture, guid: nextGuid, appLockUsed: true)
    }

    static func rejectExpiredApproval(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws {
        // Given a registered account in the isolated Keychain, the server sends a push just before its deadline.
        let context = try fixture.makeContext(keychain: keychain)
        let clock = MSALNativeAuthMFAMockState(deadline.addingTimeInterval(-1))
        let manager = context.makeManager(now: { clock.snapshot })
        rejectUnexpectedServerRequests(context)
        let verifier = Verifier { _ in XCTFail("Expired approvals must not prompt for App Lock") }

        // 1. Open the notification while it is valid. Expect the protected number prompt without a server fetch.
        let payload = enhancedPush(fixture, guid: fixture.guid, requiresAppLock: true)
        let sessions = try await manager.handlePushNotification(payload: payload)
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertTrue(session.requiresAppLock)
        XCTAssertTrue(session.requiresNumberMatching)
        XCTAssertTrue(requests(in: context).isEmpty)

        // 2. Leave the prompt open until after the expiration supplied in the notification.
        clock.withValue { $0 = deadline.addingTimeInterval(1) }

        // 3. Tap Approve. Expect an invalid challenge locally, with no App Lock prompt or server decision.
        do {
            _ = try await manager.respond(authSession: session, action: .approve(number: number), appLock: .init(verifier: verifier))
            XCTFail("An expired challenge must not be approved")
        } catch let error as MSALNativeAuthMFAError {
            XCTAssertTrue(error.isInvalidChallenge)
        }
        XCTAssertTrue(requests(in: context).isEmpty)
    }

    private static func simulateServerAcceptingNumberApprovals(_ context: MFAIntegrationContext, fixture: any MFAIntegrationFixture) {
        context.http.state.withValue {
            $0.respondToRequest = { request in try fixture.approvalResponse(for: request) }
        }
    }

    private static func rejectUnexpectedServerRequests(_ context: MFAIntegrationContext) {
        context.http.state.withValue {
            $0.respondToRequest = { _ in
                XCTFail("An expired sign-in must not contact the server")
                throw URLError(.badServerResponse)
            }
        }
    }

    private static func requests(in context: MFAIntegrationContext) -> [URLRequest] {
        context.http.state.snapshot.requests
    }

    private static func mismatchThenCancelThenSucceed(recording attempts: MSALNativeAuthMFAMockState<[MSALNativeAuthMFAAuthSession]>) -> Verifier {
        enum VerificationFailure: Error {
            case mismatch
        }
        return Verifier { session in
            let attempt = attempts.withValue {
                $0.append(session)
                return $0.count
            }
            switch attempt {
            case 1: throw VerificationFailure.mismatch
            case 2: throw CancellationError()
            default: return
            }
        }
    }

    private static func enhancedPush(_ fixture: any MFAIntegrationFixture, guid: String, requiresAppLock: Bool) -> [String: String] {
        typealias Key = MSALNativeAuthSASNotification.Key
        var payload = fixture.push(guid: guid)
        payload.merge([
            Key.registrationId: fixture.account.phoneAppDetailId, Key.objectId: objectIdHash, Key.tenant: fixture.account.tenantId,
            "expiration": String(expiration), "mode": "standard", Key.counter: "7",
            "pinChangeRequired": "false", "userCanChangePin": "false", "pinRetries": "0",
            "fraudAllowed": "false", "fraudBlock": "false", "oathTokenEnabled": "false",
            "firstEntropyChallenge": number, "secondEntropyChallenge": "22", "thirdEntropyChallenge": "33",
            MSALNativeAuthMFANotification.appLockKey: String(requiresAppLock)
        ]) { _, value in value }
        return payload
    }

    private static func assertApproval(_ request: URLRequest, fixture: any MFAIntegrationFixture, guid: String, appLockUsed: Bool) throws {
        let operation = MSALNativeAuthSASPhoneAppOperation.pinValidation
        XCTAssertEqual(request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader), operation.rawValue)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let pin = try xml.child("request").child(operation.xmlTags.request)
        XCTAssertEqual(try pin.child("phoneAppContext").value("guid"), guid)
        XCTAssertEqual(try pin.value("selectedEntropyNumber"), number)
        XCTAssertEqual(try pin.value("authenticate"), fixture.expectedAuthenticate)
        XCTAssertEqual(try pin.value("isAppLockUsed"), appLockUsed ? "yes" : "no")
    }
}
