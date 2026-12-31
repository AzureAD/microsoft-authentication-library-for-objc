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

import XCTest
import Combine
import SwiftUI
import UIKit
import LocalAuthentication
import UserNotifications
@testable import MSAL
@testable import MSALMfaSdkSample

final class MSALMfaSampleModelTests: XCTestCase
{
    private enum Failure: Error { case detailsLookup }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    func testSimulatedLinkPreservesEncodingAndRejectsInvalidPayloads()
    {
        let link = "https://login.microsoftonline.com/authenticatorApp/activateAccount?accountType=mfa&code=a%2Bb&url=https%3A%2F%2Fexample.invalid"

        let received = MSALMfaSampleAccountsView.simulatedLink(Data(link.utf8))

        XCTAssertEqual(received?.absoluteString, link)
        XCTAssertNil(MSALMfaSampleAccountsView.simulatedLink(Data([0xff])))
        XCTAssertNil(MSALMfaSampleAccountsView.simulatedLink(Data("phonefactor://activate_account".utf8)))
        XCTAssertNil(MSALMfaSampleAccountsView.simulatedLink(Data((link + "\n").utf8)))
    }
    #endif

    @MainActor
    func testUniversalLinkRequiresTrustedLoginHostAndMFAActivation() throws
    {
        let path = "/authenticatorApp/activateAccount"
        let fields = "code=fixture&url=https%3A%2F%2Fexample.invalid%2Ffixture"
        for host in ["login.microsoftonline.com", "login.microsoftonline.us", "login.chinacloudapi.cn"]
        {
            let url = try XCTUnwrap(URL(string: "https://\(host)\(path)?accountType=mfa&\(fields)"))
            XCTAssertTrue(MSALMfaSampleAccountsView.isRegistrationLink(url))
        }

        let route = "https://login.microsoftonline.com\(path)"
        for link in ["\(route)?\(fields)", "\(route)?accountType=msa&\(fields)",
                     "\(route)?accountType=mfa&accountType=mfa&\(fields)",
                     "https://login.microsoftonline.com.example\(path)?accountType=mfa&\(fields)",
                     "https://login.microsoftonline.com:8443\(path)?accountType=mfa&\(fields)",
                     "\(route)/other?accountType=mfa&\(fields)"]
        {
            let url = try XCTUnwrap(URL(string: link))
            XCTAssertFalse(MSALMfaSampleAccountsView.isRegistrationLink(url))
        }
    }

    @MainActor
    func testRegistrationLinkRequiresAnActivationRouteAndUniqueFields() throws
    {
        let route = "phonefactor://activate_account"
        let fields = "code=fixture&url=https%3A%2F%2Fexample.invalid%2Ffixture"
        let valid = try XCTUnwrap(URL(string: "\(route)?\(fields)"))
        XCTAssertTrue(MSALMfaSampleAccountsView.isRegistrationLink(valid))

        for link in ["phonefactor://auth?\(fields)", "\(route)?code=fixture", "\(route)?\(fields)&code=other",
                     "\(route)?\(fields)&url=other", "\(route)?\(fields)#fragment"]
        {
            let url = try XCTUnwrap(URL(string: link))
            XCTAssertFalse(MSALMfaSampleAccountsView.isRegistrationLink(url))
        }
    }

    @MainActor
    func testEmptyRegistrationListRequiresSuccessfulRestore() async
    {
        var shouldFail = false
        let model = makeModel(loadRegistrations: {
            if shouldFail { throw Failure.detailsLookup }
            return []
        })
        XCTAssertFalse(model.hasRestoredRegistrations)

        await model.restoreRegistrations()
        XCTAssertTrue(model.hasRestoredRegistrations)
        XCTAssertTrue(model.registrations.isEmpty)

        shouldFail = true
        await model.restoreRegistrations()
        XCTAssertFalse(model.hasRestoredRegistrations)
        XCTAssertNotNil(model.serviceFailure)
    }

    @MainActor
    func testSuccessfulDeletionSupersedesForegroundRestore() async
    {
        let saved = result()
        let restore = Gate<Void>()
        var suspendRestore = false
        let model = makeModel(loadRegistrations: {
            if suspendRestore { await restore.wait() }
            return [saved]
        })
        await model.restoreRegistrations()
        suspendRestore = true
        let refresh = Task { await model.restoreRegistrations() }
        await fulfillment(of: [restore.entered], timeout: 2)

        await model.deleteRegistration(id: saved.registrationId)
        restore.resume(())
        await refresh.value

        XCTAssertTrue(model.hasRestoredRegistrations)
        XCTAssertTrue(model.registrations.isEmpty)
    }

    @MainActor
    private final class Gate<Value: Sendable>
    {
        private(set) var entered = XCTestExpectation(description: "Operation suspended")
        private var continuation: CheckedContinuation<Value, Never>?
        private var earlyResults: [Value] = []

        func wait() async -> Value
        {
            if !earlyResults.isEmpty { return earlyResults.removeFirst() }
            return await withCheckedContinuation
            {
                continuation = $0
                entered.fulfill()
            }
        }

        func resume(_ value: Value)
        {
            let pending = continuation
            continuation = nil
            entered = XCTestExpectation(description: "Operation suspended")
            // XCTest continues after a timeout, even if the operation hasn't reached wait() yet.
            if let pending { pending.resume(returning: value) }
            else { earlyResults.append(value) }
        }
    }

    @MainActor
    func testGate_resumeBeforeWaitDeliversResultWithoutSuspending() async
    {
        let gate = Gate<Bool>()
        let finished = expectation(description: "Early result delivered")
        gate.resume(false)

        Task {
            let result = await gate.wait()
            XCTAssertFalse(result)
            finished.fulfill()
        }

        await fulfillment(of: [finished], timeout: 2)
    }

    @MainActor
    func testSwitchClient_isolatesStateAndWaitsForPushDelivery() async
    {
        let delegate = MSALMfaSampleAppDelegate(sdk: .shared, eeidClientId: UUID())
        let gate = Gate<[MSALNativeAuthMFAAuthSession]>()
        let legacy = makeModel(handlePush: { _ in await gate.wait() })
        delegate.model = legacy
        legacy.requiresAppLock = true
        let push = delegate.pushRegistration
        let delivery = Task { await legacy.processPush([:]) }
        await fulfillment(of: [gate.entered], timeout: 2)

        delegate.select(.eeid)
        XCTAssertEqual(delegate.client, .legacy)
        gate.resume([])
        _ = await delivery.value
        delegate.select(.eeid)

        XCTAssertEqual(delegate.client, .eeid)
        XCTAssertFalse(delegate.model === legacy)
        XCTAssertFalse(delegate.pushRegistration === push)
        XCTAssertFalse(delegate.model.requiresAppLock)
        delegate.select(.legacy)
        XCTAssertTrue(delegate.model === legacy)
        XCTAssertTrue(delegate.model.requiresAppLock)
    }

    @MainActor
    func testCancelRefresh_doesNotPublishDuringTeardownOrDiscardPendingChallenge() async
    {
        let model = makeModel()
        let challenge = session()
        model.receivePushSessions([challenge])
        await model.presentationTask?.value
        let controller = MSALMfaSampleChallengeAlertController(model: model, content: AnyView(EmptyView()), onResponse: { _, _, _ in })
        var published = false
        let observation = model.objectWillChange.sink { _ in published = true }

        controller.cancelRefresh()

        observation.cancel()
        XCTAssertFalse(published)
        XCTAssertTrue(model.challengePrompt?.session === challenge)
    }

    @MainActor
    func testCancelAccountsRefresh_defersPublicationAndIgnoresLateResult() async
    {
        let discovery = Gate<[MSALNativeAuthMFAAuthSession]>()
        let model = makeModel(loadChallenges: { await discovery.wait() })
        let refresh = Task { await model.refreshChallengeFromAccounts() }
        await fulfillment(of: [discovery.entered], timeout: 2)
        var published = false
        let observation = model.objectWillChange.sink { _ in published = true }

        model.cancelAccountsRefresh()

        observation.cancel()
        XCTAssertFalse(published)
        discovery.resume([session()])
        await refresh.value
        XCTAssertFalse(model.isLoadingChallenge)
        XCTAssertNil(model.challengePrompt)
    }

    @MainActor
    func testActiveRoot_switchingToEEIDRestoresRegistrationsRefreshesAPNsAndPresentsChallenge() async throws
    {
        let legacyReady = expectation(description: "Legacy lifecycle ran")
        let refreshed = expectation(description: "EEID requested an APNs token")
        let saved = result()
        let challenge = session()
        let eeid = makeModel(handlePush: { _ in [challenge] }, loadRegistrations: { [saved] })
        eeid.setApplicationActive(false)
        let legacyPush = MSALMfaSamplePushRegistration(isAuthorized: {
            legacyReady.fulfill()
            return false
        })
        weak var registration: MSALMfaSamplePushRegistration?
        let eeidPush = MSALMfaSamplePushRegistration(
            environment: { .sandbox },
            registerForRemoteNotifications: {
                registration?.didRegister(deviceToken: Data([1]))
                refreshed.fulfill()
            },
            isAuthorized: { true },
            updatePushRegistration: { _, _ in }
        )
        registration = eeidPush
        let delegate = MSALMfaSampleAppDelegate(
            legacy: .init(model: makeModel(), push: legacyPush),
            eeid: .init(model: eeid, push: eeidPush)
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MSALMfaSampleRoot(delegate: delegate, phase: .active))
        window.isHidden = false
        defer { window.isHidden = true }
        await fulfillment(of: [legacyReady], timeout: 2)

        delegate.select(.eeid)
        await fulfillment(of: [refreshed], timeout: 2)

        XCTAssertTrue(delegate.model === eeid)
        XCTAssertEqual(eeid.registrations.map(\.id), [saved.registrationId])
        let handled = await delegate.model.processPush([:])
        await eeid.presentationTask?.value
        XCTAssertTrue(handled)
        XCTAssertTrue(eeid.challengePrompt?.session === challenge)
    }

    @MainActor
    func testCancelUpdateWait_releasesSelectorAndRoutesLateValidationToOriginalClient() async throws
    {
        for origin in [MSALMfaSampleAppDelegate.Client.legacy, .eeid]
        {
            let started = expectation(description: "Start succeeded, waiting for validation")
            let settled = expectation(description: "Active and queued waits settled")
            let (callbacks, sender) = AsyncStream<Void>.makeStream()
            defer { sender.finish() }
            let push = MSALMfaSamplePushRegistration(
                environment: { .sandbox },
                updatePushRegistration: { _, _ in
                    started.fulfill()
                    for await _ in callbacks { return }
                    try Task.checkCancellation()
                }
            )
            var deliveries = 0
            let original = makeModel(handlePush: { _ in
                deliveries += 1
                return []
            })
            let other = makeModel(handlePush: { _ in
                XCTFail("Late validation went to the selected client")
                return []
            })
            let source = MSALMfaSampleAppDelegate.ClientState(model: original, push: push)
            let destination = MSALMfaSampleAppDelegate.ClientState(model: other, push: .init())
            let delegate = MSALMfaSampleAppDelegate(
                legacy: origin == .legacy ? source : destination,
                eeid: origin == .eeid ? source : destination
            )
            delegate.select(origin)
            let next: MSALMfaSampleAppDelegate.Client = origin == .legacy ? .eeid : .legacy
            let update = try XCTUnwrap(push.didRegister(deviceToken: Data([1])))
            await fulfillment(of: [started], timeout: 2)
            let queued = try XCTUnwrap(push.didRegister(deviceToken: Data([2])))
            Task {
                await update.value
                await queued.value
                settled.fulfill()
            }
            delegate.select(next)
            XCTAssertEqual(delegate.client, origin)

            push.cancelUpdateWait()
            await fulfillment(of: [settled], timeout: 2)
            XCTAssertFalse(push.isBusy)
            XCTAssertNil(push.backgroundFailure)
            delegate.select(next)
            XCTAssertEqual(delegate.client, next)

            let legacyURL = "https://mobileappcommunicator.auth.microsoft.com/mac/MobileAppCommunicator.svc"
            let eeidURL = "mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc?ts=true"
            let validation = [
                "type": "validate", "validationScenario": "DeviceTokenChangeV2",
                "url": origin == .legacy ? legacyURL : eeidURL
            ]
            let content = UNMutableNotificationContent()
            content.userInfo = origin == .legacy ? validation : ["data": validation]
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            let completed = expectation(description: "Late validation delivered")
            delegate.processNotification(request) { completed.fulfill() }
            await fulfillment(of: [completed], timeout: 2)
            XCTAssertEqual(deliveries, 1)
            XCTAssertEqual(delegate.client, next)
        }
    }

    @MainActor
    func testNotificationFromBackground_completesOnMainThreadAfterProcessing() async
    {
        for shouldFail in [false, true]
        {
            let delegate = MSALMfaSampleAppDelegate()
            let processed = expectation(description: "Push processed")
            delegate.model = makeModel(handlePush: { _ in
                await Task.yield()
                processed.fulfill()
                if shouldFail { throw Failure.detailsLookup }
                return []
            })
            let completed = expectation(description: "Notification completion on main thread")
            completed.assertForOverFulfill = true

            await Task.detached {
                let request = UNNotificationRequest(identifier: UUID().uuidString, content: UNMutableNotificationContent(), trigger: nil)
                delegate.processNotification(request) {
                    XCTAssertTrue(Thread.isMainThread)
                    completed.fulfill()
                }
            }.value

            await fulfillment(of: [processed, completed], timeout: 2, enforceOrder: true)
        }
    }

    @MainActor
    func testFailedOverlappingPush_discoversOnceAfterConfirmationWithoutReplayingPayload() async
    {
        for failureBeforeConfirmation in [false, true]
        {
            let activation = Gate<MSALNativeAuthMFARegistrationResult>()
            let details = Gate<Void>()
            let replacement = session()
            var pushCalls = 0
            var discoveries = 0
            let model = makeModel(
                loadChallenges: { discoveries += 1; return [replacement] },
                handlePush: { _ in
                    pushCalls += 1
                    await details.wait()
                    throw Failure.detailsLookup
                },
                activate: { _ in await activation.wait() }
            )
            let registration = Task { await model.registerQRCode("replacement") }
            await fulfillment(of: [activation.entered], timeout: 2)
            let push = Task { await model.processPush(["unclassified": "payload"]) }
            await fulfillment(of: [details.entered], timeout: 2)
            if failureBeforeConfirmation
            {
                details.resume(())
                let handled = await push.value
                XCTAssertFalse(handled)
            }
            activation.resume(result())
            let registered = await registration.value
            XCTAssertTrue(registered)
            if !failureBeforeConfirmation
            {
                details.resume(())
                let handled = await push.value
                XCTAssertFalse(handled)
            }
            XCTAssertEqual(pushCalls, 1)
            XCTAssertEqual(discoveries, 1)
            await model.presentationTask?.value
            XCTAssertTrue(model.challengePrompt?.session === replacement)
        }
    }

    @MainActor
    func testEnrollment_keepsCurrentSessionWithoutReplayingPushEvenIfDiscoveryFindsAnotherAccount() async
    {
        let activation = Gate<MSALNativeAuthMFARegistrationResult>()
        let stale = session(activityCheck: { _ in false })
        let current = session()
        let unrelated = session(registrationId: "other", guid: UUID().uuidString)
        var deliveries = [[stale], [current]]
        var pushCalls = 0
        let model = makeModel(
            loadChallenges: { [unrelated] },
            handlePush: { _ in
                pushCalls += 1
                return deliveries.isEmpty ? [] : deliveries.removeFirst()
            },
            activate: { _ in await activation.wait() }
        )
        let registration = Task { await model.registerQRCode("replacement") }
        await fulfillment(of: [activation.entered], timeout: 2)

        // The SDK replaces the registration between deliveries, before the sample consumes its result.
        let beforeConfirmation = await model.processPush([:])
        let afterConfirmation = await model.processPush([:])
        activation.resume(result())
        let registered = await registration.value

        XCTAssertTrue(beforeConfirmation)
        XCTAssertTrue(afterConfirmation)
        XCTAssertTrue(registered)
        XCTAssertEqual(pushCalls, 2)
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === current)
        model.dismissChallenge()
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === unrelated)
        model.dismissChallenge()
        await model.presentationTask?.value
        XCTAssertNil(model.challengePrompt)
    }

    @MainActor
    func testLinkRegistration_blocksScannerUntilActivationCompletes() async
    {
        let activation = Gate<MSALNativeAuthMFARegistrationResult>()
        let model = makeModel(activate: { _ in await activation.wait() })

        let registration = Task { await model.registerQRCode("fixture") }
        await fulfillment(of: [activation.entered], timeout: 2)
        XCTAssertFalse(model.canStartRegistration)

        activation.resume(result())
        let registered = await registration.value
        XCTAssertTrue(registered)
        XCTAssertTrue(model.canStartRegistration)
    }

    @MainActor
    func testPushCompletingAfterEnrollment_isValidatedWithoutReplay() async
    {
        let delivery = Gate<[MSALNativeAuthMFAAuthSession]>()
        let current = session()
        var calls = 0
        let model = makeModel(handlePush: { _ in
            calls += 1
            guard calls == 1 else { return [] }
            return await delivery.wait()
        })
        let push = Task { await model.processPush([:]) }
        await fulfillment(of: [delivery.entered], timeout: 2)

        let registered = await model.registerQRCode("replacement")
        delivery.resume([current])
        let handled = await push.value
        await model.presentationTask?.value

        XCTAssertTrue(registered)
        XCTAssertTrue(handled)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(model.challengePrompt?.session === current)
    }

    @MainActor
    func testPresentation_discardingLastInactiveSessionNotifiesClientPicker() async
    {
        let check = Gate<Bool>()
        let model = makeModel()
        model.receivePushSessions([session(activityCheck: { _ in await check.wait() })])
        await fulfillment(of: [check.entered], timeout: 2)
        XCTAssertFalse(model.canSwitchClient)
        var published = false
        let observation = model.objectWillChange.sink { _ in published = true }

        check.resume(false)
        await model.presentationTask?.value
        observation.cancel()

        XCTAssertTrue(published)
        XCTAssertTrue(model.canSwitchClient)
        XCTAssertNil(model.challengePrompt)
    }

    @MainActor
    func testPresentation_enrollmentDuringActivityCheckRevalidatesBeforeShowingSameGUIDReplacement() async
    {
        let check = Gate<Bool>()
        let original = session(activityCheck: { _ in await check.wait() })
        let replacement = session(registrationId: original.registrationId, guid: original.guid)
        let model = makeModel(loadChallenges: { [replacement] })
        model.receivePushSessions([original])
        await fulfillment(of: [check.entered], timeout: 2)

        let registered = await model.registerQRCode("replacement")
        XCTAssertTrue(registered)
        check.resume(true)

        // The positive result belongs to the previous registration generation.
        await fulfillment(of: [check.entered], timeout: 2)
        XCTAssertNil(model.challengePrompt)
        check.resume(false)
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === replacement)
    }

    @MainActor
    func testPresentation_deletionDuringActivityCheckPreservesNextQueuedRequest() async
    {
        let check = Gate<Bool>()
        let original = session(activityCheck: { _ in await check.wait() })
        let next = session(registrationId: "other", guid: UUID().uuidString)
        let saved = [result(registrationId: original.registrationId), result(registrationId: next.registrationId)]
        let model = makeModel(loadRegistrations: { saved })
        await model.restoreRegistrations()
        model.receivePushSessions([original, next])
        await fulfillment(of: [check.entered], timeout: 2)

        await model.deleteRegistration(id: original.registrationId)
        check.resume(true)
        await model.presentationTask?.value

        XCTAssertEqual(model.registrations.map(\.id), [next.registrationId])
        XCTAssertTrue(model.challengePrompt?.session === next)
    }

    @MainActor
    func testPresentation_rechecksVisibilityAfterActivityCheckAndSkipsInactiveSession() async
    {
        let check = Gate<Bool>()
        let model = makeModel()
        let first = session(activityCheck: { _ in await check.wait() })
        let second = session(registrationId: "other", guid: UUID().uuidString)
        model.receivePushSessions([first, second, second])
        await fulfillment(of: [check.entered], timeout: 2)

        model.setAccountsVisible(false)
        check.resume(true)
        await model.presentationTask?.value
        XCTAssertNil(model.challengePrompt)

        model.setAccountsVisible(true)
        await fulfillment(of: [check.entered], timeout: 2)
        check.resume(false)
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === second)
        model.dismissChallenge()
        await model.presentationTask?.value
        XCTAssertNil(model.challengePrompt)
    }

    @MainActor
    func testCancelledConfirmation_reconcilesGenerationWithoutNavigationOrRecovery() async throws
    {
        let activation = Gate<MSALNativeAuthMFARegistrationResult>()
        let original = session(numberMatching: true)
        let replacement = session()
        let unrelated = session(registrationId: "unrelated", guid: UUID().uuidString)
        var discoveries = 0
        var pushCalls = 0
        let model = makeModel(
            loadChallenges: { discoveries += 1; return [] },
            handlePush: { _ in pushCalls += 1; return [] },
            activate: { _ in await activation.wait() }
        )
        model.receivePushSessions([original])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)
        let decision = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: true, number: "42"))
        await decision.value
        XCTAssertEqual(model.challengeStatus, .incorrectNumber)
        model.receivePushSessions([unrelated])

        let registration = Task { await model.registerQRCode("replacement") }
        await fulfillment(of: [activation.entered], timeout: 2)
        model.cancelRegistration()
        registration.cancel()
        activation.resume(result(name: "Confirmed after navigation"))
        let registered = await registration.value
        XCTAssertFalse(registered)
        XCTAssertEqual(model.registrations.map(\.name), ["Confirmed after navigation"])
        XCTAssertEqual(discoveries, 0)
        XCTAssertEqual(pushCalls, 0)
        model.receivePushSessions([replacement])
        XCTAssertNil(model.challengePrompt)
        XCTAssertEqual(model.challengeStatus, .incorrectNumber)
        model.acknowledgeIncorrectNumber()
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === unrelated)
        model.dismissChallenge()
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === replacement)
    }

    @MainActor
    func testNewerRegistration_supersedesLateConfirmedResult() async
    {
        for newerFinishesFirst in [false, true]
        {
            let olderActivation = Gate<MSALNativeAuthMFARegistrationResult>()
            let newerActivation = Gate<MSALNativeAuthMFARegistrationResult>()
            let current = session()
            var activations = 0
            var discoveries = 0
            let model = makeModel(
                loadChallenges: { discoveries += 1; return [current] },
                activate: { _ in
                    activations += 1
                    if activations == 1 { return await olderActivation.wait() }
                    return await newerActivation.wait()
                }
            )
            let older = Task { await model.registerQRCode("older") }
            await fulfillment(of: [olderActivation.entered], timeout: 2)
            model.cancelRegistration()
            let newer = Task { await model.registerQRCode("newer") }
            await fulfillment(of: [newerActivation.entered], timeout: 2)
            if !newerFinishesFirst
            {
                olderActivation.resume(result(name: "Older"))
                let abandoned = await older.value
                XCTAssertFalse(abandoned)
                XCTAssertEqual(model.registrations.map(\.name), ["Older"])
            }
            newerActivation.resume(result(name: "Newer"))
            let registered = await newer.value
            XCTAssertTrue(registered)
            await model.presentationTask?.value
            XCTAssertTrue(model.challengePrompt?.session === current)
            if newerFinishesFirst
            {
                olderActivation.resume(result(name: "Older"))
                let abandoned = await older.value
                XCTAssertFalse(abandoned)
            }
            XCTAssertEqual(model.registrations.map(\.name), ["Newer"])
            XCTAssertTrue(model.challengePrompt?.session === current)
            XCTAssertEqual(discoveries, 1)
        }
    }

    @MainActor
    func testFailedNewerAttempt_doesNotSuppressOlderConfirmation() async
    {
        let olderActivation = Gate<MSALNativeAuthMFARegistrationResult>()
        var activations = 0
        let model = makeModel(activate: { _ in
            activations += 1
            if activations == 1 { return await olderActivation.wait() }
            throw Failure.detailsLookup
        })
        let older = Task { await model.registerQRCode("older") }
        await fulfillment(of: [olderActivation.entered], timeout: 2)
        model.cancelRegistration()
        let failed = await model.registerQRCode("newer")
        XCTAssertFalse(failed)
        olderActivation.resume(result(name: "Confirmed older request"))
        let abandoned = await older.value
        XCTAssertFalse(abandoned)
        XCTAssertEqual(model.registrations.map(\.name), ["Confirmed older request"])
    }

    @MainActor
    func testCancellationDuringFinalDiscovery_keepsConfirmedAccountWithoutSuccessNavigation() async
    {
        let discovery = Gate<[MSALNativeAuthMFAAuthSession]>()
        let model = makeModel(loadChallenges: { await discovery.wait() })
        let registration = Task { await model.registerQRCode("replacement") }
        await fulfillment(of: [discovery.entered], timeout: 2)
        model.cancelRegistration()
        registration.cancel()
        discovery.resume([session()])
        let registered = await registration.value
        XCTAssertFalse(registered)
        XCTAssertEqual(model.registrations.map(\.id), ["registration"])
        XCTAssertNil(model.challengePrompt)
    }

    @MainActor
    func testLateConfirmation_onlyDeletionOfSameRegistrationSupersedesIt() async throws
    {
        for deletesSameRegistration in [false, true]
        {
            for deletionFails in [false, true]
            {
                let activation = Gate<MSALNativeAuthMFARegistrationResult>()
                let old = result(name: "Old")
                let other = result(name: "Other", registrationId: "other")
                var deletedIds: [String] = []
                let model = makeModel(
                    activate: { _ in await activation.wait() },
                    loadRegistrations: { [old, other] },
                    deleteRegistration: { id in
                        deletedIds.append(id)
                        if deletionFails { throw Failure.detailsLookup }
                    }
                )
                await model.restoreRegistrations()
                model.receivePushSessions([session()])
                await model.presentationTask?.value
                let oldPrompt = try XCTUnwrap(model.challengePrompt)
                let decision = try XCTUnwrap(model.respondToChallenge(id: oldPrompt.id, approve: false, number: ""))
                await decision.value
                let registration = Task { await model.registerQRCode("replacement") }
                await fulfillment(of: [activation.entered], timeout: 2)
                model.cancelRegistration()
                let deletedId = deletesSameRegistration ? "registration" : "other"
                await model.deleteRegistration(id: deletedId)
                XCTAssertEqual(deletedIds, [deletedId])
                activation.resume(result(name: "Late confirmation"))
                let navigates = await registration.value
                XCTAssertFalse(navigates)
                let saved = model.registrations.first { $0.id == "registration" }
                if deletesSameRegistration
                {
                    XCTAssertEqual(saved?.name, deletionFails ? "Old" : nil)
                }
                else
                {
                    XCTAssertEqual(saved?.name, "Late confirmation")
                    let replacement = session()
                    model.receivePushSessions([replacement])
                    await model.presentationTask?.value
                    XCTAssertTrue(model.challengePrompt?.session === replacement)
                }
            }
        }
    }

    @MainActor
    func testCancelledEnrollment_sameGUIDReplacementSurvivesNavigationBeforeConfirmation() async throws
    {
        try await verifyReplacementBeforeConfirmation(submitOriginal: false)
    }

    @MainActor
    func testCancelledEnrollment_submittedOriginalDoesNotBlockSameGUIDReplacement() async throws
    {
        try await verifyReplacementBeforeConfirmation(submitOriginal: true)
    }

    @MainActor
    private func verifyReplacementBeforeConfirmation(submitOriginal: Bool) async throws
    {
        let activation = Gate<MSALNativeAuthMFARegistrationResult>()
        let model = makeModel(activate: { _ in await activation.wait() })
        let original = session()
        let replacement = session(registrationId: original.registrationId, guid: original.guid)
        model.receivePushSessions([original])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)
        XCTAssertTrue(prompt.session === original)
        if submitOriginal
        {
            let decision = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: false, number: ""))
            await decision.value
            XCTAssertEqual(model.challengeStatus, .denied)
        }

        model.setAccountsVisible(false)
        model.cancelChallengeFlow()
        let registration = Task { await model.registerQRCode("replacement") }
        await fulfillment(of: [activation.entered], timeout: 2)
        model.cancelRegistration()
        model.setAccountsVisible(true)
        model.receivePushSessions([original])
        await model.presentationTask?.value
        XCTAssertNil(model.challengePrompt)

        model.receivePushSessions([replacement])
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === replacement)

        activation.resume(result())
        let navigates = await registration.value
        await model.presentationTask?.value
        XCTAssertFalse(navigates)
        XCTAssertTrue(model.challengePrompt?.session === replacement)
    }

    @MainActor
    func testLateConfirmation_doesNotOfferAnotherDecisionAfterReplacementTimesOut() async throws
    {
        let activation = Gate<MSALNativeAuthMFARegistrationResult>()
        let replacement = session()
        let model = makeModel(
            respond: { _, _, _ in throw URLError(.timedOut) },
            loadChallenges: { [replacement] },
            activate: { _ in await activation.wait() }
        )
        let registration = Task { await model.registerQRCode("replacement") }
        await fulfillment(of: [activation.entered], timeout: 2)
        model.cancelRegistration()
        model.receivePushSessions([replacement])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)
        let decision = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: false, number: ""))
        await decision.value

        activation.resume(result())
        let navigates = await registration.value
        await model.refreshChallenge()

        XCTAssertFalse(navigates)
        XCTAssertNil(model.challengePrompt)
        XCTAssertEqual(model.challengeStatus, .noPendingChallenge)
    }

    @MainActor
    func testLateConfirmation_keepsActiveReplacementAheadOfUnrelatedPrompt() async
    {
        let activation = Gate<MSALNativeAuthMFARegistrationResult>()
        let replacement = session()
        let unrelated = session(registrationId: "other", guid: UUID().uuidString)
        let model = makeModel(activate: { _ in await activation.wait() })
        let registration = Task { await model.registerQRCode("replacement") }
        await fulfillment(of: [activation.entered], timeout: 2)
        model.cancelRegistration()
        model.receivePushSessions([replacement, unrelated])
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === replacement)

        activation.resume(result())
        let navigates = await registration.value
        await model.presentationTask?.value

        XCTAssertFalse(navigates)
        XCTAssertTrue(model.challengePrompt?.session === replacement)
        model.dismissChallenge()
        await model.presentationTask?.value
        XCTAssertTrue(model.challengePrompt?.session === unrelated)
    }

    @MainActor
    func testLateConfirmation_skipsInactiveOriginalThroughVisibilityGuard() async
    {
        for accountsVisible in [false, true]
        {
            let activation = Gate<MSALNativeAuthMFARegistrationResult>()
            let check = Gate<Bool>()
            let old = session(activityCheck: { _ in await check.wait() })
            let unrelated = session(registrationId: "other", guid: UUID().uuidString)
            let model = makeModel(activate: { _ in await activation.wait() })
            let registration = Task { await model.registerQRCode("replacement") }
            await fulfillment(of: [activation.entered], timeout: 2)
            model.cancelRegistration()
            model.receivePushSessions([old, unrelated])
            await fulfillment(of: [check.entered], timeout: 2)
            check.resume(true)
            await model.presentationTask?.value
            XCTAssertTrue(model.challengePrompt?.session === old)
            model.setAccountsVisible(accountsVisible)

            activation.resume(result())
            let navigates = await registration.value
            XCTAssertFalse(navigates)
            if !accountsVisible
            {
                XCTAssertNil(model.challengePrompt)
                model.setAccountsVisible(true)
            }
            await fulfillment(of: [check.entered], timeout: 2)
            check.resume(false)
            await model.presentationTask?.value
            XCTAssertTrue(model.challengePrompt?.session === unrelated)
        }
    }

    @MainActor
    func testDeletion_whenUnrelatedPromptShownDuringTokenAcquisition_requeuesAndResumesAtSettlement() async throws
    {
        enum DeletionOutcome { case success, tokenFailure, graphFailure }

        @MainActor
        final class ModelBox
        {
            weak var model: MSALMfaSampleModel?
        }

        let authorityURL = try XCTUnwrap(URL(string: "https://login.microsoftonline.com/tenant-id"))
        for outcome in [DeletionOutcome.success, .tokenFailure, .graphFailure]
        {
            for accountsVisible in [false, true]
            {
                let tokenGate = Gate<Void>()
                let graphGate = Gate<Void>()
                let accountA = result(name: "Account A", registrationId: "registration-a")
                let accountB = result(name: "Account B", registrationId: "registration-b")
                let challengeB = session(registrationId: "registration-b", guid: UUID().uuidString)
                let tokenResult = MSALTokenProviderResult(
                    accessToken: "sample-token",
                    expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
                    scopes: ["https://graph.microsoft.com/.default"],
                    tenantId: "tenant-id",
                    objectId: "object-id",
                    authorityURL: authorityURL,
                    authenticationScheme: "Bearer"
                )
                let box = ModelBox()
                let model = makeModel(
                    loadRegistrations: { [accountA, accountB] },
                    deleteRegistration: { _ in
                        guard let model = await box.model else { return }
                        _ = try await model.acquireDeletionToken {
                            await tokenGate.wait()
                            if outcome == .tokenFailure { throw Failure.detailsLookup }
                            return tokenResult
                        }
                        await graphGate.wait()
                        if outcome == .graphFailure { throw Failure.detailsLookup }
                    }
                )
                box.model = model
                await model.restoreRegistrations()
                let deletion = Task { await model.deleteRegistration(id: "registration-a") }
                await fulfillment(of: [tokenGate.entered], timeout: 2)
                model.receivePushSessions([challengeB])
                await model.presentationTask?.value
                XCTAssertTrue(model.challengePrompt?.session === challengeB)
                if outcome == .tokenFailure
                {
                    model.setAccountsVisible(accountsVisible)
                }
                tokenGate.resume(())
                if outcome != .tokenFailure
                {
                    await fulfillment(of: [graphGate.entered], timeout: 2)
                    XCTAssertNil(model.challengePrompt)
                    model.setAccountsVisible(accountsVisible)
                    graphGate.resume(())
                }
                await deletion.value
                await model.presentationTask?.value
                if accountsVisible
                {
                    XCTAssertTrue(model.challengePrompt?.session === challengeB)
                }
                else
                {
                    XCTAssertNil(model.challengePrompt)
                    model.setAccountsVisible(true)
                    await model.presentationTask?.value
                    XCTAssertTrue(model.challengePrompt?.session === challengeB)
                }
            }
        }
    }

    @MainActor
    func testAppLock_successDuringTemporaryInactivity_approvesWithoutWaitingForReactivation() async throws
    {
        let authentication = Gate<Void>()
        let model = makeModel(respond: { issued, _, config in
            try await XCTUnwrap(config.verifier).verifyAppLock(for: issued)
            return .approved
        }, authenticate: { _ in await authentication.wait() })
        model.receivePushSessions([session(requiresAppLock: true)])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)

        let attempt = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: true, number: ""))
        await fulfillment(of: [authentication.entered], timeout: 2)
        model.setApplicationActive(false)
        authentication.resume(())
        await attempt.value

        XCTAssertEqual(model.challengeStatus, .approved)
    }

    @MainActor
    func testAppLock_backgroundBeforeQueuedSuccess_restoresPromptAndRetriesWithFreshContext() async throws
    {
        let notifications = NotificationCenter()
        let authentication = Gate<Void>()
        var contexts: [LAContext] = []
        var decisions = 0
        let model = makeModel(respond: { issued, _, config in
            try await XCTUnwrap(config.verifier).verifyAppLock(for: issued)
            decisions += 1
            return .approved
        }, authenticate: { context in
            contexts.append(context)
            if contexts.count == 1 { await authentication.wait() }
        }, notifications: notifications)
        model.receivePushSessions([session(requiresAppLock: true)])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)

        let attempt = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: true, number: ""))
        await fulfillment(of: [authentication.entered], timeout: 2)
        model.setApplicationActive(false)
        authentication.resume(())
        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        model.setApplicationActive(true)
        await attempt.value

        XCTAssertEqual(decisions, 0)
        await model.presentationTask?.value
        let restored = try XCTUnwrap(model.challengePrompt)
        XCTAssertTrue(restored.session === prompt.session)
        let retry = try XCTUnwrap(model.respondToChallenge(id: restored.id, approve: true, number: ""))
        await retry.value
        XCTAssertEqual(decisions, 1)
        XCTAssertEqual(contexts.count, 2)
        XCTAssertFalse(contexts.first === contexts.last)
        XCTAssertEqual(model.challengeStatus, .approved)
    }

    @MainActor
    func testAppLock_cancelledTask_rejectsLateSuccessAndRestoresPrompt() async throws
    {
        let authentication = Gate<Void>()
        let model = makeModel(respond: { issued, _, config in
            try await XCTUnwrap(config.verifier).verifyAppLock(for: issued)
            XCTFail("Cancelled verification must not submit a decision")
            return .approved
        }, authenticate: { _ in await authentication.wait() })
        model.receivePushSessions([session(requiresAppLock: true)])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)

        let attempt = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: true, number: ""))
        await fulfillment(of: [authentication.entered], timeout: 2)
        attempt.cancel()
        authentication.resume(())
        await attempt.value
        await model.presentationTask?.value

        XCTAssertTrue(model.challengePrompt?.session === prompt.session)
    }

    @MainActor
    func testAppLock_backgroundAfterSubmission_doesNotCancelDecision() async throws
    {
        let notifications = NotificationCenter()
        let decision = Gate<Void>()
        let model = makeModel(respond: { issued, _, config in
            try await XCTUnwrap(config.verifier).verifyAppLock(for: issued)
            await decision.wait()
            try Task.checkCancellation()
            return .approved
        }, notifications: notifications)
        model.receivePushSessions([session(requiresAppLock: true)])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)

        let attempt = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: true, number: ""))
        await fulfillment(of: [decision.entered], timeout: 2)
        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        decision.resume(())
        await attempt.value

        XCTAssertEqual(model.challengeStatus, .approved)
        XCTAssertNil(model.challengePrompt)
    }

    @MainActor
    func testApproval_capturesAppLockSettingAtTap() async throws
    {
        var captured: Bool?
        let model = makeModel(respond: { _, _, config in captured = config.requiresAppLock; return .approved })
        model.receivePushSessions([session()])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)
        model.requiresAppLock = true

        let task = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: true, number: ""))
        model.requiresAppLock = false
        await task.value

        XCTAssertEqual(captured, true)
    }

    @MainActor
    func testAppLockFailure_restoresOriginalPromptForExplicitRetryOrDenial() async throws
    {
        for retryApproval in [true, false]
        {
            let original = session(requiresAppLock: true)
            var attempts = 0
            var decisions = 0
            let model = makeModel(respond: { issued, action, config in
                if case .approve = action
                {
                    try await XCTUnwrap(config.verifier).verifyAppLock(for: issued)
                    decisions += 1
                    return .approved
                }
                decisions += 1
                return .denied
            }, authenticate: { _ in
                attempts += 1
                if attempts == 1
                {
                    if retryApproval { throw CancellationError() }
                    throw Failure.detailsLookup
                }
            }, loadChallenges: { [original] }, handlePush: { _ in [] })
            await model.refreshChallenge()
            let first = try XCTUnwrap(model.challengePrompt)
            let handled = await model.processPush([:])
            XCTAssertTrue(handled)
            XCTAssertEqual(model.challengePrompt?.id, first.id)
            XCTAssertTrue(first.session.requiresAppLock)

            let approval = try XCTUnwrap(model.respondToChallenge(id: first.id, approve: true, number: ""))
            await approval.value

            XCTAssertEqual(decisions, 0)
            await model.presentationTask?.value
            let restored = try XCTUnwrap(model.challengePrompt)
            XCTAssertTrue(restored.session === original)
            XCTAssertNotEqual(restored.id, first.id)
            XCTAssertNil(model.respondToChallenge(id: first.id, approve: true, number: ""))
            model.dismissChallenge()
            await model.refreshChallenge()
            let refreshed = try XCTUnwrap(model.challengePrompt)
            let retry = try XCTUnwrap(model.respondToChallenge(id: refreshed.id, approve: retryApproval, number: ""))
            await retry.value
            XCTAssertEqual(decisions, 1)
            XCTAssertEqual(attempts, retryApproval ? 2 : 1)
            XCTAssertEqual(model.challengeStatus, retryApproval ? .approved : .denied)
            XCTAssertNil(model.challengePrompt)
        }
    }

    @MainActor
    func testFailureAfterAppLock_doesNotOfferAnotherDecision() async throws
    {
        let original = session()
        let model = makeModel(respond: { issued, _, config in
            try await XCTUnwrap(config.verifier).verifyAppLock(for: issued)
            throw URLError(.timedOut)
        }, loadChallenges: { [original] })
        model.requiresAppLock = true
        model.receivePushSessions([original])
        await model.presentationTask?.value
        let prompt = try XCTUnwrap(model.challengePrompt)

        let approval = try XCTUnwrap(model.respondToChallenge(id: prompt.id, approve: true, number: ""))
        await approval.value

        XCTAssertNil(model.challengePrompt)
        model.receivePushSessions([original])
        await model.refreshChallenge()
        await model.presentationTask?.value
        XCTAssertNil(model.challengePrompt)
    }

    @MainActor
    private func makeModel(
        respond: @escaping MSALMfaSampleModel.Respond = { _, _, _ in .denied },
        authenticate: @escaping @MainActor (LAContext) async throws -> Void = { _ in },
        notifications: NotificationCenter = NotificationCenter(),
        loadChallenges: @escaping () async throws -> [MSALNativeAuthMFAAuthSession] = { [] },
        handlePush: @escaping @MainActor ([AnyHashable: Any]) async throws -> [MSALNativeAuthMFAAuthSession] = { _ in [] },
        activate: ((MSALNativeAuthMFARegistrationParameters) async throws -> MSALNativeAuthMFARegistrationResult)? = nil,
        loadRegistrations: @escaping () async throws -> [MSALNativeAuthMFARegistrationResult] = { [] },
        deleteRegistration: @escaping (String) async throws -> Void = { _ in }
    ) -> MSALMfaSampleModel
    {
        let confirmed = result()
        let model = MSALMfaSampleModel(
            registerForPush: { .init(deviceToken: Data([1]), environment: .sandbox) },
            loadChallenges: loadChallenges,
            handlePush: handlePush,
            respond: respond,
            authenticate: authenticate,
            notifications: notifications,
            activate: activate ?? { _ in confirmed },
            loadRegistrations: loadRegistrations,
            deleteRegistration: deleteRegistration
        )
        model.setApplicationActive(true)
        return model
    }

    private func session(
        registrationId: String = "registration",
        guid: String = "abcdefab-cdef-abcd-efab-cdefabcdefab",
        numberMatching: Bool = false,
        requiresAppLock: Bool = false,
        activityCheck: @escaping @Sendable (MSALNativeAuthMFAAuthSession) async -> Bool = { _ in true }
    ) -> MSALNativeAuthMFAAuthSession
    {
        MSALNativeAuthMFAAuthSession(
            guid: guid, registrationId: registrationId, accountName: "Account",
            username: "account@example.test", requiresNumberMatching: numberMatching, requiresAppLock: requiresAppLock,
            activityCheck: activityCheck
        )
    }

    private func result(name: String = "Confirmed", registrationId: String = "registration") -> MSALNativeAuthMFARegistrationResult
    {
        MSALNativeAuthMFARegistrationResult(
            registrationId: registrationId, accountName: name, username: "account@example.test"
        )
    }
}
