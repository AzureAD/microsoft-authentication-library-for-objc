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

import SwiftUI
import MSAL

@main
@MainActor
struct MSALMfaSdkSampleApp: App
{
    @UIApplicationDelegateAdaptor(MSALMfaSampleAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene
    {
        WindowGroup
        {
            MSALMfaSampleRoot(delegate: appDelegate, phase: scenePhase)
                .onOpenURL { url in
                    _ = MSALPublicClientApplication.handleMSALResponse(url, sourceApplication: nil)
                }
        }
    }
}

@MainActor
private struct MSALMfaSampleRoot: View
{
    @ObservedObject var delegate: MSALMfaSampleAppDelegate
    let phase: ScenePhase

    var body: some View
    {
        let model = delegate.model
        let push = delegate.pushRegistration
        MSALMfaSampleAccountsView(
            model: model,
            pushRegistration: push,
            client: Binding(get: { delegate.client }, set: { delegate.select($0) }),
            hasEEID: delegate.hasEEID
        )
        .id(delegate.client)
        .task(id: phase)
        {
            guard !Task.isCancelled, delegate.model === model else { return }
            model.setApplicationActive(phase == .active)
            guard phase == .active else { return }
            await model.restoreRegistrations()
            guard !Task.isCancelled, delegate.model === model else { return }
            await push.refreshIfAuthorized()
        }
    }
}
