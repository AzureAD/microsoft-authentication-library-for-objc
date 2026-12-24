// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import XCTest

final class EntraMFAAuthenticationTests: MFAE2ETestCase {
    @MainActor
    func testSafariAddressAcceptsKeyboardDecorations() {
        let host = "login.microsoftonline.com"
        let suffix = " \u{2014} Private"
        let addresses = [
            host,
            "Secure, \(host)",
            "\(host), secure",
            "\(host)\(suffix)",
            "Secure, \(host)\(suffix)",
            "Secure, \(host)\(suffix), secure",
            "\u{200E}Secure, \(host), secure\(suffix)",
            "https://\(host)/"
        ]

        for address in addresses {
            XCTAssertTrue(MFASafariScreen.matchesSafariAddress(address, host: host), "Expected the secure login origin.")
        }
        for address in ["http://\(host)/", "https://\(host):443/", "https://user@\(host)/",
                        "https://\(host).example/", "Secure, other.example\(suffix)"] {
            XCTAssertFalse(MFASafariScreen.matchesSafariAddress(address, host: host), "Accepted an unexpected origin.")
        }
    }

    // Use a dedicated English simulator with an enrolled account and unlocked Private Browsing.
    @MainActor
    func testNumberMatchingSignIn() throws {
        let account = try loadTestAccount()
        let challenge = MFAChallengeScreen()
        let safari = MFASafariScreen()
        let signIn = MFASignInScreen(safari: safari)

        XCTContext.runActivity(named: "1. Launch the MFA sample with an enrolled account") { _ in
            challenge.launchEnrolledSample()
        }

        let number = try XCTContext.runActivity(named: "2. Sign in with the configured test account and read the approval number") { _ in
            try safari.openPrivateTab()
            addTeardownBlock {
                try await safari.closePrivateTab(expectedHosts: MFASignInScreen.expectedHosts)
            }
            try signIn.openPortalAndWaitForApprovalPrompt(account: account)
            return try signIn.readNumberMatchingChallenge()
        }

        XCTContext.runActivity(named: "3. Open the sample notification or refresh Accounts, enter the number, and approve") { _ in
            challenge.completeNumberMatching(number)
        }

        try XCTContext.runActivity(named: "4. Verify Safari reaches the Entra admin center") { _ in
            try signIn.verifyPortalOpened()
        }
    }
}
