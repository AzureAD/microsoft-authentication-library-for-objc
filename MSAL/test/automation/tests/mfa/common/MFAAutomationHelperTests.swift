// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import XCTest

final class MFAAutomationHelperTests: XCTestCase {
    func testPlaywrightRequiresAnExplicitTwoDigitChallenge() throws {
        func response(_ state: MFAPlaywright.Response.State, _ number: String?) -> MFAPlaywright.Response {
            MFAPlaywright.Response(state: state, url: nil, code: nil, number: number)
        }

        XCTAssertEqual(try response(.challenge, "07").challengeNumber(), "07")
        XCTAssertThrowsError(try response(.confirmed, "07").challengeNumber())
        for value in [nil, "7", "007", "12\n", "xx"] {
            XCTAssertThrowsError(try response(.challenge, value).challengeNumber())
        }
    }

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

    func testActivationDetailsParsing() {
        let endpoint = "https://\(EntraMFAAccountRegistrationTests.activationHost)/activatev2/opaque/path?key=opaque%2Fvalue"
        XCTAssertEqual(EntraMFAAccountRegistrationTests.activationURL(from: "URL: \(endpoint)"), endpoint)
        XCTAssertNil(EntraMFAAccountRegistrationTests.activationURL(from: "https://example.com/activatev2/opaque"))
        XCTAssertNil(EntraMFAAccountRegistrationTests.activationURL(from: "https://\(EntraMFAAccountRegistrationTests.activationHost)"))
        XCTAssertEqual(EntraMFAAccountRegistrationTests.activationCode(from: "Code: 123456789"), "123456789")
        XCTAssertEqual(EntraMFAAccountRegistrationTests.activationCode(from: "123456"), "123456")
        XCTAssertNil(EntraMFAAccountRegistrationTests.activationCode(from: "Next"))
    }

    @MainActor
    func testEnrollmentApprovalRecognizesSafariNumberMatching() {
        let approval = MFASignInScreen.enrollmentApprovalPredicate
        XCTAssertTrue(approval.evaluate(with: ["label": "Let's try it out"]))
        XCTAssertTrue(approval.evaluate(with: ["label": "Enter the number shown in the app to approve the sign-in request."]))
        XCTAssertTrue(approval.evaluate(with: ["label": "Approve sign in request"]))
        XCTAssertFalse(approval.evaluate(with: ["label": "Next"]))
    }

    @MainActor
    func testDeletionPasswordPromptMatchesOnlyConfiguredAccount() {
        let prompt = MFASignInScreen.deletionPasswordPredicate(username: "test@example.com")
        XCTAssertTrue(prompt.evaluate(with: ["label": "Enter the password for TEST@example.com"]))
        XCTAssertFalse(prompt.evaluate(with: ["label": "Enter the password for other@example.com"]))
        XCTAssertFalse(prompt.evaluate(with: ["label": "Enter number"]))
    }
}
