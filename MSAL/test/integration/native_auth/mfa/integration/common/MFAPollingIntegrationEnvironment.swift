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

struct MFAPollingIntegrationEnvironment: MFAPollingEnvironment {
    private typealias Operation = MSALNativeAuthSASPhoneAppOperation
    private static let getEndpoints = Operation("GetEndpoints")
    private static let actionHeader = MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader
    private static let scope = "polling-scope"
    private static let otherScope = "other-scope"
    private static let otherScopeURL = "https://other-region.microsoft.com/pad"
    private static let counter = 1
    // Known proof for the foundation account secret and discovery counter 1.
    private static let proof = "75A48A19D4CBE100644E8AC1397EEA747A2D33AB"
    private static let number = "11"
    private static let result101 = "101"

    let manager: MSALNativeAuthMFAManager
    private let context: MFAIntegrationContext
    private let fixture: any MFAIntegrationFixture
    private let discoveryURL: URL
    private let retrievalURL: URL
    private let resolvesEndpoints: Bool

    init(
        fixture: any MFAIntegrationFixture, keychain: MFAIntegrationKeychain,
        discoveryURL: URL, retrievalURL: URL, resolvesEndpoints: Bool
    ) throws {
        self.fixture = fixture
        self.discoveryURL = discoveryURL
        self.retrievalURL = retrievalURL
        self.resolvesEndpoints = resolvesEndpoints
        var account = fixture.account
        account.replicationScope = Self.scope
        let state = MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: fixture.token)
        let context = try fixture.makeContext(keychain: keychain, initialState: state)
        self.context = context
        manager = context.makeManager()
    }

    func simulateDiscoveryResult101() {
        simulateDiscovery(checkFields: "<checkForAuthenticationResult>\(Self.result101)</checkForAuthenticationResult>")
    }

    func assertDiscoveryStoppedBeforeFetch() {
        assertPollingRequests(context.http.state.snapshot.requests, through: .discovery)
    }

    func startSignInWithoutPush() async throws -> MFAPendingSignIn {
        simulateDiscovery(checkFields: pendingChallengeFields)
        return MFAPendingSignIn(guid: fixture.guid, registrationId: fixture.account.phoneAppDetailId)
    }

    func displayedNumber() async throws -> String {
        let poll = context.http.state.snapshot.requests
        assertPollingRequests(poll, through: .fetch)
        try assertFetchUsesCounterProofWithoutGuid(poll)
        simulateApproval()
        return Self.number
    }

    func assertSingleApprovalAtRetrievalEndpoint() throws {
        let requests = context.http.state.snapshot.requests
        assertPollingRequests(requests, through: .approval)
        try assertApprovalUsesFetchedGuidAndSelectedNumber(requests)
    }

    private func assertFetchUsesCounterProofWithoutGuid(_ poll: [URLRequest]) throws {
        let fetch = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(poll.last?.httpBody))
        let phoneApp = try fetch.child("request").child(Operation.authentication.xmlTags.request).child("phoneAppContext")
        XCTAssertEqual(try phoneApp.value("guid"), "")
        XCTAssertEqual(try phoneApp.value("oathCode"), Self.proof)
    }

    private func assertApprovalUsesFetchedGuidAndSelectedNumber(_ requests: [URLRequest]) throws {
        let validation = try XCTUnwrap(requests.last)
        XCTAssertEqual(validation.value(forHTTPHeaderField: Self.actionHeader), Operation.pinValidation.rawValue)
        XCTAssertEqual(validation.url, retrievalURL)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(validation.httpBody))
        let pin = try xml.child("request").child(Operation.pinValidation.xmlTags.request)
        XCTAssertEqual(try pin.child("phoneAppContext").value("guid"), fixture.guid)
        XCTAssertEqual(try pin.value("authenticate"), fixture.expectedAuthenticate)
        XCTAssertEqual(try pin.value("selectedEntropyNumber"), Self.number)
    }

    private enum Stage {
        case discovery, fetch, approval
    }

    private func assertPollingRequests(_ requests: [URLRequest], through stage: Stage) {
        var actions = [Operation.checkForAuthentication.rawValue]
        var urls = [discoveryURL]
        if resolvesEndpoints {
            actions.insert(Self.getEndpoints.rawValue, at: 0)
            urls.insert(fixture.account.endpoint, at: 0)
        }
        if stage != .discovery {
            actions.append(Operation.authentication.rawValue)
            urls.append(retrievalURL)
        }
        if stage == .approval {
            actions.append(Operation.pinValidation.rawValue)
            urls.append(retrievalURL)
        }
        XCTAssertEqual(requests.count, actions.count)
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: Self.actionHeader) }, actions)
        XCTAssertEqual(requests.map(\.url), urls)
    }

    private var pendingChallengeFields: String {
        let account = fixture.account
        return """
        <checkForAuthenticationResult>1</checkForAuthenticationResult><padUrl>\(retrievalURL.absoluteString)</padUrl>
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><groupKey>\(account.groupKey)</groupKey>
        <username>\(account.username)</username><oathCounter>\(Self.counter)</oathCounter>
        """
    }

    private func simulateDiscovery(checkFields: String) {
        let endpoints = """
        <version>1</version><defaultUrl>https://default.microsoft.com/pad</defaultUrl><endpoints>
        <endpoint><url>\(Self.otherScopeURL)</url><replicationScopes>\(Self.otherScope)</replicationScopes></endpoint>
        <endpoint><url>\(discoveryURL.absoluteString)</url><replicationScopes>\(Self.scope)</replicationScopes></endpoint>
        </endpoints>
        """
        context.http.state.withValue {
            $0.respondToRequest = { [fixture, resolvesEndpoints] request in
                switch request.value(forHTTPHeaderField: Self.actionHeader) {
                case Self.getEndpoints.rawValue where resolvesEndpoints:
                    return try fixture.phoneAppResponse(for: request, operation: Self.getEndpoints, fields: endpoints)
                case Operation.checkForAuthentication.rawValue:
                    return try fixture.phoneAppResponse(for: request, operation: .checkForAuthentication, fields: checkFields)
                case Operation.authentication.rawValue:
                    return try fixture.challengeResponse(for: request, guid: fixture.guid)
                default:
                    throw MSALNativeAuthMFAError.Reason.invalidResponse
                }
            }
        }
    }

    private func simulateApproval() {
        context.http.state.withValue {
            $0.respondToRequest = { [fixture] request in
                try fixture.approvalResponse(for: request)
            }
        }
    }
}
