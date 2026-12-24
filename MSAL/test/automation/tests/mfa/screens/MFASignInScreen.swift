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
    private static let numberMatchingPattern = "^\\s*[0-9]{2}\\s*$"
    private static let enrollmentPollingInterval: TimeInterval = 0.5
    let safari: MFASafariScreen

    func signInToEnrollment(account: MFATestAccount, in app: XCUIApplication, expectedHosts: [String]) throws {
        let end = Date().addingTimeInterval(MFAE2ETestCase.Timeout.authentication)
        let username = app.textFields[Self.usernameLabel]
        let password = app.secureTextFields.firstMatch
        let otherOutcomes = NSPredicate(format:
            "label CONTAINS[c] 'security info' OR label CONTAINS[c] 'keep your account secure' OR label CONTAINS[c] 'authenticator' OR identifier IN %@",
            ["mfa.emptyState", "mfa.deletionError"])
        let outcome = app.descendants(matching: .any).matching(NSCompoundPredicate(orPredicateWithSubpredicates:
            [otherOutcomes, Self.enrollmentApprovalPredicate])).firstMatch
        var enteredUsername = false
        var enteredPassword = false
        while Date() < end {
            if outcome.exists && (enteredPassword || !username.exists && !password.exists) { return }
            if username.exists && username.isHittable && !enteredUsername {
                if app == safari.app { try safari.verifyAddress(expectedHosts: expectedHosts) }
                username.tap()
                username.typeText(account.username + Self.submitKey)
                enteredUsername = true
            } else if password.exists && password.isHittable && !enteredPassword {
                if app == safari.app { try safari.verifyAddress(expectedHosts: expectedHosts) }
                let focused = app.secureTextFields.matching(NSPredicate(format: "hasKeyboardFocus == YES")).firstMatch
                if !focused.exists { password.tap() }
                password.typeText(account.password + Self.submitKey)
                enteredPassword = true
            } else {
                _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(value: false), object: app)],
                                   timeout: Self.enrollmentPollingInterval)
            }
        }
        if !enteredUsername && !enteredPassword && !outcome.exists {
            throw SignInError.signInFieldUnavailable
        }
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
        let focusedPassword = safari.app.secureTextFields.matching(NSPredicate(format: "hasKeyboardFocus == YES")).firstMatch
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
        case formUnavailableAfterAddressCheck
        case numberMatchingChallengeUnavailable
        case numberMatchingChallengeAmbiguous
    }

    func verifyPortalOpened() throws {
        try safari.resume()
        let title = NSPredicate(format: "label CONTAINS[c] %@", Self.portalTitle)
        let portal = safari.app.descendants(matching: .any).matching(title).firstMatch
        XCTAssertTrue(portal.waitForExistence(timeout: MFAE2ETestCase.Timeout.authentication),
                      "Safari did not reach the Microsoft Entra admin center after approval.")
    }
}
