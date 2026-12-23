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

    static func run<Fixture: MFAIntegrationFixture>(
        original: Fixture,
        replacement: Fixture,
        keychain: MFAIntegrationKeychain
    ) async throws {
        let context = try original.makeContext(keychain: keychain, initialState: MSALNativeAuthMFAStoredState())
        try await enroll(original, account: original.account, manager: context.makeManager(), context: context)

        let restored = context.makeManager()
        try await approveRestoredRegistration(original, manager: restored, context: context)
        try await delete(original.account, manager: restored, context: context)

        let afterDeletion = context.makeManager()
        let registrations = try await afterDeletion.registeredAuthMethods()
        XCTAssertTrue(registrations.isEmpty)

        var newAccount = replacement.account
        XCTAssertEqual(newAccount.objectId, original.account.objectId)
        XCTAssertEqual(newAccount.tenantId, original.account.tenantId)
        XCTAssertNotEqual(newAccount.phoneAppDetailId, original.account.phoneAppDetailId)
        newAccount.secret = replacementSecret
        try await enroll(replacement, account: newAccount, manager: afterDeletion, context: context)
        let persisted = try context.storage.load()
        XCTAssertTrue(persisted.accounts.first?.secret == replacementSecret)
        try await approveRestoredRegistration(replacement, manager: context.makeManager(), context: context)
    }

    private static func enroll(
        _ fixture: any MFAIntegrationFixture,
        account: MSALNativeAuthMFAAccountRecord,
        manager: MSALNativeAuthMFAManager,
        context: MFAIntegrationContext
    ) async throws {
        try await manager.updatePushRegistration(deviceToken: deviceToken, apnsEnvironment: .production)
        let parameters = MSALNativeAuthMFARegistrationParameters(
            activationCode: fixture.activationCode, activationURL: fixture.activationURL
        )
        context.http.state.withValue {
            $0.respondToRequest = { request in
                try await fixture.enrollmentResponse(for: request, manager: manager, account: account)
            }
        }
        defer { context.http.state.withValue { $0.respondToRequest = nil } }

        let registration = try await manager.registerAuthMethod(registrationParameters: parameters)

        XCTAssertEqual(registration.registrationId, account.phoneAppDetailId)
    }

    private static func approveRestoredRegistration(
        _ fixture: any MFAIntegrationFixture,
        manager: MSALNativeAuthMFAManager,
        context: MFAIntegrationContext
    ) async throws {
        let account = fixture.account
        let registrations = try await manager.registeredAuthMethods()
        XCTAssertEqual(registrations.map(\.registrationId), [account.phoneAppDetailId])
        XCTAssertEqual(registrations.first?.username, account.username)
        XCTAssertEqual(registrations.first?.accountName, account.name)

        let guid = UUID().uuidString
        let actionHeader = MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader
        let start = context.http.state.snapshot.requests.count
        context.http.state.withValue {
            $0.respondToRequest = { request in
                if request.value(forHTTPHeaderField: actionHeader) == Operation.authentication.rawValue {
                    return try fixture.challengeResponse(for: request, guid: guid)
                }
                return try fixture.approvalResponse(for: request)
            }
        }
        defer { context.http.state.withValue { $0.respondToRequest = nil } }

        let sessions = try await manager.handlePushNotification(payload: fixture.push(guid: guid))
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.registrationId, account.phoneAppDetailId)
        XCTAssertTrue(session.requiresNumberMatching)
        let decision = try await manager.respond(authSession: session, action: .approve(number: matchingNumber))

        XCTAssertEqual(decision, .approved)
        let requests = context.http.state.snapshot.requests.dropFirst(start)
        let operations: [Operation] = [.authentication, .pinValidation]
        let actions = try requests.map { try XCTUnwrap($0.value(forHTTPHeaderField: actionHeader)) }
        XCTAssertEqual(actions, operations.map(\.rawValue))
        for (request, operation) in zip(requests, operations) {
            XCTAssertEqual(request.url, account.endpoint)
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

    private static func delete(
        _ account: MSALNativeAuthMFAAccountRecord,
        manager: MSALNativeAuthMFAManager,
        context: MFAIntegrationContext
    ) async throws {
        let parameters = try MSALNativeAuthMFAGraphDeletionOperation.tokenParameters(for: account, correlationId: UUID())
        let token = MSALTokenProviderResult(
            accessToken: "test-graph-token", expiresOn: .distantFuture, scopes: parameters.scopes,
            tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        let provider = MSALNativeAuthMFATokenProviderMock()
        provider.state.withValue { $0.result = .success(token) }
        context.graphHTTP.state.withValue { $0.statusCode = noContent }

        try await manager.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)

        let expectedURL = "https://graph.microsoft.com/v1.0/users/\(account.objectId)"
            + "/authentication/microsoftAuthenticatorMethods/\(account.phoneAppDetailId)"
        let requests = context.graphHTTP.state.snapshot.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE"])
        XCTAssertEqual(requests.first?.url?.absoluteString, expectedURL)
    }
}
