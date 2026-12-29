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

#if DEBUG && targetEnvironment(simulator)
import Network
#endif
import SwiftUI
import UIKit
import AVFoundation
import Combine
import VisionKit
import MSAL

private let sampleBlue = Color(red: 0, green: 0.47, blue: 0.83)

private enum MSALMfaSampleRoute: Hashable
{
    case scanner
    case manualEntry
}

@MainActor
struct MSALMfaSampleAccountsView: View
{
    @StateObject private var model: MSALMfaSampleModel
    @ObservedObject private var pushRegistration: MSALMfaSamplePushRegistration
    @State private var path: [MSALMfaSampleRoute] = []
    @State private var deletionCandidate: MSALMfaSampleRegistration?
    @State private var pendingRegistration: URL?
    @State private var linkRegistrationFailed = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var requestedTestLink = false
    #endif
    private let client: Binding<MSALMfaSampleAppDelegate.Client>?
    private let hasEEID: Bool

    init(sdk: MSALNativeAuthMFAManager, pushRegistration: MSALMfaSamplePushRegistration)
    {
        self.init(
            model: MSALMfaSampleModel(
                sdk: sdk, registerForPush: pushRegistration.register, tokenProvider: MSALMfaSampleWebTokenProvider()
            ),
            pushRegistration: pushRegistration
        )
    }

    init(
        model: MSALMfaSampleModel,
        pushRegistration: MSALMfaSamplePushRegistration? = nil,
        client: Binding<MSALMfaSampleAppDelegate.Client>? = nil,
        hasEEID: Bool = false
    )
    {
        self.client = client
        self.hasEEID = hasEEID
        _model = StateObject(wrappedValue: model)
        self.pushRegistration = pushRegistration ?? MSALMfaSamplePushRegistration()
    }

    var body: some View
    {
        NavigationStack(path: $path)
        {
            VStack(spacing: 0)
            {
                if let client
                {
                    Picker("SAS client", selection: client)
                    {
                        Text("Legacy").tag(MSALMfaSampleAppDelegate.Client.legacy)
                        Text("EEID").tag(MSALMfaSampleAppDelegate.Client.eeid)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .disabled(!hasEEID || !model.canSwitchClient || pushRegistration.isBusy || deletionCandidate != nil || !path.isEmpty)
                    .accessibilityIdentifier("mfa.sasClient")
                    if pushRegistration.hasPendingUpdate
                    {
                        Button("Stop waiting for push update", action: pushRegistration.cancelUpdateWait)
                            .foregroundStyle(sampleBlue)
                            .accessibilityHint("The update can still finish when the validation notification arrives.")
                            .accessibilityIdentifier("mfa.cancelPushUpdateWait")
                    }
                    if !hasEEID
                    {
                        Text("Set MSAL_MFA_EEID_CLIENT_ID to the enrolled app's client ID to enable EEID.")
                            .font(.footnote)
                            .padding(.horizontal)
                    }
                }
                Toggle("Require App Lock for approvals", isOn: $model.requiresAppLock)
                    .padding()
                    .disabled(model.isRespondingToChallenge)
                    .accessibilityIdentifier("mfa.appLock")
                Text("Server-required App Lock always applies, even when this setting is off.")
                    .font(.footnote)
                    .padding(.horizontal)
                if let failure = model.serviceFailure
                {
                    Text(failure).font(.footnote).padding()
                }
                if let failure = model.deletionFailure
                {
                    Text(failure).font(.footnote).padding()
                        .accessibilityIdentifier("mfa.deletionError")
                }
                if linkRegistrationFailed
                {
                    MSALMfaSampleErrorView(error: model.validationError)
                }
                if let failure = pushRegistration.backgroundFailure
                {
                    MSALMfaSampleErrorView(error: .pushRegistration(failure))
                        .padding()
                        .accessibilityIdentifier("mfa.pushRegistrationError")
                }
                MSALMfaSampleAccountsContent(model: model, content: AnyView(accountsContent))
                { id, approve, number in
                    model.respondToChallenge(id: id, approve: approve, number: number)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            .safeAreaInset(edge: .bottom)
            {
                HStack
                {
                    Spacer()
                    Button
                    {
                        cancelChallenge()
                        path.append(.scanner)
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.title.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 64, height: 64)
                            .background(sampleBlue, in: Circle())
                            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                    }
                    .accessibilityLabel("Scan QR code")
                    .accessibilityHint("Opens the camera to scan an account QR code.")
                    .accessibilityIdentifier("mfa.openScanner")
                    .disabled(model.deletingRegistrationId != nil)
                }
                .padding()
            }
            .navigationTitle("Accounts")
            .modifier(MSALMfaSampleNavigationStyle())
            .confirmationDialog(
                "Delete registration?",
                isPresented: Binding(
                    get: { deletionCandidate != nil },
                    set: { if !$0 { deletionCandidate = nil } }
                ),
                titleVisibility: .visible,
                presenting: deletionCandidate
            ) { registration in
                Button("Delete registration", role: .destructive)
                {
                    Task { await model.deleteRegistration(id: registration.id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { registration in
                Text("Delete \(registration.username) from this app and the server? You may need to sign in. "
                    + "Make sure you have another way to sign in before continuing.")
            }
            .onChange(of: path)
            { _, routes in
                model.setAccountsVisible(routes.isEmpty)
                if !routes.isEmpty
                {
                    cancelChallenge()
                }
            }
            .navigationDestination(for: MSALMfaSampleRoute.self)
            { route in
                switch route
                {
                case .scanner:
                    MSALMfaSampleScannerView(model: model, path: $path)
                case .manualEntry:
                    MSALMfaSampleManualEntryView(model: model, path: $path)
                }
            }
        }
        .onOpenURL(perform: handleIncomingURL)
        #if DEBUG && targetEnvironment(simulator)
        .task(id: model.hasRestoredRegistrations)
        {
            guard model.hasRestoredRegistrations, !requestedTestLink else { return }
            let environment = ProcessInfo.processInfo.environment
            guard let portString = environment["MSAL_MFA_TEST_LINK_PORT"],
                  let rawPort = UInt16(portString), rawPort != 0, let port = NWEndpoint.Port(rawValue: rawPort),
                  let nonce = environment["MSAL_MFA_TEST_LINK_NONCE"], UUID(uuidString: nonce) != nil else { return }
            requestedTestLink = true
            guard let url = await Self.receiveSimulatedLink(port: port, nonce: nonce), !Task.isCancelled else { return }
            handleIncomingURL(url)
        }
        #endif
        .alert(
            "Add account from QR code?",
            isPresented: Binding(
                get: { pendingRegistration != nil },
                set: { if !$0 { pendingRegistration = nil } }
            ),
            presenting: pendingRegistration
        ) { url in
            Button("Add account")
            {
                linkRegistrationFailed = false
                Task { linkRegistrationFailed = !(await model.registerQRCode(url.absoluteString)) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Continue only if you started this registration on your own security info page.")
        }
        .tint(.white)
    }

    #if DEBUG && targetEnvironment(simulator)
    private static func receiveSimulatedLink(port: NWEndpoint.Port, nonce: String) async -> URL?
    {
        let connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        let timeout: TimeInterval = 10
        let maximumResponseBytes = 16 * 1024
        connection.start(queue: .main)
        defer { connection.cancel() }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak connection] in connection?.cancel() }
        let response: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                connection.send(content: Data(nonce.utf8), completion: .contentProcessed { error in
                    guard error == nil else { continuation.resume(returning: nil); return }
                    // The runner ends the TCP stream after one URL. Never parse a partial read.
                    connection.receive(minimumIncompleteLength: maximumResponseBytes, maximumLength: maximumResponseBytes) {
                        data, _, complete, error in
                        continuation.resume(returning: error == nil && complete ? data : nil)
                    }
                })
            }
        } onCancel: {
            connection.cancel()
        }
        guard let response else { return nil }
        return simulatedLink(response)
    }

    static func simulatedLink(_ response: Data) -> URL?
    {
        guard let link = String(data: response, encoding: .utf8),
              let url = URL(string: link, encodingInvalidCharacters: false),
              url.absoluteString == link, url.scheme?.lowercased() == "https" else { return nil }
        return url
    }
    #endif

    private func handleIncomingURL(_ url: URL)
    {
        let scheme = url.scheme?.lowercased()
        let registrationScheme = Bundle.main.object(forInfoDictionaryKey: "MSALMfaRegistrationScheme") as? String
        guard scheme == "https" || scheme == registrationScheme else
        {
            _ = MSALPublicClientApplication.handleMSALResponse(url, sourceApplication: nil)
            return
        }
        guard Self.isRegistrationLink(url), pendingRegistration == nil, path.isEmpty,
              deletionCandidate == nil, model.canDeleteRegistration else { return }
        pendingRegistration = url
    }

    static func isRegistrationLink(_ url: URL) -> Bool
    {
        guard let host = url.host?.lowercased(), url.user == nil, url.password == nil, url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        func uniqueValue(_ name: String) -> String?
        {
            let values = items.filter { $0.name == name }
            return values.count == 1 ? values.first?.value : nil
        }
        guard uniqueValue("code")?.isEmpty == false, uniqueValue("url")?.isEmpty == false else { return false }
        if url.scheme?.lowercased() == "https"
        {
            let loginHosts = ["login.microsoftonline.com", "login.chinacloudapi.cn", "login.microsoftonline.us"]
            return loginHosts.contains(host) && (url.port == nil || url.port == 443)
                && url.path(percentEncoded: true).caseInsensitiveCompare("/authenticatorApp/activateAccount") == .orderedSame
                && uniqueValue("accountType")?.lowercased() == "mfa"
        }
        return host == "activate_account" && url.port == nil && url.path(percentEncoded: true).isEmpty
    }

    private var accountsContent: some View
    {
        VStack(spacing: 0)
        {
            if model.registrations.isEmpty
            {
                ContentUnavailableView(
                    "No registrations",
                    systemImage: "person.crop.rectangle",
                    description: Text("Use the QR button to add an account.")
                )
                .accessibilityIdentifier(model.hasRestoredRegistrations ? "mfa.emptyState" : "mfa.registrationListUnavailable")
            }
            else
            {
                VStack(spacing: 0)
                {
                    ForEach(model.registrations)
                    { registration in
                        registrationRow(registration)
                        Divider().padding(.leading, 16)
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground))
            }
            challengeStatus
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .accessibilityIdentifier("mfa.challengeStatus")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var challengeStatus: some View
    {
        if model.isRespondingToChallenge
        {
            Text("Sending your response...")
        }
        else
        {
            switch model.challengeStatus
            {
            case .noPendingChallenge: Text("No pending sign-in request.")
            case .approved: Text("Sign-in request approved.")
            case .denied: Text("Sign-in request denied.")
            case .incorrectNumber:
                Text("The number was incorrect. This sign-in request was denied.")
                Button("Continue") { model.acknowledgeIncorrectNumber() }
            case .invalidNumber: Text("Enter 1-10 digits (0-9).")
            case .requestFailed: Text("Unable to retrieve sign-in requests. Pull down to check again.")
            case .decisionFailed(let message):
                Text(verbatim: message)
                Text("Do not repeat a submitted decision or switch to another response.")
            case .unexpectedResult:
                Text("Unable to confirm your decision. Do not repeat the decision or switch to another response.")
            case nil: Text("Pull down to check for sign-in requests.")
            }
        }
    }

    private func cancelChallenge()
    {
        model.cancelChallengeFlow()
    }

    private func registrationRow(_ registration: MSALMfaSampleRegistration) -> some View
    {
        HStack(spacing: 16)
        {
            Image(systemName: "person.crop.rectangle")
                .font(.title)
                .foregroundStyle(.secondary)
                .frame(width: 52, height: 52)
                .background(Color(uiColor: .systemGray5), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6)
            {
                Text(verbatim: registration.name)
                    .font(.title3)
                Text(verbatim: registration.username)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if model.deletingRegistrationId == registration.id
            {
                ProgressView().accessibilityLabel("Deleting registration")
            }
            else
            {
                Button(role: .destructive)
                {
                    deletionCandidate = registration
                } label: {
                    Image(systemName: "trash").foregroundStyle(.red).padding(8)
                }
                .disabled(!model.canDeleteRegistration)
                .accessibilityLabel("Delete registration for \(registration.username)")
                .accessibilityIdentifier("mfa.deleteRegistration")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mfa.registrationRow")
    }
}

@MainActor
private struct MSALMfaSampleAccountsContent: UIViewControllerRepresentable
{
    @ObservedObject var model: MSALMfaSampleModel
    let content: AnyView
    let onResponse: (UUID, Bool, String) -> Void

    func makeUIViewController(context: Context) -> MSALMfaSampleChallengeAlertController
    {
        MSALMfaSampleChallengeAlertController(model: model, content: content, onResponse: onResponse)
    }

    func updateUIViewController(_ controller: MSALMfaSampleChallengeAlertController, context: Context)
    {
        controller.updateContent(content)
        controller.synchronizePresentation()
    }

    static func dismantleUIViewController(_ controller: MSALMfaSampleChallengeAlertController, coordinator: ())
    {
        controller.cancelRefresh()
    }
}

@MainActor
final class MSALMfaSampleChallengeAlertController: UIViewController, UIScrollViewDelegate
{
    private let model: MSALMfaSampleModel
    private let onResponse: (UUID, Bool, String) -> Void
    private let contentController: UIHostingController<AnyView>
    let refreshControl = UIRefreshControl()
    let scrollView = UIScrollView()
    private var isDraggingAccounts = false
    private(set) var isRefreshPending = false
    private var refreshTask: Task<Void, Never>?
    private var alert: UIAlertController?
    private var displayedPromptID: UUID?
    private var yesAction: UIAlertAction?
    private var isPresenting = false
    private var isDismissing = false
    private var modelObservation: AnyCancellable?
    private var foregroundObservation: AnyCancellable?
    private weak var presentationWindow: UIWindow?
    private var temporarilyHiddenPromptID: UUID?
    private(set) var challengeRedisplayTimer: Timer?

    init(model: MSALMfaSampleModel, content: AnyView, onResponse: @escaping (UUID, Bool, String) -> Void)
    {
        self.model = model
        self.onResponse = onResponse
        contentController = UIHostingController(rootView: content)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder)
    {
        fatalError("Use init(model:content:onResponse:)")
    }

    override func viewDidLoad()
    {
        super.viewDidLoad()
        // Covered SwiftUI content need not redraw. Observe settled model changes directly for modal presentation.
        modelObservation = model.objectWillChange.receive(on: RunLoop.main).sink
        { [weak self] _ in self?.synchronizePresentation() }
        foregroundObservation = NotificationCenter.default.publisher(for: UIScene.didActivateNotification)
            .receive(on: RunLoop.main).sink
        { [weak self] _ in self?.synchronizePresentation() }
        scrollView.delegate = self
        scrollView.alwaysBounceVertical = true
        // SwiftUI already lays out Accounts inside the navigation and bottom safe areas.
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(refreshAccounts), for: .valueChanged)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        addChild(contentController)
        contentController.sizingOptions = .intrinsicContentSize
        contentController.view.backgroundColor = .clear
        contentController.view.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentController.view)
        contentController.didMove(toParent: self)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentController.view.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentController.view.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentController.view.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentController.view.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentController.view.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            contentController.view.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor)
        ])
    }

    func updateContent(_ content: AnyView)
    {
        contentController.rootView = content
    }

    @objc private func refreshAccounts()
    {
        guard refreshTask == nil else { return }
        refreshControl.alpha = 1
        isRefreshPending = true
        startPendingRefresh()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView)
    {
        isDraggingAccounts = true
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool)
    {
        isDraggingAccounts = false
        startPendingRefresh()
        synchronizePresentation()
    }

    private func startPendingRefresh()
    {
        guard isRefreshPending, !isDraggingAccounts, refreshTask == nil else { return }
        isRefreshPending = false
        refreshTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await self.model.refreshChallengeFromAccounts()
            guard !Task.isCancelled else { return }
            // End the owned indicator before presenting UIKit's modal alert.
            self.endRefreshing()
            self.refreshTask = nil
            self.synchronizePresentation()
        }
    }

    func cancelRefresh()
    {
        cancelTemporaryHide()
        isRefreshPending = false
        isDraggingAccounts = false
        if let refreshTask
        {
            refreshTask.cancel()
            self.refreshTask = nil
            model.cancelAccountsRefresh()
        }
        endRefreshing()
    }

    private func endRefreshing()
    {
        refreshControl.alpha = 0
        UIView.performWithoutAnimation
        {
            refreshControl.endRefreshing()
            scrollView.layoutIfNeeded()
            if scrollView.contentOffset.y < 0
            {
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: 0), animated: false)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool)
    {
        super.viewWillDisappear(animated)
        presentationWindow = view.window ?? presentationWindow
        if isRefreshPending || refreshTask != nil
        {
            cancelRefresh()
        }
    }

    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)
        presentationWindow = view.window
        synchronizePresentation()
    }

    func synchronizePresentation()
    {
        if let hiddenID = temporarilyHiddenPromptID, hiddenID != model.challengePrompt?.id
        {
            cancelTemporaryHide()
        }
        guard !isDraggingAccounts, !isRefreshPending, refreshTask == nil, !isPresenting, !isDismissing else { return }
        if let alert, displayedPromptID != model.challengePrompt?.id || temporarilyHiddenPromptID != nil
        {
            alert.view.endEditing(true)
            alert.textFields?.first?.text = ""
            isDismissing = true
            let completion: () -> Void =
            { [weak self] in
                self?.alert = nil
                self?.yesAction = nil
                self?.displayedPromptID = nil
                self?.isDismissing = false
                self?.startChallengeRedisplayTimer()
                self?.synchronizePresentation()
            }
            if alert.isBeingDismissed, let transition = alert.transitionCoordinator
            {
                transition.animate(alongsideTransition: nil) { _ in completion() }
            }
            else
            {
                alert.dismiss(animated: true, completion: completion)
            }
            return
        }
        guard temporarilyHiddenPromptID == nil, alert == nil,
              let prompt = model.challengePrompt, let presenter = presentationHost() else { return }
        if presenter.isBeingPresented || presenter.isBeingDismissed
        {
            presenter.transitionCoordinator?.animate(alongsideTransition: nil)
            { [weak self] _ in self?.synchronizePresentation() }
            return
        }
        endRefreshing()
        let instructions = prompt.session.requiresNumberMatching
            ? String(localized: "Enter the number shown to sign in.")
            : String(localized: "Approve only if you started this sign-in.")
        let alert = UIAlertController(
            title: String(localized: "Are you trying to sign in?"),
            message: "\(prompt.session.accountName)\n\(prompt.session.username)\n\n\(instructions)",
            preferredStyle: .alert
        )
        alert.view.tintColor = .systemBlue
        alert.view.accessibilityIdentifier = "mfa.challengeAlert"
        if prompt.session.requiresNumberMatching
        {
            alert.addTextField
            { [weak self] field in
                field.placeholder = String(localized: "Enter number")
                field.keyboardType = .numberPad
                field.accessibilityIdentifier = "mfa.challengeNumber"
                field.addTarget(self, action: #selector(Self.numberChanged(_:)), for: .editingChanged)
            }
            alert.addAction(UIAlertAction(title: String(localized: "Hide for 3 seconds"), style: .default)
            { [weak self] _ in
                self?.temporarilyHideChallenge()
            })
        }
        alert.addAction(UIAlertAction(title: String(localized: "No, it's not me"), style: .destructive)
        { [weak self] _ in
            self?.onResponse(prompt.id, false, "")
        })
        let yes = UIAlertAction(title: String(localized: "Yes"), style: .default)
        { [weak self, weak alert] _ in
            self?.onResponse(prompt.id, true, alert?.textFields?.first?.text ?? "")
        }
        yes.isEnabled = !prompt.session.requiresNumberMatching
        alert.addAction(yes)
        self.alert = alert
        yesAction = yes
        displayedPromptID = prompt.id
        isPresenting = true
        presenter.present(alert, animated: true)
        { [weak self] in
            self?.isPresenting = false
            self?.synchronizePresentation()
        }
    }

    private func presentationHost() -> UIViewController?
    {
        let window = viewIfLoaded?.window ?? (model.isAcquiringDeletionToken ? presentationWindow : nil)
        guard let window, !window.isHidden, window.windowScene?.activationState == .foregroundActive,
              let root = window.rootViewController else { return nil }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        guard !(top is UIAlertController) else { return nil }
        if top === root { return self }
        return model.isAcquiringDeletionToken ? top : nil
    }

    func temporarilyHideChallenge()
    {
        guard let prompt = model.challengePrompt, prompt.session.requiresNumberMatching,
              displayedPromptID == prompt.id, temporarilyHiddenPromptID == nil else { return }
        temporarilyHiddenPromptID = prompt.id
        synchronizePresentation()
    }

    private func startChallengeRedisplayTimer()
    {
        guard let hiddenID = temporarilyHiddenPromptID, hiddenID == model.challengePrompt?.id,
              challengeRedisplayTimer == nil else { return }
        // Start after dismissal so the browser is unobstructed for the full three seconds.
        let timer = Timer(timeInterval: 3, repeats: false)
        { [weak self] timer in
            MainActor.assumeIsolated
            {
                guard let self, self.challengeRedisplayTimer === timer else { return }
                self.cancelTemporaryHide()
                self.synchronizePresentation()
            }
        }
        challengeRedisplayTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelTemporaryHide()
    {
        challengeRedisplayTimer?.invalidate()
        challengeRedisplayTimer = nil
        temporarilyHiddenPromptID = nil
    }

    @objc private func numberChanged(_ field: UITextField)
    {
        yesAction?.isEnabled = MSALMfaSampleModel.isValidChallengeNumber(field.text ?? "")
    }

}

@MainActor
private struct MSALMfaSampleScannerView: View
{
    @ObservedObject var model: MSALMfaSampleModel
    @Binding var path: [MSALMfaSampleRoute]
    @State private var operation: Task<Void, Never>?
    @State private var cameraAuthorized = false
    @State private var cameraError: String?
    @State private var isVisible = false
    @State private var hasScannedCode = false
    @State private var scanID = UUID()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View
    {
        ScrollView
        {
            VStack(spacing: 24)
            {
                ZStack
                {
                    Rectangle().fill(.white.opacity(0.08))
                    if cameraAuthorized, isVisible, scenePhase == .active
                    {
                        MSALMfaSampleCameraScanner(
                            isRunning: !hasScannedCode && !model.isRegistering,
                            onCode: register,
                            onError: {
                                cameraError = String(localized: "The camera could not scan. Try again or enter the account details manually.")
                            }
                        )
                        .id(scanID)
                    }
                    MSALMfaSampleScanCorners()
                        .stroke(sampleBlue, lineWidth: 3)
                        .padding(16)
                        .allowsHitTesting(false)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 320)
                .padding(.vertical, 24)
                .clipped()
                .accessibilityLabel("QR code camera")

                Text("Your account provider will display a QR code")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                if let cameraError
                {
                    Text(verbatim: cameraError)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("mfa.cameraError")
                }
                if cameraError != nil || model.validationError == .pushRegistration(.notificationsDenied)
                {
                    Button("Open Settings")
                    {
                        if let url = URL(string: UIApplication.openSettingsURLString)
                        {
                            openURL(url)
                        }
                    }
                }
                if model.isRegistering
                {
                    ProgressView("Adding account...")
                        .tint(.white)
                }
                else if hasScannedCode || cameraError != nil
                {
                    Button("Scan again")
                    {
                        model.cancelRegistration()
                        hasScannedCode = false
                        scanID = UUID()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("mfa.retryScan")
                }

                NavigationLink(value: MSALMfaSampleRoute.manualEntry)
                {
                    Text("Enter code manually")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(sampleBlue, in: RoundedRectangle(cornerRadius: 10))
                }
                .disabled(model.isRegistering)
                .accessibilityIdentifier("mfa.openManualEntry")
                MSALMfaSampleErrorView(error: model.validationError)
            }
            .padding(24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.white)
        .background(Color(white: 0.08))
        .navigationTitle("Scan QR code")
        .modifier(MSALMfaSampleNavigationStyle())
        .onAppear { isVisible = true }
        .task(id: "\(scanID)-\(scenePhase)")
        {
            guard scenePhase == .active else { return }
            await authorizeCamera()
        }
        .onDisappear
        {
            isVisible = false
            operation?.cancel()
            operation = nil
            model.cancelRegistration()
        }
    }

    private func authorizeCamera() async
    {
        cameraError = nil
        guard DataScannerViewController.isSupported else
        {
            cameraAuthorized = false
            cameraError = String(localized: "Camera scanning is unavailable on this device. Enter the account details manually.")
            return
        }
        var authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
        {
            authorized = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard !Task.isCancelled else { return }
        cameraAuthorized = authorized && DataScannerViewController.isAvailable
        if !cameraAuthorized
        {
            cameraError = String(localized: "Camera access is unavailable. Allow camera access in Settings or enter the account details manually.")
        }
    }

    private func register(_ qrCode: String)
    {
        guard operation == nil, !hasScannedCode, isVisible, scenePhase == .active else { return }
        hasScannedCode = true
        operation = Task { @MainActor in
            if await model.registerQRCode(qrCode)
            {
                path.removeAll()
            }
            operation = nil
        }
    }
}

@MainActor
private struct MSALMfaSampleManualEntryView: View
{
    @ObservedObject var model: MSALMfaSampleModel
    @Binding var path: [MSALMfaSampleRoute]
    @State private var accountName = ""
    @State private var secret = ""
    @State private var operation: Task<Void, Never>?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable
    {
        case name
        case secret
    }

    var body: some View
    {
        ScrollView
        {
            VStack(alignment: .leading, spacing: 0)
            {
                Text("WORK OR SCHOOL ACCOUNT")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 32)
                    .padding(.bottom, 8)

                VStack(spacing: 0)
                {
                    TextField("Activation URL", text: $accountName)
                        .keyboardType(.URL)
                        .focused($focusedField, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .secret }
                        .accessibilityIdentifier("mfa.activationURL")
                        .padding(16)
                    Divider().padding(.leading, 16)
                    SecureField("Activation code", text: $secret)
                        .focused($focusedField, equals: .secret)
                        .submitLabel(.done)
                        .onSubmit { finish() }
                        .accessibilityIdentifier("mfa.activationCode")
                        .padding(16)
                }
                .font(.title3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .tint(sampleBlue)
                .background(Color(uiColor: .systemBackground))
                .disabled(model.isRegistering)

                Button(action: finish)
                {
                    Text(model.isRegistering ? "Adding account..." : "Finish")
                        .font(.title3)
                        .foregroundStyle(canFinish ? Color.white : Color(uiColor: .secondaryLabel))
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(canFinish ? sampleBlue : Color(uiColor: .systemGray4))
                }
                .disabled(!canFinish)
                .padding(.top, 36)
                .accessibilityIdentifier("mfa.finishManualEntry")

                MSALMfaSampleErrorView(error: model.validationError)
                    .padding(.horizontal, 16)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Add account")
        .modifier(MSALMfaSampleNavigationStyle())
        .onDisappear
        {
            operation?.cancel()
            operation = nil
            model.cancelRegistration()
            secret = ""
            accountName = ""
        }
    }

    private var canFinish: Bool
    {
        operation == nil && !model.isRegistering && MSALMfaSampleModel.canFinish(name: accountName, secret: secret)
    }

    private func finish()
    {
        guard canFinish else { return }
        focusedField = nil
        let enteredName = accountName
        let enteredSecret = secret
        secret = ""
        operation = Task { @MainActor in
            if await model.finishManualEntry(name: enteredName, secret: enteredSecret)
            {
                path.removeAll()
            }
            operation = nil
        }
    }
}

private struct MSALMfaSampleNavigationStyle: ViewModifier
{
    func body(content: Content) -> some View
    {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(sampleBlue, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

private struct MSALMfaSampleErrorView: View
{
    let error: MSALMfaSampleModel.ValidationError?

    var body: some View
    {
        if let error
        {
            Text(verbatim: message(for: error))
                .font(.footnote)
                .accessibilityIdentifier("mfa.registrationError")
        }
    }

    private func message(for error: MSALMfaSampleModel.ValidationError) -> String
    {
        switch error
        {
        case .missingName: return String(localized: "Enter the activation URL shown on the enrollment page.")
        case .missingSecret: return String(localized: "Enter the activation code shown on the enrollment page.")
        case .missingQRCode: return String(localized: "Scan an account QR code.")
        case .registrationFailed:
            return String(localized: "Unable to confirm enrollment. Check the account state before trying again; the service may already have processed it.")
        case .mfaFailure(let message): return message
        case .pushRegistration(let failure):
            switch failure
            {
            case .notificationsDenied: return String(localized: "Enable notifications in Settings to add this account.")
            case .timedOut: return String(localized: "Registration for push notifications timed out. Check your connection and try again.")
            case .invalidConfiguration:
                return String(localized: "The app's APNs environment is not configured. Check the signing and build settings.")
            case .synchronizationFailed:
                return String(localized: "Unable to confirm the push update. The service may already have processed it; reconcile the account before retrying.")
            case .registrationFailed, .missingDeviceToken:
                return String(localized: "Unable to register for push notifications. Check your connection and the app's Push Notifications capability, then try again.")
            }
        case .unexpectedResult:
            return String(localized: "The SDK returned an incomplete registration. Check saved accounts and the service before enrolling again.")
        }
    }
}

private struct MSALMfaSampleScanCorners: Shape
{
    func path(in rect: CGRect) -> Path
    {
        let length = min(rect.width, rect.height) * 0.16
        return Path
        { path in
            for (x, y, dx, dy) in [
                (rect.minX, rect.minY, length, length),
                (rect.maxX, rect.minY, -length, length),
                (rect.minX, rect.maxY, length, -length),
                (rect.maxX, rect.maxY, -length, -length)
            ]
            {
                path.move(to: CGPoint(x: x + dx, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
    }
}
