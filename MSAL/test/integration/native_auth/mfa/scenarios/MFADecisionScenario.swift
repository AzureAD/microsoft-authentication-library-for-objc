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
@_spi(MFA) import MSAL

struct MFANumberMatchingSignIn: Sendable {
    let push: MFATestPush
    let displayedNumber: String
    let incorrectNumber: String
}

protocol MFADecisionEnvironment: MFATestEnvironment {
    func startSignIn() async throws -> MFANumberMatchingSignIn
    func verifyChallenge(_ push: MFATestPush) throws
    func verifyRejectedNumber() throws
    func verifyFreshApproval() throws
    func verifyExplicitDenial() throws
}

struct MFADecisionScenario {
    let environment: any MFADecisionEnvironment

    @MainActor
    func rejectThenApproveFreshChallenge() async throws {
        // Given one enrolled account, use the same manager for both sign-ins.
        let manager = environment.manager

        let signIn = try await environment.startSignIn()
        let first = try await runMFAStep("1. Open the first push. Expect one challenge that requires number matching") {
            try await manager.handlePushNotification(payload: signIn.push.payload)
        } verify: { firstSessions in
            try assertMatchingSession(firstSessions, push: signIn.push)
        }

        XCTAssertNotEqual(signIn.incorrectNumber, signIn.displayedNumber)
        try await runMFAStep("2. Submit a different number. The server rejects it and the first session ends") {
            let denial = try await manager.respond(authSession: first, action: .approve(number: signIn.incorrectNumber))
            let firstStillActive = await manager.isActiveSession(first)
            return (denial, firstStillActive)
        } verify: { result in
            let (denial, firstStillActive) = result
            XCTAssertEqual(denial, .denied)
            XCTAssertFalse(firstStillActive)
            try environment.verifyRejectedNumber()
        }

        try await runMFAStep("3. Reopen the rejected push. The challenge is no longer valid", expecting: MSALNativeAuthMFAError.self) {
            _ = try await manager.handlePushNotification(payload: signIn.push.payload)
        } verify: { error in
            XCTAssertTrue(error.isInvalidChallenge)
            try environment.verifyRejectedNumber()
        }

        let freshSignIn = try await environment.startSignIn()
        let second = try await runMFAStep("4. Start another sign-in and open its push. Expect a new challenge for the same enrollment") {
            try await manager.handlePushNotification(payload: freshSignIn.push.payload)
        } verify: { freshSessions in
            let second = try assertMatchingSession(freshSessions, push: freshSignIn.push)
            XCTAssertNotEqual(second.guid, first.guid)
            XCTAssertEqual(second.registrationId, first.registrationId)
            return second
        }

        try await runMFAStep("5. Submit the number displayed for the new sign-in. The server accepts it") {
            try await manager.respond(authSession: second, action: .approve(number: freshSignIn.displayedNumber))
        } verify: { approval in
            XCTAssertEqual(approval, .approved)
            try environment.verifyFreshApproval()
        }
    }

    @MainActor
    func denyWithoutPin() async throws {
        // Given an enrolled account, start a sign-in that requires number matching.
        let manager = environment.manager
        let signIn = try await environment.startSignIn()

        let session = try await runMFAStep("1. Open the push. Expect one challenge for the enrolled account") {
            try await manager.handlePushNotification(payload: signIn.push.payload)
        } verify: { sessions in
            try assertMatchingSession(sessions, push: signIn.push)
        }

        try await runMFAStep("2. Tap Deny without entering a number. The server acknowledges the denial") {
            try await manager.respond(authSession: session, action: .deny)
        } verify: { decision in
            XCTAssertEqual(decision, .denied)
            try environment.verifyExplicitDenial()
        }
    }

    private func assertMatchingSession(
        _ sessions: [MSALNativeAuthMFAAuthSession], push: MFATestPush
    ) throws -> MSALNativeAuthMFAAuthSession {
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.guid, push.guid)
        XCTAssertEqual(session.registrationId, push.registrationId)
        XCTAssertTrue(session.requiresNumberMatching)
        try environment.verifyChallenge(push)
        return session
    }
}
