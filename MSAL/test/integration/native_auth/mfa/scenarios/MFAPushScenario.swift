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

enum MFAPushScenario {
    static func deliverSamePushTwiceAndFetchOneChallenge(
        _ fixture: any MFAIntegrationFixture,
        keychain: MFAIntegrationKeychain
    ) async throws -> URLRequest {
        // 1. Given one registered account and its push token in Keychain, start a fresh manager.
        let context = try fixture.makeContext(keychain: keychain)
        let manager = context.makeManager()

        // 2. Have the mock server return a number-matching challenge for this notification.
        context.http.state.withValue {
            $0.respondToRequest = { request in
                try fixture.challengeResponse(for: request, guid: fixture.guid)
            }
        }

        // 3. Deliver the push. Expect one session for the registered account and one challenge request.
        let payload = fixture.push(guid: fixture.guid)
        let sessions = try await manager.handlePushNotification(payload: payload)
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.guid, fixture.guid)
        XCTAssertEqual(session.registrationId, fixture.account.phoneAppDetailId)
        XCTAssertTrue(session.requiresNumberMatching)
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        assertChallengeRequest(request, endpoint: fixture.account.endpoint)

        // 4. Deliver the same push again. Expect no new session and no second request.
        let duplicate = try await manager.handlePushNotification(payload: payload)
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertEqual(context.http.state.snapshot.requests.count, 1)
        return request
    }

    private static func assertChallengeRequest(_ request: URLRequest, endpoint: URL) {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, endpoint)
        XCTAssertEqual(
            request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader),
            MSALNativeAuthSASPhoneAppOperation.authentication.rawValue
        )
    }
}
