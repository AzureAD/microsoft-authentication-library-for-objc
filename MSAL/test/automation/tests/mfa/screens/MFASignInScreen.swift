// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import XCTest

@MainActor
struct MFASignInScreen {
    private static let portalHost = "entra.microsoft.com"
    private static let portalAddress = "https://\(portalHost)/"
    private static let loginHost = "login.microsoftonline.com"
    static let expectedHosts = [portalHost, loginHost]
    private static let usernameLabel = "Enter your email, phone, or Skype."
    private static let safariViewService = "com.apple.SafariViewService"
    private static let passwordPrompt = "Enter the password for "
    private static let keyboardFocus = NSPredicate(format: "hasKeyboardFocus == YES")
    private static let submitKey = "\n"
    private static let approvalHeadings = ["Approve sign in request", "Approve sign-in request"]
    private static let enrollmentApprovalHeadings = approvalHeadings + ["Let's try it out"]
    private static let enrollmentApprovalTitle = "try it out"
    private static let enrollmentApprovalInstruction = "Enter the number shown in the app"
    static var enrollmentApprovalPredicate: NSPredicate {
        NSPredicate(format: "label IN %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                    enrollmentApprovalHeadings, enrollmentApprovalTitle, enrollmentApprovalInstruction)
    }
    private static let verificationFailure = "trouble verifying your account"
    private static let authenticatorOption = "Approve a request on my Microsoft Authenticator app"
    private static let portalTitle = "Microsoft Entra admin center"
    private static let staySignedIn = "Stay signed in?"
    private static let declineStaySignedIn = "No"
    private static let numberMatchingPattern = "^\\s*[0-9]{2}\\s*$"
    private static let enrollmentPollingInterval: TimeInterval = 0.5
    let safari: MFASafariScreen

    static func deletionPasswordPredicate(username: String) -> NSPredicate {
        NSPredicate(format: "label ==[c] %@", passwordPrompt + username)
    }

    static func focusedDeletionPasswordPredicate(username: String) -> NSPredicate {
        NSCompoundPredicate(andPredicateWithSubpredicates: [
            deletionPasswordPredicate(username: username), keyboardFocus, NSPredicate(format: "enabled == YES")
        ])
    }

    func signInToDeletion(account: MFATestAccount, in sample: XCUIApplication, result: XCUIElement) throws {
        // SFSafariViewController may expose only a RemoteViewBridge in the sample's accessibility tree.
        let service = XCUIApplication(bundleIdentifier: Self.safariViewService)
        let passwordPrompt = Self.deletionPasswordPredicate(username: account.username)
        let challenge = MFAChallengeScreen()
        var enteredUsername = false
        var submittedPasswordField: XCUIElement?
        var sawApproval = false
        var end = Date().addingTimeInterval(MFAE2ETestCase.Timeout.authentication)
        while Date() < end {
            if result.exists { return }
            if challenge.hideNumberPromptIfVisible() { sawApproval = true }
            // The sample can expose the web form without exposing Safari's address controls.
            for browser in [service, sample] {
                if browser === service && service.state == .notRunning { continue }
                let web = browser.webViews
                if submittedPasswordField == nil && !sawApproval {
                    let password = browser.secureTextFields.matching(passwordPrompt).firstMatch
                    if password.exists && password.isHittable {
                        password.tap()
                        let focused = browser.secureTextFields.matching(Self.focusedDeletionPasswordPredicate(username: account.username)).firstMatch
                        guard focused.waitForExistence(timeout: MFAE2ETestCase.Timeout.page), focused.isHittable else {
                            throw SignInError.passwordFocusUnavailable
                        }
                        // Embedded Safari may hide the secure value. Verify progress from the next screen instead.
                        try MFASafariScreen.verifyEmbeddedAddress(in: browser, above: focused.frame, host: Self.loginHost)
                        focused.typeText(account.password + Self.submitKey)
                        submittedPasswordField = password
                        end = Date().addingTimeInterval(MFAE2ETestCase.Timeout.authentication)
                        break
                    }
                    let username = web.textFields[Self.usernameLabel]
                    if !enteredUsername && username.exists && username.isHittable {
                        username.tap()
                        try MFASafariScreen.verifyEmbeddedAddress(in: browser, above: username.frame, host: Self.loginHost)
                        username.typeText(account.username + Self.submitKey)
                        enteredUsername = true
                        break
                    }
                }
                let heading = web.descendants(matching: .any).matching(Self.enrollmentApprovalPredicate).firstMatch
                guard heading.exists else { continue }
                sawApproval = true
                let numbers = web.staticTexts.matching(NSPredicate(format: "label MATCHES %@", Self.numberMatchingPattern))
                guard numbers.count == 1 else { continue }
                let number = numbers.firstMatch.label.trimmingCharacters(in: .whitespacesAndNewlines)
                challenge.completePresentedNumberMatching(number)
                return
            }
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(value: false), object: sample)],
                               timeout: Self.enrollmentPollingInterval)
        }
        if sawApproval { throw SignInError.numberMatchingChallengeUnavailable }
        guard let submittedPasswordField else { throw SignInError.signInFieldUnavailable }
        if submittedPasswordField.exists { throw SignInError.passwordPageStillVisible }
        throw SignInError.approvalPromptUnavailable
    }

    private func dismissStaySignedInIfNeeded() throws -> Bool {
        let web = safari.app.webViews
        let prompt = web.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", Self.staySignedIn)).firstMatch
        guard prompt.exists else { return false }
        let decline = web.buttons[Self.declineStaySignedIn]
        guard safari.waitUntilHittable(decline, timeout: MFAE2ETestCase.Timeout.page) else {
            throw SignInError.staySignedInPromptUnavailable
        }
        try safari.verifyAddress(expectedHosts: [Self.loginHost])
        guard prompt.exists, decline.isHittable else { throw SignInError.staySignedInPromptUnavailable }
        decline.tap()
        guard prompt.waitForNonExistence(timeout: MFAE2ETestCase.Timeout.page) else {
            throw SignInError.staySignedInPromptUnavailable
        }
        return true
    }

    func signInToEnrollment(account: MFATestAccount, destination: XCUIElement) throws {
        let app = safari.app
        let end = Date().addingTimeInterval(MFAE2ETestCase.Timeout.authentication)
        let username = app.textFields[Self.usernameLabel]
        let password = app.secureTextFields.firstMatch
        var enteredUsername = false
        var enteredPassword = false
        while Date() < end {
            if try dismissStaySignedInIfNeeded() { continue }
            if destination.exists && !username.exists && !password.exists { return }
            if username.exists && username.isHittable && !enteredUsername {
                try safari.verifyAddress(expectedHosts: [Self.loginHost])
                username.tap()
                username.typeText(account.username + Self.submitKey)
                enteredUsername = true
            } else if password.exists && password.isHittable && !enteredPassword {
                try safari.verifyAddress(expectedHosts: [Self.loginHost])
                let focused = app.secureTextFields.matching(Self.keyboardFocus).firstMatch
                if !focused.exists { password.tap() }
                password.typeText(account.password + Self.submitKey)
                enteredPassword = true
            } else {
                _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(value: false), object: app)],
                                   timeout: Self.enrollmentPollingInterval)
            }
        }
        throw SignInError.enrollmentSignInTimedOut
    }

    func openPortalAndWaitForApprovalPrompt(account: MFATestAccount) throws {
        try safari.navigateInPrivateTab(to: XCTUnwrap(URL(string: Self.portalAddress)))
        let username = safari.app.textFields[Self.usernameLabel]
        try enterAndSubmit(account.username, in: username)
        let password = safari.app.secureTextFields.firstMatch
        try enterAndSubmit(account.password, in: password, preserveFocus: true)

        let outcome = NSPredicate(format: "label IN %@ OR label CONTAINS[c] %@", Self.approvalHeadings, Self.verificationFailure)
        let message = safari.app.descendants(matching: .any).matching(outcome).firstMatch
        guard message.waitForExistence(timeout: MFAE2ETestCase.Timeout.authentication) else {
            throw SignInError.approvalPromptUnavailable
        }
        if Self.approvalHeadings.contains(message.label) { return }

        let resend = safari.app.buttons[Self.authenticatorOption]
        guard safari.waitUntilHittable(resend, timeout: MFAE2ETestCase.Timeout.page) else {
            throw SignInError.entraAccountVerificationFailed
        }
        try safari.verifyAddress(expectedHosts: [Self.loginHost])
        let prompt = safari.app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", Self.approvalHeadings)).firstMatch
        if prompt.exists { return }
        guard message.exists, message.label.localizedCaseInsensitiveContains(Self.verificationFailure), resend.isHittable else {
            throw SignInError.entraAccountVerificationFailed
        }
        resend.tap()
        guard prompt.waitForExistence(timeout: MFAE2ETestCase.Timeout.authentication) else {
            throw SignInError.approvalPromptUnavailableAfterResend
        }
    }

    func readNumberMatchingChallenge() throws -> String {
        try safari.verifyAddress(expectedHosts: [Self.loginHost])
        let number = safari.app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", Self.numberMatchingPattern))
        guard number.firstMatch.waitForExistence(timeout: MFAE2ETestCase.Timeout.authentication) else {
            throw SignInError.numberMatchingChallengeUnavailable
        }
        let values = Set(number.allElementsBoundByIndex.compactMap { element -> String? in
            let label = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return label.range(of: Self.numberMatchingPattern, options: .regularExpression) != nil ? label : nil
        })
        guard values.count == 1, let value = values.first else {
            throw SignInError.numberMatchingChallengeAmbiguous
        }
        return value
    }

    private func enterAndSubmit(_ text: String, in field: XCUIElement, preserveFocus: Bool = false) throws {
        let timeout = MFAE2ETestCase.Timeout.page
        guard safari.waitUntilHittable(field, timeout: timeout) else {
            throw SignInError.signInFieldUnavailable
        }
        try safari.verifyAddress(expectedHosts: [Self.loginHost])
        guard field.exists && field.isHittable else {
            throw SignInError.formUnavailableAfterAddressCheck
        }
        let focusedPassword = safari.app.secureTextFields.matching(Self.keyboardFocus).firstMatch
        if !preserveFocus || !focusedPassword.exists {
            field.tap()
        }
        field.typeText(text + Self.submitKey)
    }

    private enum SignInError: Error {
        case approvalPromptUnavailable
        case approvalPromptUnavailableAfterResend
        case entraAccountVerificationFailed
        case signInFieldUnavailable
        case enrollmentSignInTimedOut
        case staySignedInPromptUnavailable
        case portalUnavailable
        case passwordFocusUnavailable
        case passwordPageStillVisible
        case formUnavailableAfterAddressCheck
        case numberMatchingChallengeUnavailable
        case numberMatchingChallengeAmbiguous
    }

    func verifyPortalOpened() throws {
        try safari.resume()
        let title = NSPredicate(format: "label CONTAINS[c] %@", Self.portalTitle)
        let portal = safari.app.descendants(matching: .any).matching(title).firstMatch
        let end = Date().addingTimeInterval(MFAE2ETestCase.Timeout.authentication)
        while Date() < end {
            if try dismissStaySignedInIfNeeded() { continue }
            if portal.exists {
                try safari.verifyAddress(expectedHosts: [Self.portalHost])
                return
            }
            _ = portal.waitForExistence(timeout: Self.enrollmentPollingInterval)
        }
        throw SignInError.portalUnavailable
    }
}
