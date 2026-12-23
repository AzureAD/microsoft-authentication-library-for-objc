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

protocol MFAPushEnvironment: MFATestEnvironment {
    func prepareNumberMatchingPush() async throws -> MFATestPush
    func verifySingleChallengeFetch() throws
}

@MainActor
enum MFAPushScenario {
    static func deliverSamePushTwiceAndFetchOneChallenge(in environment: any MFAPushEnvironment) async throws {
        let manager = XCTContext.runActivity(named: "1. Use the manager with one registered account and push token") { _ in
            environment.manager
        }
        let push = try await runMFAStep("2. Start a number-matching challenge and obtain its notification") {
            try await environment.prepareNumberMatchingPush()
        }

        try await runMFAStep("3. Deliver the push and expect one session and one challenge request") {
            try await manager.handlePushNotification(payload: push.payload)
        } verify: { sessions in
            XCTAssertEqual(sessions.count, 1)
            let session = try XCTUnwrap(sessions.first)
            XCTAssertEqual(session.guid, push.guid)
            XCTAssertEqual(session.registrationId, push.registrationId)
            XCTAssertTrue(session.requiresNumberMatching)
            try environment.verifySingleChallengeFetch()
        }

        try await runMFAStep("4. Redeliver the push and expect no new session or request") {
            try await manager.handlePushNotification(payload: push.payload)
        } verify: { duplicate in
            XCTAssertTrue(duplicate.isEmpty)
            try environment.verifySingleChallengeFetch()
        }
    }
}
