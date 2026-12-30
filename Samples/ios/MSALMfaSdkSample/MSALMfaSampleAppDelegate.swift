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

import UIKit
@_spi(MFA) import MSAL
import Combine
import UserNotifications

@MainActor
final class MSALMfaSampleAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject
{
    enum Client: Hashable { case legacy, eeid }

    @MainActor
    final class ClientState
    {
        let push: MSALMfaSamplePushRegistration
        var model: MSALMfaSampleModel

        init(model: MSALMfaSampleModel, push: MSALMfaSamplePushRegistration)
        {
            self.model = model
            self.push = push
        }

        convenience init(sdk: MSALNativeAuthMFAManager, clientId: UUID? = nil)
        {
            let registration = MSALMfaSamplePushRegistration(updatePushRegistration: {
                try await sdk.updatePushRegistration(deviceToken: $0, apnsEnvironment: $1)
            })
            let model = MSALMfaSampleModel(
                sdk: sdk,
                registerForPush: registration.register,
                tokenProvider: MSALMfaSampleWebTokenProvider(clientId: clientId)
            )
            self.init(model: model, push: registration)
        }
    }

    @Published private(set) var client = Client.legacy
    private let legacy: ClientState
    private let eeid: ClientState?
    private var current: ClientState
    var hasEEID: Bool { eeid != nil }
    var pushRegistration: MSALMfaSamplePushRegistration { current.push }
    var model: MSALMfaSampleModel
    {
        get { current.model }
        set { current.model = newValue }
    }

    override convenience init()
    {
        let value = Bundle.main.object(forInfoDictionaryKey: "MSALMfaEEIDClientId") as? String
        self.init(sdk: .shared, eeidClientId: value.flatMap(UUID.init(uuidString:)))
    }

    convenience init(sdk: MSALNativeAuthMFAManager, eeidClientId: UUID? = nil)
    {
        let emptyId = "00000000-0000-0000-0000-000000000000"
        let eeid = eeidClientId.flatMap { id -> ClientState? in
            guard id.uuidString != emptyId else { return nil }
            return ClientState(sdk: .eeid(clientId: id), clientId: id)
        }
        self.init(legacy: ClientState(sdk: sdk), eeid: eeid)
    }

    init(legacy: ClientState, eeid: ClientState?)
    {
        self.legacy = legacy
        current = legacy
        self.eeid = eeid
        super.init()
    }

    func select(_ selection: Client)
    {
        guard selection != client, model.canSwitchClient, !pushRegistration.isBusy,
              let next = selection == .legacy ? legacy : eeid else { return }
        model.setApplicationActive(false)
        current = next
        client = selection
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool
    {
        MSALGlobalConfig.brokerAvailability = .none
        UNUserNotificationCenter.current().delegate = self
        if let payload = launchOptions?[.remoteNotification] as? [AnyHashable: Any]
        {
            let target = destination(for: payload)
            Task { _ = await target.processPush(payload) }
        }
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void)
    {
        process(userInfo) { completionHandler($0 ? .newData : .failed) }
    }

    // The async delegate bridge can invoke UIKit's completion off the main thread.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    )
    {
        processNotification(notification.request) { completionHandler([]) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    )
    {
        processNotification(response.notification.request, completionHandler: completionHandler)
    }

    nonisolated func processNotification(_ request: UNNotificationRequest, completionHandler: @escaping () -> Void)
    {
        let delivery = NotificationDelivery(request: request, completionHandler: completionHandler)
        Task { @MainActor in
            delivery.process(on: self)
        }
    }

    // UserNotifications supplies an unannotated callback. Only the main actor consumes
    // this immutable request and invokes its callback through the single-completion path.
    private struct NotificationDelivery: @unchecked Sendable
    {
        let request: UNNotificationRequest
        let completionHandler: () -> Void

        @MainActor
        func process(on delegate: MSALMfaSampleAppDelegate)
        {
            delegate.process(request.content.userInfo) { _ in completionHandler() }
        }
    }

    private enum PushField
    {
        static let type = "type"
        static let data = "data"
        static let url = "url"
        static let validation = "validate"
        static let eeidPath = "/eeid/mac/MobileAppCommunicator.svc"
    }

    private func destination(for payload: [AnyHashable: Any]) -> MSALMfaSampleModel
    {
        // Validation can outlive client selection. The path only selects a manager;
        // the SDK still validates the endpoint and matches the pending operation.
        let fields = payload[PushField.type] == nil ? (payload[PushField.data] as? [AnyHashable: Any] ?? payload) : payload
        guard let eeid, fields[PushField.type] as? String == PushField.validation,
              let endpoint = fields[PushField.url] as? String else { return model }
        let absolute = endpoint.contains("://") ? endpoint : "https://" + endpoint
        guard let path = URLComponents(string: absolute)?.percentEncodedPath else { return model }
        return path == PushField.eeidPath ? eeid.model : legacy.model
    }

    private func process(_ payload: [AnyHashable: Any], completionHandler: @escaping @MainActor (Bool) -> Void)
    {
        var completion = Optional(completionHandler)
        let target = destination(for: payload)
        let operation = Task { await target.processPush(payload) }
        let deadline = Task
        {
            do { try await Task.sleep(for: .seconds(25)) }
            catch { return }
            operation.cancel()
            let callback = completion
            completion = nil
            callback?(false)
        }
        Task
        {
            let succeeded = await operation.value
            deadline.cancel()
            let callback = completion
            completion = nil
            callback?(succeeded)
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data)
    {
        pushRegistration.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error)
    {
        pushRegistration.didFailToRegister()
    }
}

@MainActor
final class MSALMfaSampleWebTokenProvider: MSALTokenProvider
{
    enum Failure: Error, Equatable, CustomNSError
    {
        case notConfigured
        case noPresentationContext
        case authenticationFailed
        case userCancelled
        case interactionRequired
        case accountMismatch

        static var errorDomain: String { MSALErrorDomain }

        var errorCode: Int
        {
            switch self
            {
            case .userCancelled: return MSALError.userCanceled.rawValue
            case .interactionRequired: return MSALError.interactionRequired.rawValue
            default: return MSALError.internal.rawValue
            }
        }

        var errorUserInfo: [String: Any]
        {
            if self == .accountMismatch
            {
                return [MSALInternalErrorCodeKey: NSNumber(value: MSALInternalError.internalErrorMismatchedUser.rawValue)]
            }
            return [:]
        }
    }

    private var applications: [String: MSALPublicClientApplication] = [:]
    private let clientId: String?

    init(clientId: UUID? = nil)
    {
        self.clientId = clientId?.uuidString ?? (Bundle.main.object(forInfoDictionaryKey: "MSALMfaClientId") as? String)
    }

    func getAccessToken(parameters request: MSALTokenProviderParameters) async throws -> MSALTokenProviderResult
    {
        try Task.checkCancellation()
        let application = try application(for: request)
        let accounts: [MSALAccount]? = try application.allAccounts()
        if let account = accounts?.first(where: {
            if request.tenantId == nil, request.objectId == nil { return accounts?.count == 1 }
            return $0.tenantProfiles?.contains(where: {
                (request.tenantId == nil || $0.tenantId?.caseInsensitiveCompare(request.tenantId ?? "") == .orderedSame)
                    && (request.objectId == nil || $0.identifier?.caseInsensitiveCompare(request.objectId ?? "") == .orderedSame)
            }) == true
        })
        {
            let parameters = MSALSilentTokenParameters(scopes: request.scopes, account: account)
            try Self.configure(parameters, for: request)
            do
            {
                let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MSALResult, Error>) in
                    application.acquireTokenSilent(with: parameters) { result, error in
                        if let result { continuation.resume(returning: result) }
                        else { continuation.resume(throwing: error ?? Failure.authenticationFailed) }
                    }
                }
                try Task.checkCancellation()
                return try Self.tokenResult(result, for: request)
            }
            catch
            {
                let failure = error as NSError
                guard failure.domain == MSALErrorDomain, failure.code == MSALError.interactionRequired.rawValue else { throw error }
            }
        }
        try Task.checkCancellation()
        try Self.requireInteractionAllowed(request)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else
        {
            throw Failure.noPresentationContext
        }
        while let presented = presenter.presentedViewController { presenter = presented }
        let web = Self.webviewParameters(presenter: presenter)
        let parameters = MSALInteractiveTokenParameters(scopes: request.scopes, webviewParameters: web)
        try Self.configure(parameters, for: request)
        parameters.loginHint = request.loginHint
        parameters.promptType = .login
        let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MSALResult, Error>) in
            application.acquireToken(with: parameters) { result, error in
                if let result { continuation.resume(returning: result) }
                else if let error = error as NSError?,
                        error.domain == MSALErrorDomain, error.code == MSALError.userCanceled.rawValue
                {
                    continuation.resume(throwing: Failure.userCancelled)
                }
                else { continuation.resume(throwing: error ?? Failure.authenticationFailed) }
            }
        }
        try Task.checkCancellation()
        return try Self.tokenResult(result, for: request)
    }

    static func configure(_ parameters: MSALTokenParameters, for request: MSALTokenProviderParameters) throws
    {
        parameters.scopes = request.scopes
        parameters.correlationId = request.correlationId
        parameters.claimsRequest = nil
        guard let json = request.claimsRequestJSON else { return }
        var error: NSError?
        let claims: MSALClaimsRequest? = MSALClaimsRequest(jsonString: json, error: &error)
        guard let claims else
        {
            if let error { throw error }
            throw Failure.authenticationFailed
        }
        parameters.claimsRequest = claims
    }

    static func requireInteractionAllowed(_ request: MSALTokenProviderParameters) throws
    {
        guard request.allowsInteraction else { throw Failure.interactionRequired }
    }

    static func tokenResult(_ result: MSALResult, for request: MSALTokenProviderParameters) throws -> MSALTokenProviderResult
    {
        guard let tenantId = result.tenantProfile.tenantId,
              let objectId = result.tenantProfile.claims?["oid"] as? String,
              !tenantId.isEmpty, !objectId.isEmpty else { throw Failure.authenticationFailed }
        guard (request.tenantId == nil || tenantId.caseInsensitiveCompare(request.tenantId ?? "") == .orderedSame),
              (request.objectId == nil || objectId.caseInsensitiveCompare(request.objectId ?? "") == .orderedSame) else
        {
            throw Failure.accountMismatch
        }
        return MSALTokenProviderResult(
            accessToken: result.accessToken, expiresOn: result.expiresOn, scopes: result.scopes,
            tenantId: tenantId, objectId: objectId, authorityURL: result.authority.url,
            authenticationScheme: result.authenticationScheme
        )
    }

    static func webviewParameters(presenter: UIViewController) -> MSALWebviewParameters
    {
        let web = MSALWebviewParameters(authPresentationViewController: presenter)
        // A UIKit-hosted browser allows the sample's MFA alert to appear above the sign-in page.
        web.webviewType = .safariViewController
        web.presentationStyle = .pageSheet
        return web
    }

    private func application(for request: MSALTokenProviderParameters) throws -> MSALPublicClientApplication
    {
        guard let clientId,
              UUID(uuidString: clientId) != nil,
              let bundleId = Bundle.main.bundleIdentifier else { throw Failure.notConfigured }
        if let application = applications[request.authorityURL.absoluteString] { return application }
        let authority = try MSALAuthority(url: request.authorityURL)
        let config = MSALPublicClientApplicationConfig(
            clientId: clientId, redirectUri: "msauth.\(bundleId)://auth", authority: authority
        )
        config.cacheConfig.keychainSharingGroup = bundleId
        let application = try MSALPublicClientApplication(configuration: config)
        applications[request.authorityURL.absoluteString] = application
        return application
    }
}
