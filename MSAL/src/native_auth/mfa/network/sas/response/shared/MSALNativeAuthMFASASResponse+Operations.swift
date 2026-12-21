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

private typealias Failure = MSALNativeAuthMFAError.Reason

internal enum MSALNativeAuthSASResultCode {
    static let maximumLength = 10
    static let success = "1"
    static let noServiceError = "0"

    static func requireSuccess(_ code: String, operation: String) throws {
        guard code == success else { throw Failure.serviceFailure(operation: operation, code: code) }
    }
}

internal extension MSALNativeAuthMFASASResponse {
    static let registrationIdField = "phoneAppDetailId"
    static let tokenChangeResultField = "deviceTokenChangeResult"
    static let validationResultField = "validationResult"

    func registrationId() throws -> String {
        let registrationId = try xml.value(Self.registrationIdField)
        guard !registrationId.isEmpty else { throw Failure.invalidResponse }
        return registrationId
    }

    func validateTokenChangeStart() throws {
        try requireSuccess(field: Self.tokenChangeResultField, operation: "DeviceTokenChange")
    }

    func requireSuccess(field: String, operation: String) throws {
        try MSALNativeAuthSASResultCode.requireSuccess(resultCode(field: field), operation: operation)
    }

    func resultCode(field: String) throws -> String {
        let code = try xml.value(field)
        guard Int(code) != nil, code.count <= MSALNativeAuthSASResultCode.maximumLength else { throw Failure.invalidResponse }
        // Compare the original spelling: a zero-padded value is not a recognized result code.
        return code
    }
}
