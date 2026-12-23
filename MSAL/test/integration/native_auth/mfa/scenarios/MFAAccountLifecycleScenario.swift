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
@testable import MSAL

enum MFAAccountLifecycleScenario {
    private typealias Operation = MSALNativeAuthSASPhoneAppOperation
    private static let deviceToken = Data([0])
    private static let matchingNumber = "11"
    private static let replacementSecret = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
    private static let noContent = 204

    static func deleteAndReenrollForNumberMatchingAcrossRestarts<Fixture: MFAIntegrationFixture>(
        original: Fixture,
        replacement: Fixture,
        keychain: MFAIntegrationKeychain
    ) async throws {
        // Given an empty test Keychain and two sets of credentials for the same user.
        let context = try original.makeContext(keychain: keychain, initialState: MSALNativeAuthMFAStoredState())
        defer { context.http.state.withValue { $0.respondToRequest = nil } }
        var newAccount = replacement.account
        XCTAssertEqual(newAccount.objectId, original.account.objectId)
        XCTAssertEqual(newAccount.tenantId, original.account.tenantId)
        XCTAssertNotEqual(newAccount.phoneAppDetailId, original.account.phoneAppDetailId)
        newAccount.secret = replacementSecret

        // 1. Launch the app and register the APNs token. With no accounts, this is local only.
        let manager = context.makeManager()
        try await manager.updatePushRegistration(deviceToken: deviceToken, apnsEnvironment: .production)
        XCTAssertEqual(try context.storage.load().activatedToken, original.token)
        XCTAssertTrue(context.http.state.snapshot.requests.isEmpty)

        // 2. Enter the activation code and URL manually. SAS sends a validation push during ActivateNew,
        // accepts the device token and confirms the original method.
        simulateEnrollment(original, account: original.account, context: context) {
            let validation = original.validationPush(for: original.account)
            _ = try await manager.handlePushNotification(payload: validation)
        }
        let registration = try await manager.registerAuthMethod(registrationParameters: manualEntry(original))
        XCTAssertEqual(registration.registrationId, original.account.phoneAppDetailId)
        try assertSASRequests(context, expected: enrollmentActions)

        // 3. Restart without registering the token again. Only the original method should be listed.
        let restored = context.makeManager()
        let restoredMethods = try await restored.registeredAuthMethods()
        assertOnlyRegistration(restoredMethods, matches: original.account)

        // 4. Open a sign-in push. SAS returns a number-matching challenge for the restored method.
        let guid = UUID().uuidString
        simulateChallengeAndApproval(original, guid: guid, context: context)
        let sessions = try await restored.handlePushNotification(payload: original.push(guid: guid))
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(session.registrationId, original.account.phoneAppDetailId)
        XCTAssertTrue(session.requiresNumberMatching)
        try assertSASRequests(context, expected: enrollmentActions + [Operation.authentication.rawValue])

        // 5. Enter the matching number and approve. SAS accepts the number.
        let decision = try await restored.respond(authSession: session, action: .approve(number: matchingNumber))
        XCTAssertEqual(decision, .approved)
        let firstRound = enrollmentActions + approvalActions
        try assertSASRequests(context, expected: firstRound)
        try assertNumberMatchingRequests(context, fixture: original, guid: guid)
        XCTAssertTrue(context.graphHTTP.state.snapshot.requests.isEmpty)

        // 6. Remove the restored method. Graph returns 204 No Content for one DELETE.
        let provider = try graphTokenProvider(for: original.account)
        context.graphHTTP.state.withValue { $0.statusCode = noContent }
        try await restored.deleteAuthMethod(registrationId: session.registrationId, tokenProvider: provider)
        assertSingleGraphDeletion(context, account: original.account)
        try assertSASRequests(context, expected: firstRound)

        // 7. Restart with the same Keychain. The deleted method must not return.
        let afterDeletion = context.makeManager()
        let registrations = try await afterDeletion.registeredAuthMethods()
        XCTAssertTrue(registrations.isEmpty)

        // 8. Register the APNs token again before adding a new method.
        try await afterDeletion.updatePushRegistration(deviceToken: deviceToken, apnsEnvironment: .production)
        XCTAssertEqual(try context.storage.load().activatedToken, replacement.token)
        try assertSASRequests(context, expected: firstRound)

        // 9. Enter the activation details again. SAS repeats validation during ActivateNew and issues new credentials.
        simulateEnrollment(replacement, account: newAccount, context: context) { [newAccount] in
            let validation = replacement.validationPush(for: newAccount)
            _ = try await afterDeletion.handlePushNotification(payload: validation)
        }
        let reenrolled = try await afterDeletion.registerAuthMethod(registrationParameters: manualEntry(replacement))
        XCTAssertEqual(reenrolled.registrationId, newAccount.phoneAppDetailId)
        let persisted = try context.storage.load()
        XCTAssertTrue(persisted.accounts.first?.secret == replacementSecret)
        try assertSASRequests(context, expected: firstRound + enrollmentActions)

        // 10. Restart once more. Only the replacement should be restored.
        let restarted = context.makeManager()
        let replacementMethods = try await restarted.registeredAuthMethods()
        assertOnlyRegistration(replacementMethods, matches: newAccount)

        // 11. Open a new push. SAS now challenges the replacement method.
        let nextGuid = UUID().uuidString
        simulateChallengeAndApproval(replacement, guid: nextGuid, context: context)
        let nextSessions = try await restarted.handlePushNotification(payload: replacement.push(guid: nextGuid))
        let nextSession = try XCTUnwrap(nextSessions.first)
        XCTAssertEqual(nextSessions.count, 1)
        XCTAssertEqual(nextSession.registrationId, newAccount.phoneAppDetailId)
        XCTAssertTrue(nextSession.requiresNumberMatching)
        try assertSASRequests(context, expected: firstRound + enrollmentActions + [Operation.authentication.rawValue])

        // 12. Approve with the matching number. Expect two complete SAS rounds and no further Graph requests.
        let nextDecision = try await restarted.respond(authSession: nextSession, action: .approve(number: matchingNumber))
        XCTAssertEqual(nextDecision, .approved)
        try assertNumberMatchingRequests(context, fixture: replacement, guid: nextGuid)
        try assertSASRequests(context, expected: firstRound + firstRound)
        assertSingleGraphDeletion(context, account: original.account)
    }

    private static let enrollmentActions = [
        MSALNativeAuthSASActivationOperation.activateNew.rawValue,
        Operation.validateDeviceToken.rawValue,
        MSALNativeAuthSASActivationOperation.confirmActivation.rawValue
    ]
    private static let approvalActions = [Operation.authentication.rawValue, Operation.pinValidation.rawValue]
    private static let actionHeader = MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader

    private static func assertSASRequests(_ context: MFAIntegrationContext, expected: [String]) throws {
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, expected.count)
        let actions = try requests.map { request -> String in
            if let action = request.value(forHTTPHeaderField: actionHeader) { return action }
            let envelope = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            return try XCTUnwrap(envelope.child("Body").children.first).name
        }
        XCTAssertEqual(actions, expected)
    }

    private static func manualEntry(_ fixture: any MFAIntegrationFixture) -> MSALNativeAuthMFARegistrationParameters {
        MSALNativeAuthMFARegistrationParameters(activationCode: fixture.activationCode, activationURL: fixture.activationURL)
    }

    private static func simulateEnrollment(
        _ fixture: any MFAIntegrationFixture,
        account: MSALNativeAuthMFAAccountRecord,
        context: MFAIntegrationContext,
        deliverValidationPush: @escaping @Sendable () async throws -> Void
    ) {
        context.http.state.withValue {
            $0.respondToRequest = { request in
                try await fixture.enrollmentResponse(for: request, account: account, deliverValidationPush: deliverValidationPush)
            }
        }
    }

    private static func assertOnlyRegistration(
        _ registrations: [MSALNativeAuthMFARegistrationResult],
        matches account: MSALNativeAuthMFAAccountRecord
    ) {
        XCTAssertEqual(registrations.map(\.registrationId), [account.phoneAppDetailId])
        XCTAssertEqual(registrations.first?.username, account.username)
        XCTAssertEqual(registrations.first?.accountName, account.name)
    }

    private static func simulateChallengeAndApproval(
        _ fixture: any MFAIntegrationFixture,
        guid: String,
        context: MFAIntegrationContext
    ) {
        context.http.state.withValue {
            $0.respondToRequest = { request in
                if request.value(forHTTPHeaderField: actionHeader) == Operation.authentication.rawValue {
                    return try fixture.challengeResponse(for: request, guid: guid)
                }
                return try fixture.approvalResponse(for: request)
            }
        }
    }

    private static func assertNumberMatchingRequests(
        _ context: MFAIntegrationContext,
        fixture: any MFAIntegrationFixture,
        guid: String
    ) throws {
        let operations: [Operation] = [.authentication, .pinValidation]
        let requests = context.http.state.snapshot.requests.suffix(operations.count)
        for (request, operation) in zip(requests, operations) {
            XCTAssertEqual(request.url, fixture.account.endpoint)
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let payload = try xml.child("request").child(operation.xmlTags.request)
            let phoneAppContext = try payload.child("phoneAppContext")
            XCTAssertEqual(try phoneAppContext.value("guid"), guid)
            XCTAssertEqual(try phoneAppContext.value("deviceToken"), fixture.token)
            if operation.rawValue == Operation.pinValidation.rawValue {
                XCTAssertEqual(try payload.value("selectedEntropyNumber"), matchingNumber)
                XCTAssertEqual(try payload.value("authenticate"), fixture.expectedAuthenticate)
            }
        }
    }

    private static func graphTokenProvider(for account: MSALNativeAuthMFAAccountRecord) throws -> MSALNativeAuthMFATokenProviderMock {
        let parameters = try MSALNativeAuthMFAGraphDeletionOperation.tokenParameters(for: account, correlationId: UUID())
        let token = MSALTokenProviderResult(
            accessToken: "test-graph-token", expiresOn: .distantFuture, scopes: parameters.scopes,
            tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        let provider = MSALNativeAuthMFATokenProviderMock()
        provider.state.withValue { $0.result = .success(token) }
        return provider
    }

    private static func assertSingleGraphDeletion(_ context: MFAIntegrationContext, account: MSALNativeAuthMFAAccountRecord) {
        let expectedURL = "https://graph.microsoft.com/v1.0/users/\(account.objectId)"
            + "/authentication/microsoftAuthenticatorMethods/\(account.phoneAppDetailId)"
        let requests = context.graphHTTP.state.snapshot.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE"])
        XCTAssertEqual(requests.first?.url?.absoluteString, expectedURL)
    }
}
