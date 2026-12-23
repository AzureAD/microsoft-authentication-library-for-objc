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
// furnished to do so, subject to the following conditions:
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

enum MFAAccountEnrollment: Sendable {
    case original
    case replacement
}

enum MFAAccountLifecycleChange: Sendable {
    case enrolled(MFAAccountEnrollment, MSALNativeAuthMFARegistrationResult)
    case deleted
}

typealias MFAAccountValidationHandler = @Sendable ([String: String]) async throws -> Void

protocol MFAAccountLifecycleEnvironment: MFATestEnvironment {
    var deviceToken: Data { get }
    var apnsEnvironment: MSALNativeAuthMFAAPNsEnvironment { get }
    func manualEntry(
        for enrollment: MFAAccountEnrollment,
        onValidation: @escaping MFAAccountValidationHandler
    ) async throws -> MSALNativeAuthMFARegistrationParameters
    func restart(after change: MFAAccountLifecycleChange) throws -> MSALNativeAuthMFAManager
    func signInPush(for enrollment: MFAAccountEnrollment) async throws -> MFATestPush
    func numberDisplayed(for push: MFATestPush) async throws -> String
    func deletionTokenProvider() throws -> any MSALTokenProvider
}

enum MFAAccountLifecycleScenario {
    static func deleteAndReenrollForNumberMatchingAcrossRestarts(in environment: any MFAAccountLifecycleEnvironment) async throws {
        // Given a device with no registered methods and a user who can enroll and remove a method.
        let manager = environment.manager
        let initialMethods = try await manager.registeredAuthMethods()
        XCTAssertTrue(initialMethods.isEmpty)

        // 1. Launch the app and register the APNs token.
        try await manager.updatePushRegistration(deviceToken: environment.deviceToken, apnsEnvironment: environment.apnsEnvironment)

        // 2. Enter the activation code and URL. Handle the validation push while enrollment is in progress.
        let entry = try await environment.manualEntry(for: .original) { payload in
            let challenges = try await manager.handlePushNotification(payload: payload)
            XCTAssertTrue(challenges.isEmpty)
        }
        let registration = try await manager.registerAuthMethod(registrationParameters: entry)
        XCTAssertFalse(registration.registrationId.isEmpty)

        // 3. Restart without registering the token again. Only the original method should be listed.
        let restored = try environment.restart(after: .enrolled(.original, registration))
        let restoredMethods = try await restored.registeredAuthMethods()
        assertOnlyRegistration(restoredMethods, matches: registration)

        // 4. Open a sign-in push. The restored method should ask for a matching number.
        let push = try await environment.signInPush(for: .original)
        let sessions = try await restored.handlePushNotification(payload: push.payload)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(session.guid, push.guid)
        XCTAssertEqual(session.registrationId, registration.registrationId)
        XCTAssertEqual(session.registrationId, push.registrationId)
        XCTAssertTrue(session.requiresNumberMatching)

        // 5. Enter the number displayed during sign-in and approve.
        let number = try await environment.numberDisplayed(for: push)
        let decision = try await restored.respond(authSession: session, action: .approve(number: number))
        XCTAssertEqual(decision, .approved)

        // 6. Remove the restored method using the signed-in user's delegated access.
        let provider = try environment.deletionTokenProvider()
        try await restored.deleteAuthMethod(registrationId: session.registrationId, tokenProvider: provider)
        let remaining = try await restored.registeredAuthMethods()
        XCTAssertTrue(remaining.isEmpty)

        // 7. Restart with the same Keychain. The deleted method must not return.
        let afterDeletion = try environment.restart(after: .deleted)
        let registrations = try await afterDeletion.registeredAuthMethods()
        XCTAssertTrue(registrations.isEmpty)

        // 8. Register the APNs token again before adding a new method.
        try await afterDeletion.updatePushRegistration(deviceToken: environment.deviceToken, apnsEnvironment: environment.apnsEnvironment)

        // 9. Repeat manual enrollment and push validation for the same user with new credentials.
        let nextEntry = try await environment.manualEntry(for: .replacement) { payload in
            let challenges = try await afterDeletion.handlePushNotification(payload: payload)
            XCTAssertTrue(challenges.isEmpty)
        }
        let reenrolled = try await afterDeletion.registerAuthMethod(registrationParameters: nextEntry)
        XCTAssertEqual(reenrolled.username, registration.username)
        XCTAssertNotEqual(reenrolled.registrationId, registration.registrationId)

        // 10. Restart once more. Only the replacement should be restored.
        let restarted = try environment.restart(after: .enrolled(.replacement, reenrolled))
        let replacementMethods = try await restarted.registeredAuthMethods()
        assertOnlyRegistration(replacementMethods, matches: reenrolled)

        // 11. Open a new sign-in push. It must target the replacement method.
        let nextPush = try await environment.signInPush(for: .replacement)
        let nextSessions = try await restarted.handlePushNotification(payload: nextPush.payload)
        let nextSession = try XCTUnwrap(nextSessions.first)
        XCTAssertEqual(nextSessions.count, 1)
        XCTAssertEqual(nextSession.guid, nextPush.guid)
        XCTAssertEqual(nextSession.registrationId, reenrolled.registrationId)
        XCTAssertEqual(nextSession.registrationId, nextPush.registrationId)
        XCTAssertTrue(nextSession.requiresNumberMatching)

        // 12. Enter the new matching number and confirm the approval succeeds.
        let nextNumber = try await environment.numberDisplayed(for: nextPush)
        let nextDecision = try await restarted.respond(authSession: nextSession, action: .approve(number: nextNumber))
        XCTAssertEqual(nextDecision, .approved)
    }

    private static func assertOnlyRegistration(
        _ registrations: [MSALNativeAuthMFARegistrationResult],
        matches expected: MSALNativeAuthMFARegistrationResult
    ) {
        XCTAssertEqual(registrations.map(\.registrationId), [expected.registrationId])
        XCTAssertEqual(registrations.first?.username, expected.username)
        XCTAssertEqual(registrations.first?.accountName, expected.accountName)
    }
}
