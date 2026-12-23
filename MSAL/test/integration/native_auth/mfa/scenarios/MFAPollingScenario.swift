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

struct MFAPendingSignIn: Sendable {
    let guid: String
    let registrationId: String
}

protocol MFAPollingEnvironment: MFATestEnvironment {
    func startSignInWithoutPush() async throws -> MFAPendingSignIn
    func displayedNumber() async throws -> String
}

enum MFAPollingScenario {
    static func manuallyPollAnEmptyInbox(in environment: any MFATestEnvironment) async throws {
        // Given an enrolled account with no sign-in waiting for approval.
        // 1. Refresh manually. The app should have no requests to display.
        let sessions = try await environment.manager.pullPendingNotifications()
        XCTAssertTrue(sessions.isEmpty)
    }

    static func manuallyPollAndApproveByNumber(in environment: any MFAPollingEnvironment) async throws {
        // Given an enrolled account on a device that can receive approval requests.
        // 1. Start a sign-in for that account without delivering a push to the device.
        let signIn = try await environment.startSignInWithoutPush()

        // 2. Refresh manually. Expect exactly one number-matching request for that sign-in and registration.
        let sessions = try await environment.manager.pullPendingNotifications()
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.guid, signIn.guid)
        XCTAssertEqual(session.registrationId, signIn.registrationId)
        XCTAssertTrue(session.requiresNumberMatching)

        // 3. Read the number on the sign-in screen, enter it on the device and approve.
        let number = try await environment.displayedNumber()
        let decision = try await environment.manager.respond(authSession: session, action: .approve(number: number))
        XCTAssertEqual(decision, .approved)
    }
}
