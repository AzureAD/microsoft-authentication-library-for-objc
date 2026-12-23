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

struct MFAAccountLifecycleIntegration<Fixture: MFAIntegrationFixture>: MFAAccountLifecycleEnvironment {
    private typealias Operation = MSALNativeAuthSASPhoneAppOperation
    let deviceToken = Data([0])
    let apnsEnvironment = MSALNativeAuthMFAAPNsEnvironment.production
    let manager: MSALNativeAuthMFAManager
    private let context: MFAIntegrationContext
    private let original: Fixture
    private let replacement: Fixture
    private let replacementAccount: MSALNativeAuthMFAAccountRecord
    private let originalGuid = UUID().uuidString
    private let replacementGuid = UUID().uuidString
    private let originalNumber = "11"
    private let replacementNumber = "22"
    private let noContent = 204

    init(original: Fixture, replacement: Fixture, keychain: MFAIntegrationKeychain) throws {
        let context = try original.makeContext(keychain: keychain, initialState: MSALNativeAuthMFAStoredState())
        self.context = context
        self.manager = context.makeManager()
        self.original = original
        self.replacement = replacement
        var newAccount = replacement.account
        XCTAssertEqual(newAccount.objectId, original.account.objectId)
        XCTAssertEqual(newAccount.tenantId, original.account.tenantId)
        XCTAssertNotEqual(newAccount.phoneAppDetailId, original.account.phoneAppDetailId)
        newAccount.secret = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
        replacementAccount = newAccount
    }

    func stopDeliveringPushes() {
        context.http.state.withValue { $0.respondToRequest = nil }
    }

    func manualEntry(
        for enrollment: MFAAccountEnrollment,
        onValidation: @escaping MFAAccountValidationHandler
    ) async throws -> MSALNativeAuthMFARegistrationParameters {
        let fixture = enrollment == .original ? original : replacement
        let account = enrollment == .original ? original.account : replacementAccount
        XCTAssertEqual(try context.storage.load().activatedToken, fixture.token)
        try assertSASRequests(expected: enrollment == .original ? [] : fullRound)
        context.http.state.withValue {
            $0.respondToRequest = { request in
                try await fixture.enrollmentResponse(for: request, account: account) {
                    try await onValidation(fixture.validationPush(for: account))
                }
            }
        }
        return MSALNativeAuthMFARegistrationParameters(activationCode: fixture.activationCode, activationURL: fixture.activationURL)
    }

    func restart(after change: MFAAccountLifecycleChange) throws -> MSALNativeAuthMFAManager {
        stopDeliveringPushes()
        switch change {
        case .enrolled(let enrollment, let registration):
            let isFirst = enrollment == .original
            let account = isFirst ? original.account : replacementAccount
            XCTAssertEqual(registration.registrationId, account.phoneAppDetailId)
            XCTAssertEqual(registration.username, account.username)
            XCTAssertEqual(registration.accountName, account.name)
            let persisted = try context.storage.load()
            XCTAssertTrue(persisted.accounts.first?.secret == account.secret)
            try assertSASRequests(expected: (isFirst ? [] : fullRound) + enrollmentActions)
        case .deleted:
            assertSingleGraphDeletion()
            try assertSASRequests(expected: fullRound)
        }
        return context.makeManager()
    }

    func signInPush(for enrollment: MFAAccountEnrollment) async throws -> MFATestPush {
        let fixture = enrollment == .original ? original : replacement
        let guid = enrollment == .original ? originalGuid : replacementGuid
        let expectedNumber = enrollment == .original ? originalNumber : replacementNumber
        Self.simulateChallengeAndApproval(fixture, guid: guid, expectedNumber: expectedNumber, context: context)
        return MFATestPush(guid: guid, registrationId: fixture.account.phoneAppDetailId, payload: fixture.push(guid: guid))
    }

    func numberDisplayed(for push: MFATestPush) async throws -> String {
        let previous = push.guid == originalGuid ? [] : fullRound
        try assertSASRequests(expected: previous + enrollmentActions + [Operation.authentication.rawValue])
        return push.guid == originalGuid ? originalNumber : replacementNumber
    }

    func deletionTokenProvider() throws -> any MSALTokenProvider {
        try assertSASRequests(expected: fullRound)
        try assertNumberMatchingRequests(fixture: original, guid: originalGuid)
        XCTAssertTrue(context.graphHTTP.state.snapshot.requests.isEmpty)
        context.graphHTTP.state.withValue { $0.statusCode = noContent }
        return try Self.graphTokenProvider(for: original.account)
    }

    func verifyCompletedLifecycle() throws {
        try assertNumberMatchingRequests(fixture: replacement, guid: replacementGuid)
        try assertSASRequests(expected: fullRound + fullRound)
        assertSingleGraphDeletion()
    }

    private let enrollmentActions = [
        MSALNativeAuthSASActivationOperation.activateNew.rawValue,
        Operation.validateDeviceToken.rawValue,
        MSALNativeAuthSASActivationOperation.confirmActivation.rawValue
    ]
    private var fullRound: [String] { enrollmentActions + [Operation.authentication.rawValue, Operation.pinValidation.rawValue] }
    private static var actionHeader: String { MSALNativeAuthSASPhoneAppRequest.phoneAppActionHeader }

    private func assertSASRequests(expected: [String]) throws {
        let requests = context.http.state.snapshot.requests
        XCTAssertEqual(requests.count, expected.count)
        let actions = try requests.map { request -> String in
            if let action = request.value(forHTTPHeaderField: Self.actionHeader) { return action }
            let envelope = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            return try XCTUnwrap(envelope.child("Body").children.first).name
        }
        XCTAssertEqual(actions, expected)
    }

    private static func simulateChallengeAndApproval(
        _ fixture: any MFAIntegrationFixture,
        guid: String,
        expectedNumber: String,
        context: MFAIntegrationContext
    ) {
        context.http.state.withValue {
            $0.respondToRequest = { request in
                if request.value(forHTTPHeaderField: actionHeader) == Operation.authentication.rawValue {
                    return try fixture.challengeResponse(for: request, guid: guid)
                }
                let payload = try requestPayload(request, operation: .pinValidation)
                guard try payload.value("selectedEntropyNumber") == expectedNumber else {
                    XCTFail("The submitted number does not match the current sign-in challenge")
                    throw MSALNativeAuthMFAError.Reason.invalidNumber
                }
                return try fixture.approvalResponse(for: request)
            }
        }
    }

    private static func requestPayload(_ request: URLRequest, operation: Operation) throws -> MSALNativeAuthMFAXMLElement {
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        return try xml.child("request").child(operation.xmlTags.request)
    }

    private func assertNumberMatchingRequests(
        fixture: any MFAIntegrationFixture,
        guid: String
    ) throws {
        let operations: [Operation] = [.authentication, .pinValidation]
        let requests = context.http.state.snapshot.requests.suffix(operations.count)
        for (request, operation) in zip(requests, operations) {
            XCTAssertEqual(request.url, fixture.account.endpoint)
            let payload = try Self.requestPayload(request, operation: operation)
            let phoneAppContext = try payload.child("phoneAppContext")
            XCTAssertEqual(try phoneAppContext.value("guid"), guid)
            XCTAssertEqual(try phoneAppContext.value("deviceToken"), fixture.token)
            if operation.rawValue == Operation.pinValidation.rawValue {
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

    private func assertSingleGraphDeletion() {
        let account = original.account
        let expectedURL = "https://graph.microsoft.com/v1.0/users/\(account.objectId)"
            + "/authentication/microsoftAuthenticatorMethods/\(account.phoneAppDetailId)"
        let requests = context.graphHTTP.state.snapshot.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE"])
        XCTAssertEqual(requests.first?.url?.absoluteString, expectedURL)
    }
}
