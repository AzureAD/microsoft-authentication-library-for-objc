// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import XCTest

final class EntraMFAAuthenticationTests: MFAE2ETestCase {
    @MainActor
    func testNumberMatchingSignInMacChromium() throws {
        let browser = try playwrightBrowser()
        defer { browser.close() }
        let challenge = MFAChallengeScreen()
        challenge.launchEnrolledSample()

        let number = try browser.startSignIn()
        challenge.completeNumberMatching(number)
        try browser.verifyApproval()
    }

    @MainActor
    func testNumberMatchingSignInSameDeviceSafari() throws {
        let account = try loadTestAccount()
        let challenge = MFAChallengeScreen()

        XCTContext.runActivity(named: "1. Launch the MFA sample with an enrolled account") { _ in
            challenge.launchEnrolledSample()
        }

        let safari = MFASafariScreen()
        let signIn = MFASignInScreen(safari: safari)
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
