// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import XCTest

struct MFATestAccount: Decodable {
    let username: String
    let password: String

    private enum CodingKeys: String, CodingKey {
        case username = "eeid_mfa_username"
        case password = "eeid_mfa_password"
    }
}

class MFAE2ETestCase: XCTestCase {
    private struct Configuration: Decodable {
        let account: MFATestAccount

        enum CodingKeys: String, CodingKey {
            case account = "native_auth"
        }
    }

    private static let configurationPathKey = "MSAL_AUTOMATION_CONF_PATH"

    func playwrightBrowser() throws -> MFAPlaywright? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MSAL_MFA_PLAYWRIGHT"] == "1" else { return nil }
        let path = try XCTUnwrap(environment[Self.configurationPathKey])
        return try MFAPlaywright(directory: URL(fileURLWithPath: path).deletingLastPathComponent())
    }

    enum Timeout {
        static let application: TimeInterval = 15
        static let page: TimeInterval = 15
        static let authentication: TimeInterval = 30
        static let pushDelivery: TimeInterval = 3
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func loadTestAccount() throws -> MFATestAccount {
        // The simulator reads the automation file in place; never bundle the lab's credentials with the sample.
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment[Self.configurationPathKey],
                                 "Run with the MSALMfaSdkSample scheme to locate ~/aadtests/conf.json.")
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let account = try JSONDecoder().decode(Configuration.self, from: data).account
        XCTAssertFalse(account.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "Set native_auth.eeid_mfa_username in conf.json.")
        XCTAssertFalse(account.password.isEmpty, "Set native_auth.eeid_mfa_password in conf.json.")
        return account
    }
}
