//
// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files(the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and / or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions :
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

import XCTest
import MSAL

protocol MFAEnrollmentEnvironment: MFATestEnvironment {
    var manualRegistration: MSALNativeAuthMFARegistrationParameters { get }
    func receiveValidationPush(_ handler: @escaping @Sendable ([String: String]) async throws -> Void)
    func stopReceivingValidationPushes()
}

@MainActor
enum MFAEnrollmentScenario {
    static func confirmAfterInFlightValidation(
        _ environment: any MFAEnrollmentEnvironment
    ) async throws -> MSALNativeAuthMFARegistrationResult {
        // Given a device with a push token and no registered authentication methods.
        let manager = environment.manager
        let before = try await manager.registeredAuthMethods()
        XCTAssertTrue(before.isEmpty)

        XCTContext.runActivity(named: "1. Handle validation during registration without prompting or exposing the pending account") { _ in
            environment.receiveValidationPush { payload in
                let sessions = try await manager.handlePushNotification(payload: payload)
                XCTAssertTrue(sessions.isEmpty)
                let pending = try await manager.registeredAuthMethods()
                XCTAssertTrue(pending.isEmpty)
            }
        }
        defer { environment.stopReceivingValidationPushes() }

        let result = try await runMFAStep("2. Submit the manually entered activation code and URL. Wait for confirmation") {
            try await manager.registerAuthMethod(registrationParameters: environment.manualRegistration)
        } verify: { result in
            XCTAssertFalse(result.registrationId.isEmpty)
            return result
        }

        try await runMFAStep("3. List registered methods again. Only the newly confirmed account should appear") {
            try await manager.registeredAuthMethods()
        } verify: { after in
            XCTAssertEqual(after.map(\.registrationId), [result.registrationId])
        }
        return result
    }
}
