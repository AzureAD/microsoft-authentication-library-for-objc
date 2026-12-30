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
import MSAL

enum MFAAppLockOutcome: Sendable {
    case mismatch, cancelled, verified
}

protocol MFAAppLockEnvironment: MFATestEnvironment {
    var verificationAttempts: [MSALNativeAuthMFAAuthSession] { get }
    func startSignIn(requiresAppLock: Bool) async throws -> (push: MFATestPush, displayedNumber: String)
    func appLock(_ outcome: MFAAppLockOutcome) -> MSALNativeAuthMFAAppLockConfiguration
    func waitForExpiry() async throws
    func assertVerificationFailed(_ error: MSALNativeAuthMFAError)
    func assertNoDecisions()
    func assertApprovals(_ signIns: [MFATestPush], appLockUsed: Bool) throws
}

@MainActor
enum MFAAppLockScenario {
    static func approveWithoutAppLock(_ environment: any MFAAppLockEnvironment) async throws {
        // Given a registered account, start a sign-in that only requires number matching.
        let manager = environment.manager
        let (push, number) = try await environment.startSignIn(requiresAppLock: false)

        let session = try await runMFAStep("1. Open the notification. Expect number matching without App Lock") {
            try await manager.handlePushNotification(payload: push.payload)
        } verify: { sessions in
            XCTAssertEqual(sessions.count, 1)
            let session = try XCTUnwrap(sessions.first)
            XCTAssertEqual(session.guid, push.guid)
            XCTAssertEqual(session.registrationId, push.registrationId)
            XCTAssertFalse(session.requiresAppLock)
            XCTAssertTrue(session.requiresNumberMatching)
            environment.assertNoDecisions()
            return session
        }

        try await runMFAStep("2. Approve with the displayed number. Expect one approval reporting that App Lock was not used") {
            try await manager.respond(authSession: session, action: .approve(number: number))
        } verify: { decision in
            XCTAssertEqual(decision, .approved)
            try environment.assertApprovals([push], appLockUsed: false)
        }
    }

    static func retryAndVerifyNextChallenge(_ environment: any MFAAppLockEnvironment) async throws {
        // Given a registered account, start a sign-in that requires both App Lock and number matching.
        let manager = environment.manager
        let (push, number) = try await environment.startSignIn(requiresAppLock: true)
        let action = MSALNativeAuthMFAAction.approve(number: number)

        let original = try await runMFAStep("1. Open the first notification. Showing the prompt should not start verification") {
            try await manager.handlePushNotification(payload: push.payload)
        } verify: { sessions in
            XCTAssertEqual(sessions.count, 1)
            let original = try XCTUnwrap(sessions.first)
            XCTAssertEqual(original.guid, push.guid)
            XCTAssertEqual(original.registrationId, push.registrationId)
            XCTAssertTrue(original.requiresAppLock)
            XCTAssertTrue(original.requiresNumberMatching)
            XCTAssertTrue(environment.verificationAttempts.isEmpty)
            environment.assertNoDecisions()
            return original
        }

        try await runMFAStep("2. Tap Approve and fail biometric verification", expecting: MSALNativeAuthMFAError.self) {
            _ = try await manager.respond(authSession: original, action: action, appLock: environment.appLock(.mismatch))
        } verify: { error in
            environment.assertVerificationFailed(error)
            XCTAssertEqual(environment.verificationAttempts.count, 1)
            XCTAssertTrue(environment.verificationAttempts.first === original)
            environment.assertNoDecisions()
        }

        try await runMFAStep("3. Tap Approve on the same prompt and cancel App Lock", expecting: CancellationError.self) {
            _ = try await manager.respond(authSession: original, action: action, appLock: environment.appLock(.cancelled))
        } verify: { _ in
            XCTAssertEqual(environment.verificationAttempts.count, 2)
            XCTAssertTrue(environment.verificationAttempts.last === original)
            environment.assertNoDecisions()
        }

        try await runMFAStep("4. Retry on the original prompt and pass App Lock. Only now should the server receive one verified approval") {
            try await manager.respond(authSession: original, action: action, appLock: environment.appLock(.verified))
        } verify: { retry in
            XCTAssertEqual(retry, .approved)
            XCTAssertEqual(environment.verificationAttempts.count, 3)
            XCTAssertTrue(environment.verificationAttempts.allSatisfy { $0 === original })
            try environment.assertApprovals([push], appLockUsed: true)
        }

        let (nextPush, nextNumber) = try await environment.startSignIn(requiresAppLock: true)
        XCTAssertNotEqual(push.guid, nextPush.guid)
        XCTAssertNotEqual(number, nextNumber)
        let next = try await runMFAStep("5. Start another sign-in and open its notification. The first approval must not carry over") {
            try await manager.handlePushNotification(payload: nextPush.payload)
        } verify: { nextSessions in
            XCTAssertEqual(nextSessions.count, 1)
            let next = try XCTUnwrap(nextSessions.first)
            XCTAssertEqual(next.guid, nextPush.guid)
            XCTAssertEqual(next.registrationId, nextPush.registrationId)
            XCTAssertTrue(next.requiresAppLock)
            XCTAssertTrue(next.requiresNumberMatching)
            XCTAssertEqual(environment.verificationAttempts.count, 3)
            try environment.assertApprovals([push], appLockUsed: true)
            return next
        }

        let nextAction = MSALNativeAuthMFAAction.approve(number: nextNumber)
        try await runMFAStep("6. Approve the new number and pass App Lock again. Expect one approval per sign-in") {
            try await manager.respond(authSession: next, action: nextAction, appLock: environment.appLock(.verified))
        } verify: { decision in
            XCTAssertEqual(decision, .approved)
            XCTAssertEqual(environment.verificationAttempts.count, 4)
            XCTAssertTrue(environment.verificationAttempts.last === next)
            try environment.assertApprovals([push, nextPush], appLockUsed: true)
        }
    }

    static func rejectExpiredApproval(_ environment: any MFAAppLockEnvironment) async throws {
        // Given a registered account, start a protected sign-in and note the displayed number.
        let manager = environment.manager
        let (push, number) = try await environment.startSignIn(requiresAppLock: true)
        let action = MSALNativeAuthMFAAction.approve(number: number)

        let session = try await runMFAStep("1. Open the notification while it is valid. Expect the protected number prompt") {
            try await manager.handlePushNotification(payload: push.payload)
        } verify: { sessions in
            XCTAssertEqual(sessions.count, 1)
            let session = try XCTUnwrap(sessions.first)
            XCTAssertTrue(session.requiresAppLock)
            XCTAssertTrue(session.requiresNumberMatching)
            environment.assertNoDecisions()
            return session
        }

        try await runMFAStep("2. Leave the prompt open until after the expiration supplied in the notification") {
            try await environment.waitForExpiry()
        }

        try await runMFAStep("3. Reject the expired approval before App Lock or a server decision", expecting: MSALNativeAuthMFAError.self) {
            _ = try await manager.respond(authSession: session, action: action, appLock: environment.appLock(.verified))
        } verify: { error in
            XCTAssertTrue(error.isInvalidChallenge)
            XCTAssertTrue(environment.verificationAttempts.isEmpty)
            environment.assertNoDecisions()
        }
    }
}
