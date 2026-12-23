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

enum MFAPushScenario {
    static func deliverSamePushTwiceAndFetchOneChallenge(in environment: any MFAPushEnvironment) async throws {
        // 1. Given a manager with one registered account and its push token.
        let manager = environment.manager

        // 2. Start a number-matching challenge and obtain its notification.
        let push = try await environment.prepareNumberMatchingPush()

        // 3. Deliver the push. Expect one session for the registered account and one challenge request.
        let sessions = try await manager.handlePushNotification(payload: push.payload)
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.guid, push.guid)
        XCTAssertEqual(session.registrationId, push.registrationId)
        XCTAssertTrue(session.requiresNumberMatching)
        try environment.verifySingleChallengeFetch()

        // 4. Deliver the same push again. Expect no new session and no second request.
        let duplicate = try await manager.handlePushNotification(payload: push.payload)
        XCTAssertTrue(duplicate.isEmpty)
        try environment.verifySingleChallengeFetch()
    }
}
