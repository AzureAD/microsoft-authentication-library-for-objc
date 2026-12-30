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

struct EntraMFAFixture: MFAIntegrationFixture {
    let account: MSALNativeAuthMFAAccountRecord
    let activationURL = "https://sas.microsoft.com/PfPaWs.asmx"
    let expectedAuthenticate = "yes"
    private static let numberMatchingPolicy = Data([0x12, 4, 0x10, 1, 0x28, 2]).base64EncodedString()

    init(registrationId: String = "registration-one") throws {
        account = try Self.makeAccount(
            endpoint: "https://sas.microsoft.com/pad", registrationId: registrationId, groupKey: "unit-test-group"
        )
    }

    func makeClient(http: MSALNativeAuthMFAURLSessionMock) -> any MSALNativeAuthSASClient {
        MSALNativeAuthSASLegacyClient(mockSession: http)
    }

    func phoneAppResponse(for request: URLRequest, operation: MSALNativeAuthSASPhoneAppOperation, fields: String) throws -> Data {
        XCTAssertEqual(request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader), operation.rawValue)
        let tag = operation.fixtureResponseTag
        return Data("""
        <pfpMessage><response><status disposition="success"/>
        <\(tag)>\(fields)</\(tag)></response></pfpMessage>
        """.utf8)
    }

    func challengeResponse(for request: URLRequest, guid: String) throws -> Data {
        try phoneAppResponse(for: request, operation: .authentication, fields: """
        <guid>\(guid)</guid><dosPreventer>\(account.dosPreventer)</dosPreventer><phoneAppInfo mode="standard">
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><username>\(account.username)</username>
        <groupKey>\(account.groupKey)</groupKey><firstEntropyChallenge/>
        <returnLocationData>no</returnLocationData><isSilent>no</isSilent>
        <userCredentialPolicy>\(Self.numberMatchingPolicy)</userCredentialPolicy>
        <tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId>
        <replicationScope>\(account.replicationScope)</replicationScope></phoneAppInfo>
        """)
    }

    func validationResponse(for request: URLRequest, account: MSALNativeAuthMFAAccountRecord) throws -> Data {
        try phoneAppResponse(for: request, operation: .validateDeviceToken, fields: """
        <username/><accountName>\(account.name)</accountName><groupKey>\(account.groupKey)</groupKey>
        <dosPreventer>\(account.dosPreventer)</dosPreventer>
        """)
    }
}
