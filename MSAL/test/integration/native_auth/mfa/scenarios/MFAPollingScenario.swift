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

struct MFAPollingScenario: Sendable {
    private typealias Operation = MSALNativeAuthSASPhoneAppOperation
    private static let getEndpoints = Operation("GetEndpoints")
    private static let actionHeader = MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader
    private static let scope = "polling-scope"
    private static let counter = 1
    // Known proof for the foundation account secret and discovery counter 1.
    private static let proof = "75A48A19D4CBE100644E8AC1397EEA747A2D33AB"
    private static let number = "11"
    private static let result101 = "101"

    let fixture: any MFAIntegrationFixture
    let discoveryURL: URL
    let retrievalURL: URL
    let resolvesEndpoints: Bool

    func manuallyPollWhenDiscoveryReturns101(
        keychain: MFAIntegrationKeychain, expectedFailure: MSALNativeAuthMFAError.Reason? = nil
    ) async throws {
        // Given one enrolled account with a replication scope and a registered push token in the isolated Keychain.
        let context = try enrolledAccountContext(keychain: keychain)
        let manager = context.makeManager()

        // 1. Have the server return 101 without challenge details when the app checks for pending requests.
        simulateDiscovery(in: context, checkFields: result101Fields)

        // 2. Refresh manually. Entra shows an empty inbox. EEID must report the service failure instead.
        do {
            let sessions = try await manager.pullPendingNotifications()
            XCTAssertNil(expectedFailure, "Expected discovery to fail, not return an empty inbox")
            XCTAssertTrue(sessions.isEmpty)
        } catch let error as MSALNativeAuthMFAError {
            XCTAssertEqual(error.reason, try XCTUnwrap(expectedFailure))
        }

        // 3. Expect only GetEndpoints then CheckForAuthentication for Entra, or just the check for EEID.
        assertPollingRequests(context.http.state.snapshot.requests, fetched: false)
    }

    func manuallyPollAndApproveByNumber(keychain: MFAIntegrationKeychain) async throws {
        // Given one enrolled account and a pending sign-in, with no push delivered to the app.
        let context = try enrolledAccountContext(keychain: keychain)
        let manager = context.makeManager()

        // 1. Return result 1 with a counter and a separate retrieval URL. Serve a number challenge there.
        simulateDiscovery(in: context, checkFields: pendingChallengeFields)

        // 2. Refresh manually. Expect exactly one number-matching request for this registration.
        let sessions = try await manager.pullPendingNotifications()
        XCTAssertEqual(sessions.count, 1)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.guid, fixture.guid)
        XCTAssertEqual(session.registrationId, fixture.account.phoneAppDetailId)
        XCTAssertTrue(session.requiresNumberMatching)

        // 3. Expect GetEndpoints only for Entra, then CheckForAuthentication and Authentication. No decision yet.
        let poll = context.http.state.snapshot.requests
        assertPollingRequests(poll, fetched: true)
        try assertFetchUsesCounterProofWithoutGuid(poll)

        // 4. Have the server accept the number with validation result 6.
        simulateApproval(in: context)

        // 5. Enter the displayed number and approve. Expect one PinValidation at the retrieval URL and nothing else.
        let decision = try await manager.respond(authSession: session, action: .approve(number: Self.number))
        XCTAssertEqual(decision, .approved)
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, poll.count + 1)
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

    private func assertPollingRequests(_ requests: [URLRequest], fetched: Bool) {
        var actions = [Operation.checkForAuthentication.rawValue]
        var urls = [discoveryURL]
        if resolvesEndpoints {
            actions.insert(Self.getEndpoints.rawValue, at: 0)
            urls.insert(fixture.account.endpoint, at: 0)
        }
        if fetched {
            actions.append(Operation.authentication.rawValue)
            urls.append(retrievalURL)
        }
        XCTAssertEqual(requests.count, actions.count)
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: Self.actionHeader) }, actions)
        XCTAssertEqual(requests.map(\.url), urls)
    }

    private func enrolledAccountContext(keychain: MFAIntegrationKeychain) throws -> MFAIntegrationContext {
        var account = fixture.account
        account.replicationScope = Self.scope
        let state = MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: fixture.token)
        return try fixture.makeContext(keychain: keychain, initialState: state)
    }

    private var result101Fields: String {
        "<checkForAuthenticationResult>\(Self.result101)</checkForAuthenticationResult>"
    }

    private var pendingChallengeFields: String {
        let account = fixture.account
        return """
        <checkForAuthenticationResult>1</checkForAuthenticationResult><padUrl>\(retrievalURL.absoluteString)</padUrl>
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><groupKey>\(account.groupKey)</groupKey>
        <username>\(account.username)</username><oathCounter>\(Self.counter)</oathCounter>
        """
    }

    private func simulateDiscovery(in context: MFAIntegrationContext, checkFields: String) {
        context.http.state.withValue {
            $0.respondToRequest = { [self] request in
                switch request.value(forHTTPHeaderField: Self.actionHeader) {
                case Self.getEndpoints.rawValue where resolvesEndpoints:
                    return try fixture.phoneAppResponse(for: request, operation: Self.getEndpoints, fields: """
                    <version>1</version><defaultUrl>https://default.microsoft.com/pad</defaultUrl><endpoints>
                    <endpoint><url>\(discoveryURL.absoluteString)</url><replicationScopes>\(Self.scope)</replicationScopes></endpoint>
                    </endpoints>
                    """)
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

    private func simulateApproval(in context: MFAIntegrationContext) {
        context.http.state.withValue {
            $0.respondToRequest = { [fixture] request in
                try fixture.approvalResponse(for: request)
            }
        }
    }
}
