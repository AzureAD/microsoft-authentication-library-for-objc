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
    private static let verificationFailure = "trouble verifying your account"
    private static let authenticatorOption = "Approve a request on my Microsoft Authenticator app"
    private static let portalTitle = "Microsoft Entra admin center"
    private static let numberMatchingPattern = "^\\s*[0-9]{2}\\s*$"
    let safari: MFASafariScreen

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
