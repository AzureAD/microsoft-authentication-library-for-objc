// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import CoreImage
#if DEBUG && targetEnvironment(simulator)
import Network
#endif
import XCTest

final class MFAAutomationHelperTests: XCTestCase {
    func testBrowserSocketMatchesLauncherForCanonicalCheckoutPath() {
        let scripts = URL(fileURLWithPath: "/worktrees/one/./playwright")
        let other = URL(fileURLWithPath: "/worktrees/two/playwright")
        let socket = MFAPlaywright.socketName(scriptsDirectory: scripts)

        XCTAssertEqual(socket, "f640c23dfb6f962770cff219.sock")
        XCTAssertNotEqual(socket, MFAPlaywright.socketName(scriptsDirectory: other))
    }

    #if DEBUG && targetEnvironment(simulator)
    func testQRHandoffClosesWithoutSendingLinkForWrongNonce() throws {
        let link = try XCTUnwrap(URL(string: "https://example.invalid/fixture"))
        let handoff = try EntraMFAAccountRegistrationTests.MFARegistrationLinkHandoff(link: link)
        defer { handoff.stop() }
        let port = try handoff.start()
        let client = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        defer { client.cancel() }
        let closed = expectation(description: "Rejected connection returned no QR bytes")
        client.start(queue: .global())
        client.send(content: Data(UUID().uuidString.utf8), completion: .contentProcessed { error in
            XCTAssertNil(error)
        })
        client.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, complete, error in
            XCTAssertTrue(complete || error != nil)
            XCTAssertTrue(data?.isEmpty ?? true)
            closed.fulfill()
        }
        wait(for: [closed], timeout: MFAE2ETestCase.Timeout.application)
    }
    #endif

    func testPlaywrightRequiresAnExplicitTwoDigitChallenge() throws {
        func response(_ state: MFAPlaywright.Response.State, _ number: String?) -> MFAPlaywright.Response {
            MFAPlaywright.Response(state: state, image: nil, url: nil, code: nil, number: number)
        }

        XCTAssertEqual(try response(.challenge, "07").challengeNumber(), "07")
        XCTAssertThrowsError(try response(.confirmed, "07").challengeNumber())
        for value in [nil, "7", "007", "12\n", "xx"] {
            XCTAssertThrowsError(try response(.challenge, value).challengeNumber())
        }
    }

    func testQRRegistrationPreservesTheOriginalLinkAndRejectsOtherRoutes() throws {
        let context = CIContext(options: [.useSoftwareRenderer: true])
        func qrImage(_ payload: String) throws -> Data {
            let generator = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
            generator.setValue(Data(payload.utf8), forKey: "inputMessage")
            let image = try XCTUnwrap(generator.outputImage)
            return try XCTUnwrap(context.pngRepresentation(of: image,
                                                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()))
        }

        let query = "code=A%2BB&url=https%3A%2F%2Fexample.invalid%2Ffixture"
        let original = "phonefactor://activate_account?\(query)"
        let image = try qrImage(original)
        XCTAssertEqual(try MFAPlaywright.registrationLink(from: image).absoluteString, original)
        let route = "https://login.microsoftonline.com/authenticatorApp/activateAccount"
        let https = "\(route)?accountType=mfa&\(query)"
        XCTAssertEqual(try MFAPlaywright.registrationLink(from: qrImage(https)).absoluteString, https)
        for invalid in ["\(route)?\(query)", "\(route)?accountType=msa&\(query)", "\(https)&accountType=mfa",
                        "\(https)#fragment", "https://example.invalid/authenticatorApp/activateAccount?accountType=mfa&\(query)"] {
            XCTAssertThrowsError(try MFAPlaywright.registrationURL(from: invalid))
        }
        for other in ["other://activate_account", "phonefactor://other", "phonefactor://user@activate_account",
                      "phonefactor://activate_account/unexpected", "https://example.invalid/authenticatorApp/activateAccount"] {
            XCTAssertThrowsError(try MFAPlaywright.registrationURL(from: "\(other)?\(query)"))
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

    @MainActor
    func testEmbeddedSafariRequiresExplicitTransportSecurityAndExactLoginHost() {
        let host = "login.microsoftonline.com"
        for address in ["https://\(host)/common", "Secure, \(host)", "\(host), secure"] {
            XCTAssertTrue(MFASafariScreen.matchesEmbeddedAddress(address, host: host))
        }
        for address in [host, "http://\(host)", "Secure, other.example", "https://\(host).example",
                        "https://\(host)@example.invalid", "https://\(host):8080", "Not secure, \(host)"] {
            XCTAssertFalse(MFASafariScreen.matchesEmbeddedAddress(address, host: host))
        }
    }

    @MainActor
    func testEnrollmentDestinationExcludesIntermediateSignInScreens() {
        let destination = EntraMFAAccountRegistrationTests.enrollmentDestination
        for label in ["Security info", "Add sign-in method", "Scan the QR code to add your account"] {
            XCTAssertTrue(destination.evaluate(with: ["label": label]))
        }
        for label in ["Stay signed in?", "Enter password", "Sign in with Microsoft Authenticator", "Sign in failed"] {
            XCTAssertFalse(destination.evaluate(with: ["label": label]))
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
    func testDeletionRequiresFocusedEnabledAccountFieldWithoutReadingSecureValue() {
        let prompt = MFASignInScreen.focusedDeletionPasswordPredicate(username: "test@example.com")
        let label = "Enter the password for TEST@example.com"
        XCTAssertTrue(prompt.evaluate(with: ["label": label, "hasKeyboardFocus": true, "enabled": true]))
        XCTAssertFalse(prompt.evaluate(with: ["label": label, "hasKeyboardFocus": false, "enabled": true]))
        XCTAssertFalse(prompt.evaluate(with: ["label": label, "hasKeyboardFocus": true, "enabled": false]))
        XCTAssertFalse(prompt.evaluate(with: ["label": "Enter the password for other@example.com", "hasKeyboardFocus": true, "enabled": true]))
    }

    @MainActor
    func testDeletionPasswordPromptMatchesOnlyConfiguredAccount() {
        let prompt = MFASignInScreen.deletionPasswordPredicate(username: "test@example.com")
        XCTAssertTrue(prompt.evaluate(with: ["label": "Enter the password for TEST@example.com"]))
        XCTAssertFalse(prompt.evaluate(with: ["label": "Enter the password for other@example.com"]))
        XCTAssertFalse(prompt.evaluate(with: ["label": "Enter number"]))
    }
}
