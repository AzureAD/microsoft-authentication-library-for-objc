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

struct MFAPushIntegrationEnvironment: MFAPushEnvironment {
    let manager: MSALNativeAuthMFAManager
    private let fixture: any MFAIntegrationFixture
    private let context: MFAIntegrationContext

    init(fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain) throws {
        self.fixture = fixture
        context = try fixture.makeContext(keychain: keychain)
        manager = context.makeManager()
    }

    func prepareNumberMatchingPush() async throws -> MFATestPush {
        context.http.state.withValue {
            $0.respondToRequest = { [fixture] request in
                try fixture.challengeResponse(for: request, guid: fixture.guid)
            }
        }
        return MFATestPush(
            guid: fixture.guid,
            registrationId: fixture.account.phoneAppDetailId,
            payload: fixture.push(guid: fixture.guid)
        )
    }

    func verifySingleChallengeFetch() throws {
        XCTAssertEqual(context.http.state.snapshot.requests.count, 1)
        let request = try challengeRequest()
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, fixture.account.endpoint)
        XCTAssertEqual(
            request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader),
            MSALNativeAuthSASPhoneAppOperation.authentication.rawValue
        )

        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let operation = try xml.child("request").child(MSALNativeAuthSASPhoneAppOperation.authentication.xmlTags.request)
        let phoneAppContext = try operation.child("phoneAppContext")
        XCTAssertEqual(try phoneAppContext.value("guid"), fixture.guid)
        XCTAssertEqual(try phoneAppContext.value("deviceToken"), fixture.token)
    }

    func challengeRequest() throws -> URLRequest {
        try XCTUnwrap(context.http.state.snapshot.requests.first)
    }
}
