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
@_implementationOnly import MSAL_Private

// Mock configuration and observations cross the test and manager actors. All access is locked;
// async callbacks are copied out before invocation so reentrant manager calls never hold the lock.
final class MSALNativeAuthMFAMockState<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    var snapshot: Value {
        withValue { $0 }
    }

    @discardableResult
    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

enum MSALNativeAuthMFAMockError: Error {
    case unexpectedCall
}

private func mockResult<Value>(_ result: Result<Value, Error>?, operation: String) throws -> Value {
    guard let result else {
        XCTFail("Unconfigured mock operation: \(operation)")
        throw MSALNativeAuthMFAMockError.unexpectedCall
    }
    return try result.get()
}

final class MSALNativeAuthMFASASClientMock: MSALNativeAuthSASClient {
    enum Call: Equatable, Sendable {
        case activationInput
        case deviceToken(Data, MSALNativeAuthMFAAPNsEnvironment)
        case notification
        case endpoint(String)
        case activate(MSALNativeAuthMFAActivation, String, String)
        case confirm(String, URL)
        case validate(String, String, URL)
        case startTokenChange(String, String, MSALNativeAuthMFAAPNsEnvironment, URL)
        case completeTokenChange(String, String, UInt64, URL)
        case discover(String, String?, URL)
        case authentication(String, String, String?, UInt64?, URL)
        case pin(String, String, Data?)
        case decision(String, Bool, Data?)
        case endpoints(URL)
    }

    struct State: Sendable {
        var isImplemented = true
        var calls: [Call] = []
        var registrationInputs: [MSALNativeAuthMFARegistrationParameters] = []
        var input: Result<MSALNativeAuthMFAActivation, Error>?
        var token: Result<String, Error>?
        var notification: Result<MSALNativeAuthSASNotification?, Error>?
        var endpoint: Result<URL, Error>?
        var activation: Result<MSALNativeAuthSASActivationResult, Error>?
        var confirmation: Result<String, Error>?
        var validation: Result<MSALNativeAuthSASValidationResult, Error>?
        var startTokenChange: Result<Void, Error>?
        var completeTokenChange: Result<Void, Error>?
        var discoveries: [Result<MSALNativeAuthSASPendingAuthentication?, Error>] = []
        var authentications: [Result<MSALNativeAuthSASAuthenticationResult, Error>] = []
        var pin: Result<Void, Error>?
        var decision: Result<Void, Error>?
        var endpoints: Result<MSALNativeAuthSASEndpoints, Error>?
        var onActivate: (@Sendable () async throws -> Void)?
        var onStartTokenChange: (@Sendable (MSALNativeAuthMFAAccountRecord) async throws -> Void)?
        var onAuthentication: (@Sendable () async throws -> Void)?
        var onDecision: (@Sendable () async throws -> Void)?
    }

    let state = MSALNativeAuthMFAMockState(State())

    var isImplemented: Bool { state.snapshot.isImplemented }

    func activationInput(_ parameters: MSALNativeAuthMFARegistrationParameters) throws -> MSALNativeAuthMFAActivation {
        let result = state.withValue { value in
            value.calls.append(.activationInput)
            value.registrationInputs.append(parameters)
            return value.input
        }
        return try mockResult(result, operation: "activationInput")
    }

    func deviceToken(_ data: Data, environment: MSALNativeAuthMFAAPNsEnvironment) throws -> String {
        let result = state.withValue { value in
            value.calls.append(.deviceToken(data, environment))
            return value.token
        }
        return try mockResult(result, operation: "deviceToken")
    }

    func notification(_ payload: [AnyHashable: Any]) throws -> MSALNativeAuthSASNotification? {
        let result = state.withValue { value in
            value.calls.append(.notification)
            return value.notification
        }
        return try mockResult(result, operation: "notification")
    }

    func endpoint(for scope: String, in endpoints: MSALNativeAuthSASEndpoints) throws -> URL {
        let result = state.withValue { value in
            value.calls.append(.endpoint(scope))
            return value.endpoint
        }
        return try mockResult(result, operation: "endpoint")
    }

    func activate(input: MSALNativeAuthMFAActivation, token: String, deviceName: String) async throws -> MSALNativeAuthSASActivationResult {
        let snapshot = state.withValue { value in
            value.calls.append(.activate(input, token, deviceName))
            return value
        }
        try await snapshot.onActivate?()
        return try mockResult(snapshot.activation, operation: "activate")
    }

    func confirmActivation(code: String, endpoint: URL) async throws -> String {
        let result = state.withValue { value in
            value.calls.append(.confirm(code, endpoint))
            return value.confirmation
        }
        return try mockResult(result, operation: "confirmActivation")
    }

    func validateDeviceToken(guid: String, token: String, endpoint: URL) async throws -> MSALNativeAuthSASValidationResult {
        let result = state.withValue { value in
            value.calls.append(.validate(guid, token, endpoint))
            return value.validation
        }
        return try mockResult(result, operation: "validateDeviceToken")
    }

    func startDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, environment: MSALNativeAuthMFAAPNsEnvironment, endpoint: URL
    ) async throws {
        let snapshot = state.withValue { value in
            value.calls.append(.startTokenChange(account.id, token, environment, endpoint))
            return value
        }
        try await snapshot.onStartTokenChange?(account)
        try mockResult(snapshot.startTokenChange, operation: "startDeviceTokenChange")
    }

    func completeDeviceTokenChange(
        account: MSALNativeAuthMFAAccountRecord, token: String, counter: UInt64, endpoint: URL
    ) async throws {
        let result = state.withValue { value in
            value.calls.append(.completeTokenChange(account.id, token, counter, endpoint))
            return value.completeTokenChange
        }
        try mockResult(result, operation: "completeDeviceTokenChange")
    }

    func checkForAuthentication(
        account: MSALNativeAuthMFAAccountRecord, previousToken: String?, endpoint: URL
    ) async throws -> MSALNativeAuthSASPendingAuthentication? {
        let result = state.withValue { value in
            value.calls.append(.discover(account.id, previousToken, endpoint))
            return value.discoveries.isEmpty ? nil : value.discoveries.removeFirst()
        }
        return try mockResult(result, operation: "checkForAuthentication")
    }

    func authentication(
        guid: String, token: String, account: MSALNativeAuthMFAAccountRecord?, counter: UInt64?, endpoint: URL
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        let (result, callback) = state.withValue { value in
            value.calls.append(.authentication(guid, token, account?.id, counter, endpoint))
            return (value.authentications.isEmpty ? nil : value.authentications.removeFirst(), value.onAuthentication)
        }
        try await callback?()
        return try mockResult(result, operation: "authentication")
    }

    func pinValidation(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, number: String, endpoint: URL
    ) async throws {
        let snapshot = state.withValue { value in
            value.calls.append(.pin(challenge.guid, number, challenge.serverContext))
            return value
        }
        try await snapshot.onDecision?()
        try mockResult(snapshot.pin, operation: "pinValidation")
    }

    func authenticationResult(
        challenge: MSALNativeAuthSASAuthenticationResult, token: String,
        account: MSALNativeAuthMFAAccountRecord, approved: Bool, endpoint: URL
    ) async throws {
        let snapshot = state.withValue { value in
            value.calls.append(.decision(challenge.guid, approved, challenge.serverContext))
            return value
        }
        try await snapshot.onDecision?()
        try mockResult(snapshot.decision, operation: "authenticationResult")
    }

    func getEndpoints(endpoint: URL) async throws -> MSALNativeAuthSASEndpoints {
        let result = state.withValue { value in
            value.calls.append(.endpoints(endpoint))
            return value.endpoints
        }
        return try mockResult(result, operation: "getEndpoints")
    }
}

final class MSALNativeAuthMFAStorageMock: MSALNativeAuthMFAStoring {
    struct State: Sendable {
        var stored: MSALNativeAuthMFAStoredState
        var loadCount = 0
        var saveAttempts: [MSALNativeAuthMFAStoredState] = []
        var loadError: Error?
        var saveError: Error?
    }

    let state: MSALNativeAuthMFAMockState<State>

    init(_ stored: MSALNativeAuthMFAStoredState) {
        state = MSALNativeAuthMFAMockState(State(stored: stored))
    }

    func load() throws -> MSALNativeAuthMFAStoredState {
        try state.withValue { value in
            value.loadCount += 1
            if let error = value.loadError { throw error }
            return value.stored
        }
    }

    func save(_ stored: MSALNativeAuthMFAStoredState) throws {
        try state.withValue { value in
            value.saveAttempts.append(stored)
            if let error = value.saveError { throw error }
            value.stored = stored
        }
    }
}

final class MSALNativeAuthMFATokenProviderMock: MSALTokenProvider {
    struct State: Sendable {
        var requests: [MSALTokenProviderParameters] = []
        var result: Result<MSALTokenProviderResult, Error>?
        var onAcquire: (@Sendable () async throws -> Void)?
    }

    let state = MSALNativeAuthMFAMockState(State())

    func getAccessToken(parameters: MSALTokenProviderParameters) async throws -> MSALTokenProviderResult {
        let snapshot = state.withValue { value in
            value.requests.append(parameters)
            return value
        }
        try await snapshot.onAcquire?()
        return try mockResult(snapshot.result, operation: "getAccessToken")
    }
}

final class MSALNativeAuthMFAGraphRequestFactoryMock: Sendable {
    struct State: Sendable {
        let parameters: MSALTokenProviderParameters
        var accounts: [MSALNativeAuthMFAAccountRecord] = []
        var tokens: [MSALTokenProviderResult] = []
        var creationError: Error?
        var result: Result<Void, Error>?
        var onSend: (@Sendable () async throws -> Void)?
    }

    let state: MSALNativeAuthMFAMockState<State>

    init(parameters: MSALTokenProviderParameters) {
        state = MSALNativeAuthMFAMockState(State(parameters: parameters))
    }

    func request(account: MSALNativeAuthMFAAccountRecord) throws -> MSALNativeAuthMFAGraphDeletionRequest {
        try state.withValue { value in
            value.accounts.append(account)
            if let error = value.creationError { throw error }
        }
        return MSALNativeAuthMFAGraphDeletionRequestMock(factory: self)
    }
}

final class MSALNativeAuthMFAGraphDeletionRequestMock: MSALNativeAuthMFAGraphDeletionRequest {
    private let factory: MSALNativeAuthMFAGraphRequestFactoryMock

    init(factory: MSALNativeAuthMFAGraphRequestFactoryMock) {
        self.factory = factory
        super.init(tokenParameters: factory.state.snapshot.parameters)
    }

    override func send(
        tokenResult: MSALTokenProviderResult,
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
        let snapshot = factory.state.withValue { value in
            value.tokens.append(tokenResult)
            return value
        }
        try await snapshot.onSend?()
        try mockResult(snapshot.result, operation: "Graph deletion")
    }
}
