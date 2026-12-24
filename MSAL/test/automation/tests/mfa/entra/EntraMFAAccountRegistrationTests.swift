// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import Network
import UIKit
import XCTest

final class EntraMFAAccountRegistrationTests: MFAE2ETestCase {
    private static let enrollmentTimeout: TimeInterval = 300
    private static let enrollmentHost = "mysignins.microsoft.com"
    private static let confirmation = "Authenticator Added"
    private static let nextButton = "Next"
    private static let backButton = "Back"
    @MainActor private static let expiredSession = NSPredicate(
        format: "label CONTAINS[c] %@", "The session has expired. Please choose \"Back\" and try again."
    )
    private static let emptyState = "mfa.emptyState"
    private static let registrationRow = "mfa.registrationRow"
    private static let delete = "mfa.deleteRegistration"
    private static let deletionFailure = "mfa.deletionError"
    private static let enrollmentAddress = "https://mysignins.microsoft.com/security-info"
    private static let loginHost = "login.microsoftonline.com"
    private static let securityInfoHosts = [enrollmentHost, "entra.microsoft.com", loginHost]
    static let activationHost = "mobileappcommunicator.auth.microsoft.com"
    private static let numberPattern = "^[0-9]{2}$"
    private static let activationCodePattern = "^[0-9]{6,12}$"
    private static let activationCodeLabelPattern = "^Code:[[:space:]]*[0-9]{6,12}$"
    private static let activationScheme = "https"
    private static let activationAddressPrefix = "\(activationScheme)://"
    private static let qrHeading = "Scan the QR code to add your account"
    private static let manualHeading = "Enter the following into Microsoft Authenticator"
    private static let maximumMethodRowLength = 200
    private static let pollingInterval: TimeInterval = 0.5
    private static let registrationAlert = "Add account from QR code?"
    private enum RegistrationFlow {
        case safari
        case chromium(MFAPlaywright)
        case chromiumQR(MFAPlaywright)
    }

    @MainActor
    func testMFARegistrationMacChromium() throws {
        let account = try loadTestAccount()
        let browser = try playwrightBrowser()
        defer { browser.close() }
        try resetAndRegister(account: account, flow: .chromium(browser))
    }

    @MainActor
    func testMFARegistrationQRCodeMacChromium() throws {
        #if DEBUG && targetEnvironment(simulator)
        let account = try loadTestAccount()
        let browser = try playwrightBrowser()
        defer { browser.close() }
        try resetAndRegister(account: account, flow: .chromiumQR(browser))
        #else
        throw XCTSkip("QR registration requires a Debug simulator build.")
        #endif
    }

    @MainActor
    func testMFARegistrationSameDeviceSafari() throws {
        try resetAndRegister(account: loadTestAccount(), flow: .safari)
    }

    @MainActor
    private func resetAndRegister(account: MFATestAccount, flow: RegistrationFlow) throws {
        let sample = XCUIApplication()
        let safari = MFASafariScreen()
        let signIn = MFASignInScreen(safari: safari)
        let challenge = MFAChallengeScreen()
        let rows = sample.descendants(matching: .any).matching(identifier: Self.registrationRow)
        sample.launch()

        try XCTContext.runActivity(named: "Reset only the configured test account through the real SDK deletion flow") { _ in
            _ = try deleteIfPresent(account: account, in: sample, rows: rows, signIn: signIn)
        }

        try registerMethod(account: account, in: sample, rows: rows, safari: safari, signIn: signIn, challenge: challenge, flow: flow)
    }

    @MainActor
    func testMFADeletion() throws {
        let account = try loadTestAccount()
        let sample = XCUIApplication()
        let safari = MFASafariScreen()
        let signIn = MFASignInScreen(safari: safari)
        let challenge = MFAChallengeScreen()
        let rows = sample.descendants(matching: .any).matching(identifier: Self.registrationRow)
        sample.launch()

        try XCTContext.runActivity(named: "Ensure the configured test account is registered before deleting it") { _ in
            let known = registrationState(in: sample)
            XCTAssertTrue(known.waitForExistence(timeout: Timeout.application), "The sample did not restore registrations.")
            if sample.descendants(matching: .any)[Self.emptyState].exists {
                try registerMethod(account: account, in: sample, rows: rows, safari: safari, signIn: signIn, challenge: challenge)
            }
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Timeout.application))
            verifyAccount(rows, username: account.username)
        }

        try XCTContext.runActivity(named: "Delete the method from the sample through real sign-in and Graph") { _ in
            let deleted = try deleteIfPresent(account: account, in: sample, rows: rows, signIn: signIn)
            XCTAssertTrue(deleted, "The sample did not find the configured registration to delete.")
        }

        try XCTContext.runActivity(named: "Verify deletion persists after relaunching the sample") { _ in
            sample.launch()
            let empty = sample.descendants(matching: .any)[Self.emptyState]
            XCTAssertTrue(empty.waitForExistence(timeout: Timeout.application), "The deleted registration reappeared after relaunch.")
            XCTAssertFalse(rows.firstMatch.exists, "The deleted registration is still listed.")
            XCTAssertFalse(sample.staticTexts[Self.deletionFailure].exists, "The sample reported a deletion failure.")
        }
    }

    @MainActor
    private func deleteIfPresent(account: MFATestAccount, in sample: XCUIApplication, rows: XCUIElementQuery,
                                 signIn: MFASignInScreen) throws -> Bool {
        let known = registrationState(in: sample)
        XCTAssertTrue(known.waitForExistence(timeout: Timeout.application), "The sample did not restore registrations.")
        let empty = sample.descendants(matching: .any)[Self.emptyState]
        if empty.exists { return false }
        XCTAssertEqual(rows.count, 1, "Use a dedicated simulator containing only the configured test account.")
        verifyAccount(rows, username: account.username)
        let delete = sample.buttons[Self.delete]
        XCTAssertTrue(delete.waitForExistence(timeout: Timeout.page))
        delete.tap()
        let confirm = sample.buttons["Delete registration"]
        XCTAssertTrue(confirm.waitForExistence(timeout: Timeout.page))
        confirm.tap()
        let failure = sample.staticTexts[Self.deletionFailure]
        let result = sample.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR identifier == %@",
                                                                            Self.emptyState, Self.deletionFailure)).firstMatch
        try signIn.signInToDeletion(account: account, in: sample, result: result)
        XCTAssertTrue(result.waitForExistence(timeout: Timeout.authentication), "The server-backed deletion did not finish.")
        XCTAssertFalse(failure.exists, "The sample reported a deletion failure.")
        XCTAssertTrue(empty.exists, "The sample did not remove the registration after deletion.")
        return true
    }

    @MainActor
    private func registrationState(in sample: XCUIApplication) -> XCUIElement {
        sample.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR identifier == %@",
                                                                 Self.emptyState, Self.registrationRow)).firstMatch
    }

    @MainActor
    private func registerMethod(account: MFATestAccount, in sample: XCUIApplication, rows: XCUIElementQuery,
                                safari: MFASafariScreen, signIn: MFASignInScreen, challenge: MFAChallengeScreen,
                                flow: RegistrationFlow = .safari) throws {
        try XCTContext.runActivity(named: "Open real Entra security info and automate registration") { _ in
            switch flow {
            case .chromiumQR(let browser):
                try openRegistrationLink(browser.startQRRegistration(), in: sample)
            case .chromium(let browser):
                try enterRegistration(browser.startRegistration(), in: sample)
            case .safari:
                try safari.openPrivateTab()
                addTeardownBlock { try await safari.closePrivateTab(expectedHosts: Self.securityInfoHosts) }
                try safari.navigateInPrivateTab(to: XCTUnwrap(URL(string: Self.enrollmentAddress)))
                try signIn.signInToEnrollment(account: account, expectedHosts: Self.securityInfoHosts)
                try enterRegistration(openRegistration(in: safari.app), in: sample)
            }
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Timeout.authentication),
                          "The sample did not display a confirmed registration.")
            verifyAccount(rows, username: account.username)
            switch flow {
            case .chromium(let browser), .chromiumQR(let browser):
                if let number = try browser.advanceRegistration() {
                    challenge.completeNumberMatching(number)
                    try browser.verifyApproval()
                } else if case .chromiumQR = flow {
                    throw RegistrationError.numberUnavailable
                }
            case .safari:
                try safari.resume()
                try advanceEnrollment(in: safari, account: account, signIn: signIn, challenge: challenge)
            }
        }

        try XCTContext.runActivity(named: "Verify real Entra confirmation and registration persistence") { _ in
            if case .safari = flow {
                try safari.resume()
                let confirmation = safari.app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label ==[c] %@", Self.confirmation)).firstMatch
                XCTAssertTrue(confirmation.waitForExistence(timeout: Self.enrollmentTimeout),
                              "Entra did not confirm registration.")
                try safari.verifyAddress(expectedHosts: Self.securityInfoHosts)
            }
            sample.launch()
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: Timeout.application))
            verifyAccount(rows, username: account.username)
            if case .chromiumQR = flow {
                XCTAssertFalse(sample.alerts[Self.registrationAlert].exists, "The QR link was replayed on relaunch.")
            }
        }
    }

    @MainActor
    private func openRegistrationLink(_ link: URL, in sample: XCUIApplication) throws {
        let confirmation = sample.alerts[Self.registrationAlert].buttons["Add account"]
        if link.scheme?.lowercased() == "https" {
            try XCTContext.runActivity(named: "Simulate Universal Link delivery to the sample (no iOS association check)") { _ in
                #if DEBUG && targetEnvironment(simulator)
                let handoff = try MFARegistrationLinkHandoff(link: link)
                defer { handoff.stop() }
                let originalEnvironment = sample.launchEnvironment
                defer { sample.launchEnvironment = originalEnvironment }
                let port = try handoff.start()
                sample.launchEnvironment["MSAL_MFA_TEST_LINK_PORT"] = String(port.rawValue)
                sample.launchEnvironment["MSAL_MFA_TEST_LINK_NONCE"] = handoff.nonce
                sample.launch()
                guard XCTWaiter.wait(for: [handoff.sent], timeout: Timeout.application) == .completed else {
                    throw RegistrationError.controlUnavailable("The sample did not complete the loopback QR handoff.")
                }
                guard confirmation.waitForExistence(timeout: Timeout.page) else {
                    throw RegistrationError.controlUnavailable("The QR link was sent but the sample did not present Add account.")
                }
                #else
                throw XCTSkip("Simulated Universal Links require a Debug simulator build.")
                #endif
            }
        } else {
            try XCTContext.runActivity(named: "Open the custom QR scheme through iOS") { _ in
                sample.terminate()
                let opened = expectation(description: "iOS accepted the registration link")
                UIApplication.shared.open(link, options: [:]) { success in
                    XCTAssertTrue(success, "iOS could not route the registration scheme.")
                    opened.fulfill()
                }
                wait(for: [opened], timeout: Timeout.application)
                guard sample.wait(for: .runningForeground, timeout: Timeout.application) else {
                    throw RegistrationError.controlUnavailable("The QR link did not launch the sample.")
                }
            }
        }
        try tap(confirmation, in: sample, message: "The sample did not recognize the registration link.")
    }

    @MainActor
    private func openRegistration(in app: XCUIApplication) throws -> (url: String, code: String) {
        let end = Date().addingTimeInterval(Self.enrollmentTimeout)
        let add = element(in: app, matching: "Add sign-in method")
        let picker = app.descendants(matching: .any).matching(NSPredicate(format:
            "label BEGINSWITH[c] 'Choose a method' OR label BEGINSWITH[c] 'Select a method'")).firstMatch
        let method = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@",
                                                       "Microsoft Authenticator", "Authenticator app")).firstMatch
        let next = app.buttons[Self.nextButton]
        let other = app.descendants(matching: .any).matching(NSPredicate(format:
            "label BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@",
            "Set up a different authenticator app", "I want to use a different authenticator app")).firstMatch
        let showQR = element(in: app, matching: "Show QR code")
        let cannotScan = app.descendants(matching: .any).matching(NSPredicate(format:
            "elementType IN %@ AND label CONTAINS[c] 'scan the QR code?'",
            [XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.link.rawValue,
             XCUIElement.ElementType.staticText.rawValue])).firstMatch
        let qr = element(in: app, matching: Self.qrHeading)
        let manual = element(in: app, matching: Self.manualHeading)
        var selected = false
        var opened = false
        var handledOther = false
        var resetRemote = false
        var openedPicker = false
        var handledCannotScan = false
        while Date() < end {
            if let registration = registrationDetails(in: app) { return registration }
            if add.exists && !resetRemote && resetExistingMethod(in: app) { resetRemote = true }
            if cannotScan.exists && !handledCannotScan {
                try tap(cannotScan, in: app, message: "The QR fallback link is unavailable.")
                handledCannotScan = true
            } else if qr.exists || cannotScan.exists || manual.exists {
                _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(value: false), object: app)],
                                   timeout: Self.pollingInterval)
            } else if other.exists && other.isHittable && !handledOther {
                other.tap()
                handledOther = true
            } else if showQR.exists && showQR.isHittable {
                showQR.tap()
            } else if next.exists && next.isHittable {
                next.tap()
            } else if !selected && method.exists && method.isHittable {
                method.tap()
                selected = true
            } else if !openedPicker && picker.exists && picker.isHittable {
                picker.tap()
                openedPicker = true
            } else if !opened && add.exists && add.isHittable {
                add.tap()
                opened = true
            } else {
                _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(value: false), object: app)],
                                   timeout: Self.pollingInterval)
            }
        }
        throw RegistrationError.activationUnavailable
    }

    @MainActor
    private func resetExistingMethod(in app: XCUIApplication) -> Bool {
        let row = app.descendants(matching: .any).matching(NSPredicate(format:
            "label CONTAINS[c] 'Microsoft Authenticator' AND label CONTAINS[c] 'Delete' AND elementType IN %@",
            [XCUIElement.ElementType.cell.rawValue, XCUIElement.ElementType.other.rawValue, XCUIElement.ElementType.group.rawValue])).firstMatch
        guard row.exists, row.label.count < Self.maximumMethodRowLength else { return false }
        let delete = row.descendants(matching: .button).matching(NSPredicate(format:
            "label ==[c] 'Delete' OR label ==[c] 'Delete Microsoft Authenticator'")).firstMatch
        guard delete.exists && delete.isHittable else { return false }
        delete.tap()
        let confirmation = app.buttons.matching(NSPredicate(format: "label ==[c] 'Delete' OR label ==[c] 'Yes'")).firstMatch
        if confirmation.waitForExistence(timeout: Timeout.page), confirmation.isHittable { confirmation.tap() }
        return row.waitForNonExistence(timeout: Timeout.authentication)
    }

    @MainActor
    private func registrationDetails(in app: XCUIApplication) -> (url: String, code: String)? {
        let address = app.descendants(matching: .any).matching(NSPredicate(format:
            "elementType IN %@ AND label CONTAINS[c] %@",
            [XCUIElement.ElementType.staticText.rawValue, XCUIElement.ElementType.link.rawValue], Self.activationHost)).firstMatch
        guard address.waitForExistence(timeout: Self.pollingInterval) else { return nil }
        let value = address.value as? String
        let label = address.label
        let endpoint = [value, label].compactMap { $0 }.compactMap { Self.activationURL(from: $0) }.first
        guard let endpoint else { return nil }

        let code = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@ OR label MATCHES %@",
                                                        Self.activationCodePattern, Self.activationCodeLabelPattern)).firstMatch
        if code.exists, let value = Self.activationCode(from: code.label) { return (endpoint, value) }
        let labelCode = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Code' OR label ==[c] 'Code:'")).firstMatch
        guard labelCode.exists else { return nil }
        let following = labelCode.value as? String
        guard let following, let value = Self.activationCode(from: following) else { return nil }
        return (endpoint, value)
    }

    static func activationURL(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [trimmed] + (trimmed.range(of: activationAddressPrefix).map {
            [String(trimmed[$0.lowerBound...])]
        } ?? [])
        for candidate in candidates {
            if let components = URLComponents(string: candidate), components.scheme?.lowercased() == activationScheme,
               components.host?.lowercased() == activationHost, !components.path.isEmpty, components.path != "/" {
                return candidate
            }
        }
        return nil
    }

    static func activationCode(from label: String) -> String? {
        let value = label.hasPrefix("Code:") ? String(label.dropFirst("Code:".count)) : label
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: activationCodePattern, options: .regularExpression) == nil ? nil : trimmed
    }

    @MainActor
    private func enterRegistration(_ registration: (url: String, code: String), in sample: XCUIApplication) throws {
        sample.activate()
        let scanner = sample.buttons["mfa.openScanner"]
        try tap(scanner, in: sample, message: "The sample's QR action is unavailable.")
        let manual = element(in: sample, matching: "Enter code manually")
        try tap(manual, in: sample, message: "The sample's manual-entry action is unavailable.")
        let url = sample.textFields["mfa.activationURL"]
        XCTAssertTrue(url.waitForExistence(timeout: Timeout.page))
        url.tap()
        url.typeText(registration.url)
        let code = sample.secureTextFields["mfa.activationCode"]
        code.tap()
        code.typeText(registration.code)
        let finish = sample.buttons["mfa.finishManualEntry"]
        XCTAssertTrue(finish.wait(for: \.isEnabled, toEqual: true, timeout: Timeout.page))
        finish.tap()
    }

    @MainActor
    private func advanceEnrollment(in safari: MFASafariScreen, account: MFATestAccount,
                                   signIn: MFASignInScreen, challenge: MFAChallengeScreen) throws {
        let app = safari.app
        let page = app.descendants(matching: .any)
        let expired = page.matching(Self.expiredSession).firstMatch
        let heading = page.matching(MFASignInScreen.enrollmentApprovalPredicate).firstMatch
        let outcome = page.matching(NSCompoundPredicate(orPredicateWithSubpredicates: [
            Self.expiredSession, MFASignInScreen.enrollmentApprovalPredicate, NSPredicate(format: "label ==[c] %@", Self.confirmation)
        ])).firstMatch

        @MainActor
        func tapNextAndWait() throws {
            try tap(app.buttons[Self.nextButton], in: app, message: "The enrollment page did not provide Next.")
            try signIn.signInToEnrollment(account: account, expectedHosts: Self.securityInfoHosts)
            _ = outcome.waitForExistence(timeout: Timeout.authentication)
        }

        if !expired.exists { try tapNextAndWait() }
        if expired.exists {
            try safari.verifyAddress(expectedHosts: Self.securityInfoHosts)
            // Use the wizard's Back button, not Safari's history control.
            let back = app.webViews.buttons[Self.backButton]
            try tap(back, in: app, message: "The expired enrollment page did not provide Back.")
            guard expired.waitForNonExistence(timeout: Timeout.page) else { throw RegistrationError.enrollmentSessionExpired }
            try tapNextAndWait()
            if expired.exists { throw RegistrationError.enrollmentSessionExpired }
        }
        guard heading.exists else { return }
        let number = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", Self.numberPattern)).firstMatch
        guard number.waitForExistence(timeout: Timeout.page) else { throw RegistrationError.numberUnavailable }
        challenge.completeNumberMatching(number.label)
    }

    @MainActor
    private func element(in app: XCUIApplication, matching label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@ OR label BEGINSWITH[c] %@",
                                                             label, label)).firstMatch
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, message: String) throws {
        guard element.waitForExistence(timeout: Timeout.page) else { throw RegistrationError.controlUnavailable(message) }
        if !element.isHittable { app.swipeUp() }
        guard element.isHittable else { throw RegistrationError.controlUnavailable(message) }
        element.tap()
    }

    private enum RegistrationError: Error {
        case activationUnavailable
        case enrollmentSessionExpired
        case numberUnavailable
        case controlUnavailable(String)
    }

    @MainActor
    private func verifyAccount(_ rows: XCUIElementQuery, username: String) {
        XCTAssertEqual(rows.count, 1)
        let row = rows.firstMatch
        let account = row.staticTexts.matching(NSPredicate(format: "label ==[c] %@", username)).firstMatch
        XCTAssertTrue(account.exists || row.label.caseInsensitiveCompare(username) == .orderedSame,
                      "The registered account does not match the configured test account.")
    }

    #if DEBUG && targetEnvironment(simulator)
    final class MFARegistrationLinkHandoff {
        enum Failure: Error { case listenerUnavailable }

        let nonce = UUID().uuidString
        let sent = XCTestExpectation(description: "Sent the QR link to the sample")
        private let listener: NWListener
        private let queue = DispatchQueue(label: "com.microsoft.msal.tests.registrationLink")
        private var peer: NWConnection?

        init(link: URL) throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            listener = try NWListener(using: parameters)
            listener.newConnectionLimit = 1
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                listener.cancel()
                peer = connection
                connection.start(queue: queue)
                let expected = Data(nonce.utf8)
                connection.receive(minimumIncompleteLength: expected.count, maximumLength: expected.count) { [weak self] data, _, _, error in
                    guard error == nil, data == expected else { connection.cancel(); return }
                    connection.send(content: Data(link.absoluteString.utf8), contentContext: .finalMessage,
                                    completion: .contentProcessed { [weak self] error in
                        if error == nil { self?.sent.fulfill() }
                        connection.cancel()
                    })
                }
            }
        }

        func start() throws -> NWEndpoint.Port {
            let ready = XCTestExpectation(description: "Bound the QR listener to loopback")
            listener.stateUpdateHandler = { state in
                if case .ready = state { ready.fulfill() }
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + MFAE2ETestCase.Timeout.authentication) { [weak self] in
                self?.listener.cancel()
                self?.peer?.cancel()
            }
            guard XCTWaiter.wait(for: [ready], timeout: MFAE2ETestCase.Timeout.application) == .completed,
                  let port = listener.port else { throw Failure.listenerUnavailable }
            return port
        }

        func stop() {
            queue.sync {
                listener.cancel()
                peer?.cancel()
            }
        }
    }
    #endif
}
