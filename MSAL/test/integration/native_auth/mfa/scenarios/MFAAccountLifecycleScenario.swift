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

@MainActor
enum MFAAccountLifecycleScenario {
    static func deleteAndReenrollForNumberMatchingAcrossRestarts(in environment: any MFAAccountLifecycleEnvironment) async throws {
        // Given a device with no registered methods and a user who can enroll and remove a method.
        let manager = environment.manager
        let initialMethods = try await manager.registeredAuthMethods()
        XCTAssertTrue(initialMethods.isEmpty)

        try await runMFAStep("1. Launch the app and register the APNs token") {
            try await manager.updatePushRegistration(deviceToken: environment.deviceToken, apnsEnvironment: environment.apnsEnvironment)
        }

        let registration = try await runMFAStep("2. Enter the activation code and URL. Handle the validation push while enrollment is in progress") {
            let entry = try await environment.manualEntry(for: .original) { payload in
                let challenges = try await manager.handlePushNotification(payload: payload)
                XCTAssertTrue(challenges.isEmpty)
            }
            return try await manager.registerAuthMethod(registrationParameters: entry)
        } verify: { registration in
            XCTAssertFalse(registration.registrationId.isEmpty)
            return registration
        }

        let restored = try environment.restart(after: .enrolled(.original, registration))
        try await runMFAStep("3. Restart without registering the token again. Only the original method should be listed") {
            try await restored.registeredAuthMethods()
        } verify: { restoredMethods in
            assertOnlyRegistration(restoredMethods, matches: registration)
        }

        let push = try await environment.signInPush(for: .original)
        let session = try await runMFAStep("4. Open a sign-in push. The restored method should ask for a matching number") {
            try await restored.handlePushNotification(payload: push.payload)
        } verify: { sessions in
            let session = try XCTUnwrap(sessions.first)
            XCTAssertEqual(sessions.count, 1)
            XCTAssertEqual(session.guid, push.guid)
            XCTAssertEqual(session.registrationId, registration.registrationId)
            XCTAssertEqual(session.registrationId, push.registrationId)
            XCTAssertTrue(session.requiresNumberMatching)
            return session
        }

        try await runMFAStep("5. Enter the number displayed during sign-in and approve") {
            let number = try await environment.numberDisplayed(for: push)
            return try await restored.respond(authSession: session, action: .approve(number: number))
        } verify: { (decision: MSALNativeAuthMFADecision) in
            XCTAssertEqual(decision, .approved)
        }

        try await runMFAStep("6. Remove the restored method using the signed-in user's delegated access") {
            let provider = try environment.deletionTokenProvider()
            try await restored.deleteAuthMethod(registrationId: session.registrationId, tokenProvider: provider)
            return try await restored.registeredAuthMethods()
        } verify: { remaining in
            XCTAssertTrue(remaining.isEmpty)
        }

        let afterDeletion = try environment.restart(after: .deleted)
        try await runMFAStep("7. Restart with the same Keychain. The deleted method must not return") {
            try await afterDeletion.registeredAuthMethods()
        } verify: { registrations in
            XCTAssertTrue(registrations.isEmpty)
        }

        try await runMFAStep("8. Register the APNs token again before adding a new method") {
            try await afterDeletion.updatePushRegistration(deviceToken: environment.deviceToken, apnsEnvironment: environment.apnsEnvironment)
        }

        let reenrolled = try await runMFAStep("9. Repeat manual enrollment and push validation for the same user with new credentials") {
            let nextEntry = try await environment.manualEntry(for: .replacement) { payload in
                let challenges = try await afterDeletion.handlePushNotification(payload: payload)
                XCTAssertTrue(challenges.isEmpty)
            }
            return try await afterDeletion.registerAuthMethod(registrationParameters: nextEntry)
        } verify: { reenrolled in
            XCTAssertEqual(reenrolled.username, registration.username)
            XCTAssertNotEqual(reenrolled.registrationId, registration.registrationId)
            return reenrolled
        }

        let restarted = try environment.restart(after: .enrolled(.replacement, reenrolled))
        try await runMFAStep("10. Restart once more. Only the replacement should be restored") {
            try await restarted.registeredAuthMethods()
        } verify: { replacementMethods in
            assertOnlyRegistration(replacementMethods, matches: reenrolled)
        }

        let nextPush = try await environment.signInPush(for: .replacement)
        let nextSession = try await runMFAStep("11. Open a new sign-in push. It must target the replacement method") {
            try await restarted.handlePushNotification(payload: nextPush.payload)
        } verify: { nextSessions in
            let nextSession = try XCTUnwrap(nextSessions.first)
            XCTAssertEqual(nextSessions.count, 1)
            XCTAssertEqual(nextSession.guid, nextPush.guid)
            XCTAssertEqual(nextSession.registrationId, reenrolled.registrationId)
            XCTAssertEqual(nextSession.registrationId, nextPush.registrationId)
            XCTAssertTrue(nextSession.requiresNumberMatching)
            return nextSession
        }

        try await runMFAStep("12. Enter the new matching number and confirm the approval succeeds") {
            let nextNumber = try await environment.numberDisplayed(for: nextPush)
            return try await restarted.respond(authSession: nextSession, action: .approve(number: nextNumber))
        } verify: { (nextDecision: MSALNativeAuthMFADecision) in
            XCTAssertEqual(nextDecision, .approved)
        }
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
