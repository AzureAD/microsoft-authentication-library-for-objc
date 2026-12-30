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

    func testRegistrationLinksRequireOneNonemptyCodeAndURL() {
        let routes = ["phonefactor://activate_account?", "https://login.microsoftonline.com/authenticatorApp/activateAccount?accountType=mfa&"]
        for route in routes {
            for query in ["code=a", "url=b", "code=&url=b", "code=a&url=", "code&url=b", "code=a&url",
                          "code=a&url=b&code=a", "code=a&url=b&url=b", "code=a&url=b&code", "code=a&url=b&url="] {
                XCTAssertThrowsError(try MFAPlaywright.registrationURL(from: route + query))
            }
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
        for address in ["https://\(host)/common", "Secure, \(host)", "\(host), secure", "\(host), Secure", "Secure Connection, \(host)"] {
            XCTAssertTrue(MFASafariScreen.matchesEmbeddedAddress(address, host: host))
        }
        for address in [host, "http://\(host)", "Secure, other.example", "https://\(host).example",
                        "https://\(host)@example.invalid", "https://\(host):8080", "Not secure, \(host)"] {
            XCTAssertFalse(MFASafariScreen.matchesEmbeddedAddress(address, host: host))
        }
    }

    @MainActor
    func testEmbeddedSafariMultipleDoneButtonsOnlyMatchTitleAboveInput() {
        let done = CGRect(x: 8, y: 74, width: 60, height: 44)
        let accessory = done.offsetBy(dx: 0, dy: 500)
        let buttons = [accessory, done]
        let title = CGRect(x: 96, y: 84, width: 220, height: 24)
        let input = CGRect(x: 24, y: 300, width: 320, height: 40)
        let lock = CGRect(x: 74, y: 88, width: 14, height: 16)

        XCTAssertTrue(MFASafariScreen.isEmbeddedTitleFrame(title, beside: buttons, above: input))
        XCTAssertTrue(MFASafariScreen.isEmbeddedTitleFrame(title, beside: [done, done], above: input))
        XCTAssertFalse(MFASafariScreen.isEmbeddedTitleFrame(title.offsetBy(dx: 0, dy: 100), beside: buttons, above: input))
        XCTAssertFalse(MFASafariScreen.isEmbeddedTitleFrame(title.offsetBy(dx: 0, dy: 500), beside: buttons, above: input))
        XCTAssertTrue(MFASafariScreen.isEmbeddedLockFrame(lock, before: title, beside: buttons))
        XCTAssertFalse(MFASafariScreen.isEmbeddedLockFrame(lock.offsetBy(dx: 0, dy: 500), before: title, beside: buttons))
    }

    @MainActor
    func testEmbeddedSafariTitleRequiresMatchingHostAndSecureEvidence() {
        let host = "login.microsoftonline.com"
        func matches(_ label: String, _ value: String, secureIcon: Bool = false) -> Bool {
            MFASafariScreen.matchesEmbeddedTitle(label: MFASafariScreen.embeddedPart(label, host: host),
                                                 value: MFASafariScreen.embeddedPart(value, host: host),
                                                 secureIcon: secureIcon)
        }

        XCTAssertTrue(matches(host, "Secure"))
        XCTAssertTrue(matches(host, "Secure Connection"))
        XCTAssertTrue(matches(host, "", secureIcon: true))
        XCTAssertTrue(matches("Secure, \(host)", ""))
        XCTAssertTrue(matches("Address", "https://\(host)/"))
        XCTAssertTrue(matches("Address", "\u{200E}\(host)\u{200E}, secure"))
        XCTAssertTrue(matches("Address", "secure and validated, \u{200E}\(host)\u{200E}"))
        XCTAssertTrue(matches("Address", "\(host),\u{00A0}secure and validated"))
        XCTAssertFalse(matches("Address", "\u{200E}\(host)\u{200E}, not secure"))
        XCTAssertFalse(matches("Address", "\(host).example, secure and validated"))
        XCTAssertFalse(matches("Address", "\(host), secure, not secure"))
        XCTAssertFalse(matches("Address", "\(host), secure and validated,"))
        XCTAssertFalse(matches(host, ""))
        XCTAssertFalse(matches(host, "Not secure", secureIcon: true))
        XCTAssertFalse(matches(host, "https://other.example", secureIcon: true))
        XCTAssertFalse(matches("\(host).example", "Secure", secureIcon: true))
        XCTAssertFalse(matches("Not secure, \(host)", "Secure"))
        XCTAssertFalse(matches("Address", "Secure", secureIcon: true))
    }

    @MainActor
    func testNotificationPermissionOnlyMatchesTheSampleNotificationRequest() {
        let title = MFAChallengeScreen.notificationPermissionTitle
        XCTAssertTrue(title.evaluate(with: ["label": "“MFA Sample” Would Like to Send You Notifications"]))
        XCTAssertFalse(title.evaluate(with: ["label": "“Other App” Would Like to Send You Notifications"]))
        XCTAssertFalse(title.evaluate(with: ["label": "“MFA Sample” Would Like to Access the Camera"]))
    }

    @MainActor
    func testEnrollmentDestinationExcludesIntermediateSignInScreens() {
        let destination = EntraMFAAccountRegistrationTests.enrollmentDestination
        for label in ["Security info", "Add sign-in method", "Scan the QR code", "Scan the QR code to add your account",
                      "Keep your account secure", "Let's keep your account secure", "Let\u{2019}s keep your account secure"] {
            XCTAssertTrue(destination.evaluate(with: ["label": label]))
        }
        for label in ["Stay signed in?", "Enter password", "Sign in with Microsoft Authenticator", "Sign in failed", "Next"] {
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
