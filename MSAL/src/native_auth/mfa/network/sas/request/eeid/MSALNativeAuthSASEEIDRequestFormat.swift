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

internal struct MSALNativeAuthSASEEIDRequestFormat: MSALNativeAuthSASRequestFormat {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private typealias Route = MSALNativeAuthSASEEIDRoute
    let responses = MSALNativeAuthSASEEIDResponse()
    let clientId: UUID
    let appLockEnabled: Bool
    var activationRoute: any MSALNativeAuthMFASASRoute { Route.activation }
    var phoneAppRoute: any MSALNativeAuthMFASASRoute { Route.phoneApp }

    func activationBinding() throws -> [XML] {
        [XML(name: "BundleId", text: try packageName())]
    }

    var rotationBinding: [XML] {
        [XML(name: "customerAppId", text: clientId.uuidString.lowercased())]
    }

    func packageName() throws -> String {
        guard let identifier = Bundle.main.bundleIdentifier,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalidActivationInput }
        return identifier
    }

    func decisionPayload(_ decision: MSALNativeAuthSASDecision) -> [XML] {
        decision.fields(authenticate: false)
    }
}
