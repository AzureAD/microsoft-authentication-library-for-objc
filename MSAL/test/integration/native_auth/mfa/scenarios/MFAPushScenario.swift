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
    static func fetchOnce(_ fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) async throws -> URLRequest {
        let context = try fixture.makeContext(keychain: keychain)
        let manager = context.makeManager()
        let payload = fixture.push(guid: fixture.guid)
        context.http.state.withValue {
            $0.respondToRequest = { request in
                try fixture.challengeResponse(for: request, guid: fixture.guid)
            }
        }

        let sessions = try await manager.handlePushNotification(payload: payload)
        let duplicate = try await manager.handlePushNotification(payload: payload)

        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.guid, fixture.guid)
        XCTAssertEqual(session.registrationId, fixture.account.phoneAppDetailId)
        XCTAssertTrue(session.requiresNumberMatching)
        XCTAssertTrue(duplicate.isEmpty)
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, fixture.account.endpoint)
        XCTAssertEqual(
            request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader),
            MSALNativeAuthSASPhoneAppOperation.authentication.rawValue
        )
        return request
    }
}
