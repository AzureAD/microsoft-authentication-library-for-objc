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

internal protocol MSALNativeAuthSASResponseHandling: Sendable {
    typealias XML = MSALNativeAuthMFAXMLElement
    typealias Response = MSALNativeAuthMFASASResponse

    var allowsDeviceBasedPush: Bool { get }
    var numberMatchingOnly: Bool { get }

    func activationResponse(_ result: Response, operation: MSALNativeAuthSASActivationOperation) throws -> Response
    func validateStatus(_ status: XML, response: XML, operation: MSALNativeAuthSASPhoneAppOperation, requestId: String) throws
    func activationResult(_ response: Response) throws -> MSALNativeAuthSASActivationResult
    func confirmationId(_ response: Response) throws -> String
    func validationResult(_ response: Response) throws -> MSALNativeAuthSASValidationResult
    func validateAccountResults(_ results: [XML]) throws
    func pendingAuthentication(_ response: Response) throws -> MSALNativeAuthSASPendingAuthentication?
    func fetchedChallenge(
        _ response: Response, guid: String, account: MSALNativeAuthMFAAccountRecord?
    ) throws -> MSALNativeAuthSASAuthenticationResult
}

internal extension MSALNativeAuthSASResponseHandling {
    var allowsDeviceBasedPush: Bool { false }
    var numberMatchingOnly: Bool { false }

    func activationResult(_ response: Response) throws -> MSALNativeAuthSASActivationResult {
        try MSALNativeAuthSASActivationResult(xml: response.xml)
    }

    func confirmationId(_ response: Response) throws -> String {
        try response.registrationId()
    }

    func validationResult(_ response: Response) throws -> MSALNativeAuthSASValidationResult {
        try MSALNativeAuthSASValidationResult(xml: response.xml)
    }

    func activationResponse(_ result: Response, operation: MSALNativeAuthSASActivationOperation) throws -> Response {
        try result.activationResponse(for: operation)
    }

    func validateStatus(_ status: XML, response: XML, operation: MSALNativeAuthSASPhoneAppOperation, requestId: String) throws {}

    func validateAccountResults(_ results: [XML]) throws {}
}
