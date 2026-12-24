// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import Darwin
import Foundation
import XCTest

/// One simulator test owns one isolated browser context on the Mac.
final class MFAPlaywright {
    enum Failure: Error {
        case socketPathTooLong
        case socketCreationFailed(errno: Int32)
        case browserHostUnavailable(errno: Int32)
        case connectionFailed(errno: Int32)
        case socketConfigurationFailed(errno: Int32)
        case connectionLost
        case invalidResponse
        case invalidPlaywrightAccountConfiguration
        case passwordSubmissionFailed
        case browserFailed
        case setupFailed(String)
    }

    struct Response: Decodable {
        enum State: String, Decodable {
            case creatingEnvironment, installingPlaywright, installingChromium, launchingChromium
            case ready, activation, challenge, confirmed, invalidConfiguration, passwordSubmissionFailed, failed
            case invalidPlaywrightPin, environmentCreationFailed, playwrightInstallFailed, chromiumInstallFailed, browserHostStartupFailed
        }
        let state: State
        let url: String?
        let code: String?
        let number: String?

        func challengeNumber() throws -> String {
            guard state == .challenge, let number,
                  number.range(of: "^[0-9]{2}\\z", options: .regularExpression) != nil else {
                throw Failure.invalidResponse
            }
            return number
        }
    }

    private static let maximumResponseBytes = 16 * 1024
    private static let newline: UInt8 = 0x0A
    private static let setupTimeoutSeconds = 600
    private static let timeoutSeconds = 330
    private var descriptor: Int32
    private var pendingData = Data()

    init(directory: URL) throws {
        let path = directory.appendingPathComponent(".mfa-playwright/browser.sock").path.utf8CString
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.socketPathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            path.withUnsafeBytes { destination.copyBytes(from: $0) }
        }
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.socketCreationFailed(errno: errno) }
        do {
            var timeout = timeval(tv_sec: Self.setupTimeoutSeconds, tv_usec: 0)
            var enabled: Int32 = 1
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else {
                let code = errno
                if code == ENOENT || code == ECONNREFUSED {
                    throw Failure.browserHostUnavailable(errno: code)
                }
                throw Failure.connectionFailed(errno: code)
            }
            guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
                  setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                throw Failure.socketConfigurationFailed(errno: errno)
            }
            var response = try XCTContext.runActivity(named: "Check Playwright setup on the Mac") { _ in
                try self.request("ready")
            }
            while response.state != .ready {
                let activity: String
                switch response.state {
                case .creatingEnvironment: activity = "Creating the Python environment for Playwright"
                case .installingPlaywright: activity = "Installing Playwright on the Mac"
                case .installingChromium: activity = "Downloading and installing Chromium on the Mac"
                case .launchingChromium: activity = "Launching Chromium on the Mac"
                default: throw Failure.invalidResponse
                }
                response = try XCTContext.runActivity(named: activity) { _ in
                    try self.receiveResponse()
                }
            }
            timeout.tv_sec = Self.timeoutSeconds
            guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                throw Failure.socketConfigurationFailed(errno: errno)
            }
        } catch {
            close()
            throw error
        }
    }

    func close() {
        if descriptor >= 0 {
            Darwin.close(descriptor)
            descriptor = -1
        }
    }

    func startRegistration() throws -> (url: String, code: String) {
        let response = try request("register")
        guard response.state == .activation, let url = response.url, let code = response.code,
              EntraMFAAccountRegistrationTests.activationURL(from: url) == url,
              EntraMFAAccountRegistrationTests.activationCode(from: code) == code else { throw Failure.invalidResponse }
        return (url, code)
    }

    func advanceRegistration() throws -> String? {
        let response = try request("registered")
        if response.state == .confirmed { return nil }
        return try response.challengeNumber()
    }

    func startSignIn() throws -> String {
        try request("signIn").challengeNumber()
    }

    func verifyApproval() throws {
        guard try request("approved").state == .confirmed else { throw Failure.invalidResponse }
    }

    private func request(_ command: String) throws -> Response {
        let message = Data((command + "\n").utf8)
        let written = message.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress, $0.count, 0) }
        guard written == message.count else { throw Failure.connectionLost }
        return try receiveResponse()
    }

    private func receiveResponse() throws -> Response {
        var buffer = [UInt8](repeating: 0, count: Self.maximumResponseBytes)
        while !pendingData.contains(Self.newline) {
            let remaining = Self.maximumResponseBytes - pendingData.count
            guard remaining > 0 else { throw Failure.invalidResponse }
            let count = buffer.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, remaining, 0) }
            guard count > 0 else { throw Failure.connectionLost }
            pendingData.append(contentsOf: buffer.prefix(count))
        }
        let line = pendingData.prefix { $0 != Self.newline }
        pendingData.removeFirst(line.count + 1)
        let response = try JSONDecoder().decode(Response.self, from: line)
        switch response.state {
        case .invalidPlaywrightPin:
            throw Failure.setupFailed("Check the playwright==X.Y.Z pin in requirements.txt.")
        case .environmentCreationFailed:
            throw Failure.setupFailed("Check Python venv, ensurepip and write access to ~/.venvs/msal-mfa-xcode.")
        case .playwrightInstallFailed:
            throw Failure.setupFailed("Playwright installation failed. Check pip registry access and Python compatibility.")
        case .chromiumInstallFailed:
            throw Failure.setupFailed("Chromium download failed. Check network access and available disk space.")
        case .browserHostStartupFailed:
            throw Failure.setupFailed("Check the Prepare MFA browser host build log and Python environment.")
        case .invalidConfiguration: throw Failure.invalidPlaywrightAccountConfiguration
        case .passwordSubmissionFailed: throw Failure.passwordSubmissionFailed
        case .failed: throw Failure.browserFailed
        case .creatingEnvironment, .installingPlaywright, .installingChromium, .launchingChromium,
             .ready, .activation, .challenge, .confirmed: return response
        }
    }
}
