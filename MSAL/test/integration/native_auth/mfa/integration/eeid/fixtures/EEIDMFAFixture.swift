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
@_implementationOnly import MSAL_Private

// Synthetic responses exercise the EEID adapter, not a live service contract.
struct EEIDMFAFixture: MFAIntegrationFixture {
    private static let gateway = "https://mobileappcommunicator.auth.microsoft.com"
    private let clientId = UUID()
    let account: MSALNativeAuthMFAAccountRecord
    let activationURL = EEIDMFAFixture.gateway + "/eeid/activatev2/entropy/target/PfPaWs.asmx"
    let expectedAuthenticate = "no"

    init(registrationId: String = "eeid-registration") throws {
        account = try Self.makeAccount(
            endpoint: Self.gateway + "/eeid/mac/MobileAppCommunicator.svc?su=sample",
            registrationId: registrationId, groupKey: ""
        )
    }

    func makeClient(http: MSALNativeAuthMFAURLSessionMock) -> any MSALNativeAuthSASClient {
        MSALNativeAuthSASEEIDClient(clientId: clientId) {
            try XCTUnwrap(MSALNativeAuthMFAURLSessionManagerMock(session: http))
        }
    }

    func phoneAppResponse(for request: URLRequest, operation: MSALNativeAuthSASPhoneAppOperation, fields: String) throws -> Data {
        XCTAssertEqual(request.value(forHTTPHeaderField: MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader), operation.rawValue)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let message = try xml.child("request")
        let requestId = try XCTUnwrap(message.attributes[MSALNativeAuthSASPhoneAppRequest.requestIdKey])
        let tag = operation.fixtureResponseTag
        return Data("""
        <pfpMessage><response request-id="\(requestId)">
        <status disposition="success"><error-id>\(MSALNativeAuthSASResultCode.noServiceError)</error-id></status>
        <\(tag)>\(fields)</\(tag)></response></pfpMessage>
        """.utf8)
    }

    func challengeResponse(for request: URLRequest, guid: String) throws -> Data {
        try phoneAppResponse(for: request, operation: .authentication, fields: """
        <guid>\(guid)</guid><oathCounter>42</oathCounter><dosPreventer>\(account.dosPreventer)</dosPreventer>
        <phoneAppInfo mode="standard"><tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId>
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><sasSessionId>session</sasSessionId>
        <returnLocationData>no</returnLocationData><isSilent>no</isSilent>
        <firstEntropyChallenge>11</firstEntropyChallenge><secondEntropyChallenge>22</secondEntropyChallenge>
        <thirdEntropyChallenge>33</thirdEntropyChallenge></phoneAppInfo>
        """)
    }

    func validationResponse(for request: URLRequest, account: MSALNativeAuthMFAAccountRecord) throws -> Data {
        try phoneAppResponse(for: request, operation: .validateDeviceToken, fields: """
        <username/><accountName>\(account.name)</accountName><dosPreventer>\(account.dosPreventer)</dosPreventer>
        <accountValidationResults/>
        """)
    }
}
