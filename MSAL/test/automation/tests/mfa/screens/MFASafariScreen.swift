// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import XCTest

@MainActor
struct MFASafariScreen {
    private static let bundleIdentifier = "com.apple.mobilesafari"
    private static let secureWindowPrefix = "SafariWindow?IsSecure=true&"
    private static let addressIdentifier = "TabBarItemTitle"
    private static let directionMarks = CharacterSet(charactersIn: "\u{200E}")
    private static let secureScheme = "https"
    private static let secureAddressPrefix = "Secure, "
    private static let secureAddressSuffix = ", secure"
    private static let privateAddressSuffix = " \u{2014} Private"
    let app = XCUIApplication(bundleIdentifier: MFASafariScreen.bundleIdentifier)

    private enum Tab {
        static let overview = "TabOverviewButton"
        static let newPrivate = "New Private Tab"
        static let close = "Close This Tab"
        static let privateHeading = "Private Browsing"
        static let lockSetup = "Turn On Locked Private Browsing"
        static let notNow = "Not Now"
        static let address = "Address"
        static let search = "Search or enter website name"
        static let done = "Done"
        static let go = "\n"
        static let longPress: TimeInterval = 1
    }

    private var privateStartPage: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", Tab.privateHeading)).firstMatch
    }

    func openPrivateTab() throws {
        try resume()
        #if targetEnvironment(simulator)
        let setup = app.buttons[Tab.lockSetup]
        if !setup.exists {
            try selectTabAction(Tab.newPrivate)
            let destination = app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ OR label BEGINSWITH %@", Tab.lockSetup, Tab.privateHeading
            )).firstMatch
            guard destination.waitForExistence(timeout: MFAE2ETestCase.Timeout.application) else {
                throw SignInError.privateStartPageUnavailable
            }
        }
        if setup.exists {
            let notNow = app.buttons[Tab.notNow]
            guard waitUntilHittable(notNow, timeout: MFAE2ETestCase.Timeout.application) else {
                throw SignInError.tabActionUnavailable(Tab.notNow)
            }
            notNow.tap()
        }
        #else
        try selectTabAction(Tab.newPrivate)
        #endif
        guard privateStartPage.waitForExistence(timeout: MFAE2ETestCase.Timeout.application) else {
            throw SignInError.privateStartPageUnavailable
        }
    }

    func closePrivateTab(expectedHosts: [String]) throws {
        try resume()
        if !privateStartPage.exists {
            try verifyAddress(expectedHosts: expectedHosts)
        }
        try selectTabAction(Tab.close)
    }

    private func selectTabAction(_ title: String) throws {
        let timeout = MFAE2ETestCase.Timeout.application
        let tabs = app.toolbars.buttons[Tab.overview]
        dismissKeyboardIfVisible()
        guard waitUntilHittable(tabs, timeout: timeout) else {
            throw SignInError.tabsButtonUnavailable
        }
        tabs.press(forDuration: Tab.longPress)
        let action = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND elementType IN %@", title, [XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.menuItem.rawValue]
        )).firstMatch
        guard waitUntilHittable(action, timeout: timeout) else {
            throw SignInError.tabActionUnavailable(title)
        }
        action.tap()
    }

    func navigateInPrivateTab(to url: URL) throws {
        let timeout = MFAE2ETestCase.Timeout.application
        let address = app.textFields.matching(NSPredicate(format: "identifier == %@ OR label == %@ OR placeholderValue == %@",
                                                         Self.addressIdentifier, Tab.address, Tab.search)).firstMatch
        guard waitUntilHittable(address, timeout: timeout) else {
            throw SignInError.addressEditorUnavailable
        }
        address.tap()
        app.typeText(url.absoluteString + Tab.go)
    }

    func resume() throws {
        app.activate()
        try waitForWindow()
    }

    func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == YES AND hittable == YES"), object: element)
        return XCTWaiter.wait(for: [ready], timeout: timeout) == .completed
    }

    @discardableResult
    private func dismissKeyboardIfVisible() -> Bool {
        let done = app.buttons[Tab.done]
        guard app.keyboards.firstMatch.exists, done.exists, done.isHittable else { return false }
        done.tap()
        return true
    }

    func verifyAddress(expectedHosts: [String]) throws {
        func matchesExpectedHost() throws -> Bool {
            let value = try secureAddress()
            return expectedHosts.contains { Self.matchesSafariAddress(value, host: $0) }
        }

        if try matchesExpectedHost() { return }
        // Safari can decorate the compact address while the keyboard is up.
        guard dismissKeyboardIfVisible(), try matchesExpectedHost() else {
            throw SignInError.unexpectedSignInOrigin
        }
    }

    private func secureAddress() throws -> String {
        let timeout = MFAE2ETestCase.Timeout.application
        // Safari exposes the address beside the toolbar, with TLS state on the enclosing window.
        let secureWindow = NSPredicate(format: "identifier BEGINSWITH %@", Self.secureWindowPrefix)
        let windows = app.otherElements.matching(secureWindow)
        let addresses = windows.descendants(matching: .any).matching(identifier: Self.addressIdentifier)
        guard addresses.firstMatch.waitForExistence(timeout: timeout) else {
            throw SignInError.addressDisplayNotFound(secureWindowCount: windows.count)
        }
        guard windows.count == 1, addresses.count == 1 else {
            throw SignInError.ambiguousAddressField
        }

        guard let value = addresses.element.value as? String, !value.isEmpty else {
            throw SignInError.addressValueUnavailable
        }
        return value
    }

    static func verifyEmbeddedAddress(in browser: XCUIApplication, host: String) throws {
        // Unlike standalone Safari, the sheet has no independently verified secure window.
        let address = NSPredicate(format: "identifier == %@ OR (elementType == %@ AND label == %@)",
                                  addressIdentifier, NSNumber(value: XCUIElement.ElementType.textField.rawValue), Tab.address)
        let bars = browser.descendants(matching: .any).matching(NSPredicate(
            format: "elementType IN %@", [XCUIElement.ElementType.navigationBar.rawValue, XCUIElement.ElementType.toolbar.rawValue]
        ))
        let fields = bars.descendants(matching: .any).matching(address)
        guard fields.count == 1, browser.webViews.descendants(matching: .any).matching(address).count == 0,
              let value = fields.element.value as? String, matchesEmbeddedAddress(value, host: host) else {
            throw SignInError.unverifiedEmbeddedOrigin
        }
    }

    static func matchesEmbeddedAddress(_ value: String, host: String) -> Bool {
        let address = value.trimmingCharacters(in: directionMarks)
        guard address.hasPrefix(secureAddressPrefix) || address.hasSuffix(secureAddressSuffix)
                || address.lowercased().hasPrefix("\(secureScheme)://") else { return false }
        return matchesSafariAddress(address, host: host)
    }

    static func matchesSafariAddress(_ value: String, host: String) -> Bool {
        var address = value.trimmingCharacters(in: directionMarks)
        if address.hasPrefix(secureAddressPrefix) {
            address.removeFirst(secureAddressPrefix.count)
        }
        let suffixes = [privateAddressSuffix, secureAddressSuffix]
        while let suffix = suffixes.first(where: { address.hasSuffix($0) }) {
            address.removeLast(suffix.count)
        }
        if address == host { return true }
        guard let url = URLComponents(string: address) else { return false }
        return url.scheme?.lowercased() == secureScheme && url.host?.lowercased() == host
            && url.port == nil && url.user == nil && url.password == nil
    }

    private enum SignInError: Error {
        case tabsButtonUnavailable
        case tabActionUnavailable(String)
        case privateStartPageUnavailable
        case addressEditorUnavailable
        case safariNotForeground
        case safariWindowUnavailable
        case addressDisplayNotFound(secureWindowCount: Int)
        case addressValueUnavailable
        case ambiguousAddressField
        case unexpectedSignInOrigin
        case unverifiedEmbeddedOrigin
    }

    private func waitForWindow() throws {
        let timeout = MFAE2ETestCase.Timeout.application
        guard app.wait(for: .runningForeground, timeout: timeout) else {
            throw SignInError.safariNotForeground
        }
        guard app.windows.firstMatch.waitForExistence(timeout: timeout) else {
            throw SignInError.safariWindowUnavailable
        }
    }
}
