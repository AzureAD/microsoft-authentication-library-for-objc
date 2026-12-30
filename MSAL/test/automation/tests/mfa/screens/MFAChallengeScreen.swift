// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import XCTest

@MainActor
struct MFAChallengeScreen {
    private enum Identifier {
        static let registration = "mfa.registrationRow"
        static let number = "mfa.challengeNumber"
        static let hide = "Hide for 3 seconds"
        static let approve = "Yes"
        static let notificationApp = "MFA Sample"
        static let allow = "Allow"
        static let notificationBundle = "com.microsoft.azureauthenticator"
        static let notificationBanner = "NotificationShortLookView"
        static let springboard = "com.apple.springboard"
    }

    private enum Gesture {
        static let center = 0.5
        static let end = 0.65
        static let press: TimeInterval = 0.1
    }

    private let sample = XCUIApplication()

    static var notificationPermissionTitle: NSPredicate {
        let app = Identifier.notificationApp
        let titles = ["“\(app)”", "\"\(app)\"", app].map { "\($0) Would Like to Send You Notifications" }
        return NSPredicate(format: "label IN[c] %@", titles)
    }

    func waitForRegistration(_ registration: XCUIElement) {
        let springboard = XCUIApplication(bundleIdentifier: Identifier.springboard)
        let prompt = springboard.alerts.containing(Self.notificationPermissionTitle).firstMatch
        let timeout = MFAE2ETestCase.Timeout.authentication
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if registration.exists { return }
            guard prompt.waitForExistence(timeout: MFAE2ETestCase.Timeout.pushDelivery) else { continue }
            let allow = prompt.buttons[Identifier.allow]
            guard allow.wait(for: \.isHittable, toEqual: true, timeout: MFAE2ETestCase.Timeout.page) else {
                XCTFail("The MFA Sample notification prompt did not offer Allow.")
                return
            }
            allow.tap()
            break
        }
        XCTAssertTrue(registration.waitForExistence(timeout: max(0, deadline.timeIntervalSinceNow)),
                      "The sample did not display a confirmed registration.")
    }

    func launchEnrolledSample() {
        sample.launch()
        let account = sample.descendants(matching: .any).matching(identifier: Identifier.registration).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: MFAE2ETestCase.Timeout.application),
                      "Enroll a Legacy test account in the MFA sample on this simulator before running the test.")
        XCTAssertFalse(numberField.exists, "Resolve the existing challenge before starting a new sign-in.")
    }

    func completeNumberMatching(_ number: String) {
        openNotificationIfPresent()
        sample.activate()
        XCTAssertTrue(sample.wait(for: .runningForeground, timeout: MFAE2ETestCase.Timeout.application),
                      "The MFA sample did not return to the foreground.")
        let field = numberField
        if !field.wait(for: \.isHittable, toEqual: true, timeout: MFAE2ETestCase.Timeout.pushDelivery) {
            refreshAccounts()
        }
        completePresentedNumberMatching(number)
    }

    func hideNumberPromptIfVisible() -> Bool {
        let hide = sample.alerts.buttons[Identifier.hide]
        guard numberField.exists, hide.exists, hide.isHittable else { return false }
        hide.tap()
        return true
    }

    func completePresentedNumberMatching(_ number: String) {
        let field = numberField
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: MFAE2ETestCase.Timeout.authentication),
                      "The number-matching field was not ready for input.")
        field.tap()
        field.typeText(number)

        let approve = sample.alerts.buttons[Identifier.approve]
        XCTAssertTrue(approve.waitForExistence(timeout: MFAE2ETestCase.Timeout.page),
                      "The sample did not present the approval action.")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == YES AND hittable == YES AND enabled == YES"),
                                              object: approve)
        XCTAssertTrue(XCTWaiter.wait(for: [ready], timeout: MFAE2ETestCase.Timeout.page) == .completed,
                      "Entering the displayed number did not enable approval.")
        approve.tap()

        XCTAssertTrue(field.waitForNonExistence(timeout: MFAE2ETestCase.Timeout.authentication),
                      "The sample did not dismiss the challenge after approval.")
    }

    private func openNotificationIfPresent() {
        let springboard = XCUIApplication(bundleIdentifier: Identifier.springboard)
        let application = NSPredicate(format: "label CONTAINS[c] %@ OR identifier CONTAINS[c] %@",
                                      Identifier.notificationApp, Identifier.notificationBundle)
        let banner = springboard.descendants(matching: .any).matching(identifier: Identifier.notificationBanner).firstMatch
        let notification = springboard.descendants(matching: .any).matching(application).firstMatch
        if notification.waitForExistence(timeout: MFAE2ETestCase.Timeout.pushDelivery), notification.isHittable {
            notification.tap()
        } else if banner.exists {
            let matching = banner.descendants(matching: .any).matching(application).firstMatch
            if (matching.exists || banner.label.localizedCaseInsensitiveContains(Identifier.notificationApp))
                && banner.isHittable {
                banner.tap()
            }
        }
    }

    private func refreshAccounts() {
        let account = sample.descendants(matching: .any).matching(identifier: Identifier.registration).firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: MFAE2ETestCase.Timeout.page),
                      "The Accounts screen was not available to refresh sign-in requests.")
        let start = account.coordinate(withNormalizedOffset: CGVector(dx: Gesture.center, dy: Gesture.center))
        let end = sample.coordinate(withNormalizedOffset: CGVector(dx: Gesture.center, dy: Gesture.end))
        start.press(forDuration: Gesture.press, thenDragTo: end)
    }

    private var numberField: XCUIElement {
        sample.alerts.textFields[Identifier.number]
    }
}
