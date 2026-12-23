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

final class EEIDMFAPushTests: MFAIntegrationTestCase {
    func testRepeatedPushFetchesSyntheticEEIDChallengeOnce() async throws {
        let fixture = try EEIDMFAFixture()
        let environment = try MFAPushIntegrationEnvironment(fixture: fixture, keychain: keychain)

        try await MFAPushScenario.deliverSamePushTwiceAndFetchOneChallenge(in: environment)

        try assertEEIDChallengeRequest(environment.challengeRequest())
    }

    private func assertEEIDChallengeRequest(_ request: URLRequest) throws {
        XCTAssertEqual(request.url?.path, "/eeid/mac/MobileAppCommunicator.svc")
        XCTAssertEqual(request.url?.query, "su=sample")
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let message = try xml.child("request")
        let requestId = try XCTUnwrap(message.attributes[MSALNativeAuthSASPhoneAppRequest.requestIdKey])
        XCTAssertNotNil(UUID(uuidString: requestId))
    }
}
