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
    private static let secureIndicator = "secure"
    private static let secureConnection = "secure connection"
    private static let secureValidatedIndicator = "secure and validated"
    private static let addressSeparator = ","
    private static let addressPadding = directionMarks.union(.whitespaces)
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

    static func verifyEmbeddedAddress(in browser: XCUIApplication, above input: CGRect, host: String) throws {
        // Read one snapshot so the title and TLS indicator belong to the same sheet and navigation.
        func nativeElements(_ node: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
            guard node.elementType != .webView, node.elementType != .keyboard else { return [] }
            return [node] + node.children.flatMap(nativeElements)
        }
        let elements = nativeElements(try browser.snapshot())
        let bars = elements.filter { $0.elementType == .navigationBar || $0.elementType == .toolbar }
        let done = elements.filter { $0.elementType == .button && $0.label == Tab.done }.map(\.frame)
        // Safari can expose multiple Done buttons. Count each address once, not once per matching button.
        let titles = elements.filter { element in
            guard isEmbeddedTitleFrame(element.frame, beside: done, above: input) else { return false }
            let value = element.value as? String ?? ""
            return [element.label, value].contains { $0.contains(".") || $0.contains("://") }
        }
        let fields = bars.flatMap(nativeElements).filter {
            $0.identifier == addressIdentifier || ($0.elementType == .textField && $0.label == Tab.address)
        }
        let candidates = titles.isEmpty ? fields : titles
        let secureIcon = titles.count == 1 && elements.contains { icon in
            icon.elementType == .image && isSecureIndicator(icon.label)
                && isEmbeddedLockFrame(icon.frame, before: titles[0].frame, beside: done)
        }
        guard fields.count <= 1, candidates.count == 1, let title = candidates.first,
              fields.allSatisfy({ $0.frame == title.frame && $0.label == title.label && ($0.value as? String) == (title.value as? String) }) else {
            throw SignInError.unverifiedEmbeddedOrigin(barCount: bars.count, doneCount: done.count, titleCount: titles.count,
                                                       fieldCount: fields.count, secureIcon: secureIcon)
        }
        let label = embeddedPart(title.label, host: host)
        let value = embeddedPart(title.value as? String ?? "", host: host)
        guard matchesEmbeddedTitle(label: label, value: value, secureIcon: secureIcon) else {
            throw SignInError.unverifiedEmbeddedTitle(label: label, value: value, secureIcon: secureIcon)
        }
    }

    static func isEmbeddedTitleFrame(_ frame: CGRect, beside buttons: [CGRect], above input: CGRect) -> Bool {
        guard !input.isEmpty, !frame.isEmpty, frame.maxY <= input.minY else { return false }
        return buttons.contains { !$0.isEmpty && frame.minX >= $0.maxX && frame.minY <= $0.midY && frame.maxY >= $0.midY }
    }

    static func isEmbeddedLockFrame(_ icon: CGRect, before title: CGRect, beside buttons: [CGRect]) -> Bool {
        guard !icon.isEmpty, icon.maxX <= title.minX else { return false }
        return buttons.contains {
            !$0.isEmpty && $0.maxX <= icon.minX && (icon.minY...icon.maxY).contains($0.midY)
                && (title.minY...title.maxY).contains($0.midY)
        }
    }

    enum EmbeddedPart {
        case empty, addressLabel, expectedHost, secureHost, securityIndicator, unrecognizedDecoration, unexpected
    }

    private static func isSecureIndicator(_ text: String) -> Bool {
        let normalized = text.lowercased()
        return normalized == secureIndicator || normalized == secureConnection || normalized == secureValidatedIndicator
    }

    static func embeddedPart(_ text: String, host: String) -> EmbeddedPart {
        let part = text.trimmingCharacters(in: addressPadding).lowercased()
        if part.isEmpty { return .empty }
        if part == Tab.address.lowercased() { return .addressLabel }
        if isSecureIndicator(part) { return .securityIndicator }
        if part == host { return .expectedHost }
        if matchesEmbeddedAddress(part, host: host) { return .secureHost }
        return part.contains(host) ? .unrecognizedDecoration : .unexpected
    }

    static func matchesEmbeddedTitle(label: EmbeddedPart, value: EmbeddedPart, secureIcon: Bool) -> Bool {
        let parts = [label, value]
        guard !parts.contains(.unexpected), !parts.contains(.unrecognizedDecoration) else { return false }
        return parts.contains(.secureHost) || (parts.contains(.expectedHost) && (secureIcon || parts.contains(.securityIndicator)))
    }

    static func matchesEmbeddedAddress(_ value: String, host: String) -> Bool {
        let address = value.trimmingCharacters(in: addressPadding).lowercased()
        if address.hasPrefix("\(secureScheme)://") { return matchesSafariAddress(address, host: host) }
        // Safari can wrap just the host in left-to-right marks before appending its security label.
        let parts = address.components(separatedBy: addressSeparator).map { $0.trimmingCharacters(in: addressPadding) }
        return parts.count == 2 && ((parts[0] == host && isSecureIndicator(parts[1]))
            || (isSecureIndicator(parts[0]) && parts[1] == host))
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
        case unverifiedEmbeddedOrigin(barCount: Int, doneCount: Int, titleCount: Int, fieldCount: Int, secureIcon: Bool)
        case unverifiedEmbeddedTitle(label: EmbeddedPart, value: EmbeddedPart, secureIcon: Bool)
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
