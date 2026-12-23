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
        let context = try approvalContext(fixture, keychain: keychain)
        let manager = context.makeManager(now: { deadline.addingTimeInterval(-1) })
        let payload = enhancedPush(fixture, guid: fixture.guid, requiresAppLock: false)
        let sessions = try await manager.handlePushNotification(payload: payload)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertFalse(session.requiresAppLock)
        XCTAssertTrue(session.requiresNumberMatching)

        let decision = try await manager.respond(authSession: session, action: .approve(number: number))

        XCTAssertEqual(decision, .approved)
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, 1)
        try assertApproval(XCTUnwrap(requests.first), fixture: fixture, guid: fixture.guid, appLockUsed: false)
    }

    static func retryAndVerifyNextChallenge(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws {
        enum VerificationFailure: Error {
            case mismatch
        }
        let context = try approvalContext(fixture, keychain: keychain)
        let manager = context.makeManager(now: { deadline.addingTimeInterval(-1) })
        let attempts = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAAuthSession]>([])
        let verifier = Verifier { session in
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
        let config = MSALNativeAuthMFAAppLockConfiguration(verifier: verifier)
        let action = MSALNativeAuthMFAAction.approve(number: number)
        let payload = enhancedPush(fixture, guid: fixture.guid, requiresAppLock: true)
        let sessions = try await manager.handlePushNotification(payload: payload)
        let original = try XCTUnwrap(sessions.first)
        XCTAssertTrue(original.requiresAppLock)
        XCTAssertTrue(original.requiresNumberMatching)

        do {
            _ = try await manager.respond(authSession: original, action: action, appLock: config)
            XCTFail("A local mismatch must not approve the challenge")
        } catch let error as MSALNativeAuthMFAError {
            XCTAssertEqual(error.reason, .appLockVerificationFailed)
        }
        XCTAssertTrue(context.http.state.snapshot.requests.isEmpty)

        do {
            _ = try await manager.respond(authSession: original, action: action, appLock: config)
            XCTFail("App Lock cancellation must propagate")
        } catch is CancellationError {
            XCTAssertEqual(attempts.snapshot.count, 2)
        }
        XCTAssertTrue(context.http.state.snapshot.requests.isEmpty)

        let retry = try await manager.respond(authSession: original, action: action, appLock: config)
        XCTAssertEqual(retry, .approved)
        XCTAssertEqual(attempts.snapshot.count, 3)
        XCTAssertTrue(attempts.snapshot.allSatisfy { $0 === original })
        XCTAssertEqual(context.http.state.snapshot.requests.count, 1)

        let nextGuid = "00000000-0000-0000-0000-000000000006"
        let nextPayload = enhancedPush(fixture, guid: nextGuid, requiresAppLock: true)
        let nextSessions = try await manager.handlePushNotification(payload: nextPayload)
        let next = try XCTUnwrap(nextSessions.first)
        let decision = try await manager.respond(authSession: next, action: action, appLock: config)

        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(attempts.snapshot.count, 4)
        XCTAssertTrue(attempts.snapshot.last === next)
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, 2)
        for (request, guid) in zip(requests, [fixture.guid, nextGuid]) {
            try assertApproval(request, fixture: fixture, guid: guid, appLockUsed: true)
        }
    }

    static func rejectExpiredApproval(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws {
        let context = try fixture.makeContext(keychain: keychain)
        let clock = MSALNativeAuthMFAMockState(deadline.addingTimeInterval(-1))
        let manager = context.makeManager(now: { clock.snapshot })
        let payload = enhancedPush(fixture, guid: fixture.guid, requiresAppLock: true)
        let sessions = try await manager.handlePushNotification(payload: payload)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertTrue(session.requiresAppLock)
        XCTAssertTrue(session.requiresNumberMatching)
        let verifier = Verifier { _ in XCTFail("Expired approvals must not prompt for App Lock") }

        clock.withValue { $0 = deadline.addingTimeInterval(1) }
        do {
            _ = try await manager.respond(authSession: session, action: .approve(number: number), appLock: .init(verifier: verifier))
            XCTFail("An expired challenge must not be approved")
        } catch let error as MSALNativeAuthMFAError {
            XCTAssertTrue(error.isInvalidChallenge)
        }
        XCTAssertTrue(context.http.state.snapshot.requests.isEmpty)
    }

    private static func approvalContext(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) throws -> MFAIntegrationContext {
        let context = try fixture.makeContext(keychain: keychain)
        context.http.state.withValue {
            $0.respondToRequest = { request in try fixture.approvalResponse(for: request) }
        }
        return context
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
