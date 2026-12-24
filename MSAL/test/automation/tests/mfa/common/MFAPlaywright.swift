// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import Darwin
import Foundation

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
    }

    struct Response: Decodable {
        enum State: String, Decodable {
            case ready, activation, challenge, confirmed, invalidConfiguration, passwordSubmissionFailed, failed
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
    private static let timeoutSeconds = 330
    private var descriptor: Int32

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
            var timeout = timeval(tv_sec: Self.timeoutSeconds, tv_usec: 0)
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
            guard try request("ready").state == .ready else { throw Failure.invalidResponse }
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

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: Self.maximumResponseBytes)
        while data.count < Self.maximumResponseBytes {
            let count = buffer.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { throw Failure.connectionLost }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= Self.maximumResponseBytes else { throw Failure.invalidResponse }
            if data.last == 0x0A {
                let response = try JSONDecoder().decode(Response.self, from: data)
                if response.state == .invalidConfiguration { throw Failure.invalidPlaywrightAccountConfiguration }
                if response.state == .passwordSubmissionFailed { throw Failure.passwordSubmissionFailed }
                guard response.state != .failed else { throw Failure.browserFailed }
                return response
            }
        }
        throw Failure.invalidResponse
    }
}
