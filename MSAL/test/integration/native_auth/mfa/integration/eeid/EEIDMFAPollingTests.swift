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

final class EEIDMFAPollingTests: MFAIntegrationTestCase {
    @MainActor
    func testSyntheticDirectDiscoveryReportsServiceFailureFor101() async throws {
        // Given an enrolled device for which the simulated service returns 101.
        let environment = try makeEnvironment()
        environment.simulateDiscoveryResult101()

        try await runMFAStep("1. Refresh manually and expect a service failure, not an empty inbox", expecting: MSALNativeAuthMFAError.self) {
            _ = try await environment.manager.pullPendingNotifications()
        } verify: { error in
            XCTAssertEqual(error.reason, .serviceFailure(operation: "CheckForAuthentication", code: "101"))
        }

        XCTContext.runActivity(named: "2. Verify that the app stopped after the direct check") { _ in
            environment.assertDiscoveryStoppedBeforeFetch()
        }
    }

    func testSyntheticDirectDiscoveryFetchesAndApprovesAtReturnedEndpoint() async throws {
        let environment = try makeEnvironment()

        try await MFAPollingScenario.manuallyPollAndApproveByNumber(in: environment)

        try environment.assertSingleApprovalAtRetrievalEndpoint()
    }

    private func makeEnvironment() throws -> MFAPollingIntegrationEnvironment {
        let eeid = try EEIDMFAFixture()
        let discoveryURL = eeid.account.endpoint
        var components = try XCTUnwrap(URLComponents(url: discoveryURL, resolvingAgainstBaseURL: false))
        components.queryItems = [URLQueryItem(name: "su", value: "retrieval")]
        return try MFAPollingIntegrationEnvironment(
            fixture: eeid,
            keychain: keychain,
            discoveryURL: discoveryURL,
            retrievalURL: try XCTUnwrap(components.url),
            resolvesEndpoints: false
        )
    }
}
