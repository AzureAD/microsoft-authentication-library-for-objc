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

final class EntraMFAPushTests: MFAIntegrationTestCase {
    func testRepeatedPushFetchesLegacyChallengeOnce() async throws {
        let fixture = try EntraMFAFixture()
        let environment = try MFAPushIntegrationEnvironment(fixture: fixture, keychain: keychain)

        try await MFAPushScenario.deliverSamePushTwiceAndFetchOneChallenge(in: environment)

        try assertLegacyChallengeRequest(environment.challengeRequest(), fixture: fixture)
    }

    private func assertLegacyChallengeRequest(_ request: URLRequest, fixture: EntraMFAFixture) throws {
        XCTAssertEqual(request.url?.path, "/pad")
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let operation = try xml.child("request").child(MSALNativeAuthSASPhoneAppOperation.authentication.xmlTags.request)
        let context = try operation.child("phoneAppContext")
        XCTAssertEqual(try context.value("guid"), fixture.guid)
        XCTAssertEqual(try context.value("deviceToken"), fixture.token)
    }
}
