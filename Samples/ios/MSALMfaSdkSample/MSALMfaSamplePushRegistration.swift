//------------------------------------------------------------------------------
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
//
//------------------------------------------------------------------------------

import Foundation
import Combine
import UIKit
import UserNotifications
import MSAL

@MainActor
final class MSALMfaSamplePushRegistration: ObservableObject
{
    struct Registration
    {
        let deviceToken: Data
        let environment: MSALNativeAuthMFAAPNsEnvironment
    }

    enum Failure: Error, Equatable
    {
        case notificationsDenied
        case registrationFailed
        case missingDeviceToken
        case timedOut
        case invalidConfiguration
        case synchronizationFailed
    }

    @Published private(set) var backgroundFailure: Failure?
    @Published private(set) var isSynchronizationDeferred = false
    private(set) var currentDeviceToken: Data?
    private var isRefreshing = false
    private var updateOperation: UUID?
    private var startedOperation: UUID?
    private var pushUpdate: Task<Result<Void, Error>, Never>?
    private var pendingRegistration: Registration?
    private var readinessWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
    private var timeoutTask: Task<Void, Never>?
    private let environment: @MainActor () throws -> MSALNativeAuthMFAAPNsEnvironment
    private let requestAuthorization: @MainActor () async throws -> Bool
    private let registerForRemoteNotifications: @MainActor () -> Void
    private let waitForTimeout: @MainActor () async throws -> Void
    private let isAuthorized: @MainActor () async -> Bool
    private let isReadyToSynchronize: @MainActor () -> Bool
    private let updatePushRegistration: @MainActor (Data, MSALNativeAuthMFAAPNsEnvironment) async throws -> Void

    init(
        environment: @escaping @MainActor () throws -> MSALNativeAuthMFAAPNsEnvironment = {
            guard let value = Bundle.main.object(forInfoDictionaryKey: "MSALMfaAPNsEnvironment") as? String,
                  let environment = MSALNativeAuthMFAAPNsEnvironment(rawValue: value) else
            {
                throw Failure.invalidConfiguration
            }
            return environment
        },
        requestAuthorization: @escaping @MainActor () async throws -> Bool = {
            try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        },
        registerForRemoteNotifications: @escaping @MainActor () -> Void = {
            UIApplication.shared.registerForRemoteNotifications()
        },
        waitForTimeout: @escaping @MainActor () async throws -> Void = {
            try await Task.sleep(for: .seconds(30))
        },
        isAuthorized: @escaping @MainActor () async -> Bool = {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            switch settings.authorizationStatus
            {
            case .authorized, .provisional, .ephemeral: return true
            default: return false
            }
        },
        isReadyToSynchronize: @escaping @MainActor () -> Bool = {
            UIApplication.shared.applicationState == .active && UIApplication.shared.isRegisteredForRemoteNotifications
        },
        updatePushRegistration: @escaping @MainActor (Data, MSALNativeAuthMFAAPNsEnvironment) async throws -> Void = {
            _, _ in throw Failure.invalidConfiguration
        }
    )
    {
        self.environment = environment
        self.requestAuthorization = requestAuthorization
        self.registerForRemoteNotifications = registerForRemoteNotifications
        self.waitForTimeout = waitForTimeout
        self.isAuthorized = isAuthorized
        self.isReadyToSynchronize = isReadyToSynchronize
        self.updatePushRegistration = updatePushRegistration
    }

    func refreshIfAuthorized() async
    {
        readinessDidChange()
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        guard await isAuthorized(), !Task.isCancelled else { return }
        do
        {
            _ = try environment()
            // Ask Apple again even when a previous callback supplied a cached token.
            _ = try await acquireDeviceToken()
        }
        catch is CancellationError
        {
            return
        }
        catch
        {
            backgroundFailure = (error as? Failure) ?? .registrationFailed
        }
    }

    func register() async throws -> Registration
    {
        try Task.checkCancellation()
        let environment = try environment()
        let authorized: Bool
        do
        {
            authorized = try await requestAuthorization()
        }
        catch is CancellationError
        {
            throw CancellationError()
        }
        catch
        {
            throw Failure.registrationFailed
        }
        try Task.checkCancellation()
        guard authorized else { throw Failure.notificationsDenied }
        if let currentDeviceToken, isReadyToSynchronize()
        {
            didRegister(deviceToken: currentDeviceToken)
        }
        else
        {
            _ = try await acquireDeviceToken()
        }
        while let operation = updateOperation, let update = pushUpdate
        {
            let result = await update.value
            try Task.checkCancellation()
            guard updateOperation == operation else { continue }
            try result.get()
            guard let token = currentDeviceToken else { throw Failure.missingDeviceToken }
            return Registration(deviceToken: token, environment: environment)
        }
        try Task.checkCancellation()
        throw Failure.registrationFailed
    }

    @discardableResult
    func didRegister(deviceToken: Data) -> Task<Void, Never>?
    {
        guard !deviceToken.isEmpty else
        {
            failRegistration(.missingDeviceToken)
            return nil
        }
        currentDeviceToken = deviceToken
        let environment: MSALNativeAuthMFAAPNsEnvironment
        do
        {
            environment = try self.environment()
        }
        catch
        {
            failRegistration((error as? Failure) ?? .invalidConfiguration)
            return nil
        }
        complete(.success(deviceToken))
        readinessDidChange()
        if let pendingRegistration, let pushUpdate,
           pendingRegistration.deviceToken == deviceToken, pendingRegistration.environment == environment
        {
            return Task { _ = await pushUpdate.value }
        }
        let operation = UUID()
        let previousUpdate = pushUpdate
        updateOperation = operation
        pendingRegistration = Registration(deviceToken: deviceToken, environment: environment)
        readinessDidChange()
        let task = Task { @MainActor () -> Result<Void, Error> in
            // Even a failed or superseded update must settle before another SDK mutation starts.
            if let previousUpdate { _ = await previousUpdate.value }
            defer
            {
                if self.startedOperation == operation { self.startedOperation = nil }
                if self.updateOperation == operation
                {
                    self.pendingRegistration = nil
                    self.isSynchronizationDeferred = false
                }
            }
            // A new callback supersedes queued work, never a request already dispatched.
            while self.updateOperation == operation && !self.isReadyToSynchronize()
            {
                self.isSynchronizationDeferred = true
                await withCheckedContinuation { self.readinessWaiters[operation] = $0 }
            }
            guard self.updateOperation == operation else { return .failure(Failure.synchronizationFailed) }
            self.isSynchronizationDeferred = false
            self.startedOperation = operation
            do
            {
                try await self.updatePushRegistration(deviceToken, environment)
                if self.updateOperation == operation
                {
                    self.backgroundFailure = nil
                }
                return .success(())
            }
            catch
            {
                let failure = (error as? Failure) ?? .synchronizationFailed
                if self.updateOperation == operation
                {
                    self.backgroundFailure = failure
                }
                return .failure(failure)
            }
        }
        pushUpdate = task
        return Task { _ = await task.value }
    }

    /// Called on lifecycle and APNs events. Never cancels an already-started SDK update.
    func readinessDidChange()
    {
        let ready = isReadyToSynchronize()
        for id in Array(readinessWaiters.keys) where ready || id != updateOperation
        {
            readinessWaiters.removeValue(forKey: id)?.resume()
        }
        isSynchronizationDeferred = pendingRegistration != nil && !ready && updateOperation != startedOperation
    }

    func didFailToRegister()
    {
        failRegistration(.registrationFailed)
    }

    private func failRegistration(_ failure: Failure)
    {
        updateOperation = nil
        pendingRegistration = nil
        // Keep the task as a serialization barrier for the next successful APNs callback.
        readinessDidChange()
        backgroundFailure = failure
        complete(.failure(failure))
    }

    private func acquireDeviceToken() async throws -> Data
    {
        let id = UUID()
        return try await withTaskCancellationHandler
        {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation
            { continuation in
                waiters[id] = continuation
                guard waiters.count == 1 else { return }
                timeoutTask = Task { @MainActor [weak self, waitForTimeout] in
                    do
                    {
                        try await waitForTimeout()
                        try Task.checkCancellation()
                        self?.complete(.failure(Failure.timedOut))
                    }
                    catch is CancellationError
                    {
                        return
                    }
                    catch
                    {
                        guard !Task.isCancelled else { return }
                        self?.complete(.failure(Failure.registrationFailed))
                    }
                }
                registerForRemoteNotifications()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(id)
            }
        }
    }

    private func cancelWaiter(_ id: UUID)
    {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        if waiters.isEmpty
        {
            timeoutTask?.cancel()
            timeoutTask = nil
        }
    }

    private func complete(_ result: Result<Data, Error>)
    {
        let continuations = Array(waiters.values)
        waiters.removeAll()
        timeoutTask?.cancel()
        timeoutTask = nil
        for continuation in continuations
        {
            continuation.resume(with: result)
        }
    }
}
