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

private enum ResultCode {
    static let maximumLength = 10
    static let success = "1"
    static let dosPreventerRejected = "100"
    static let noPendingAuthentication = "101"
}

private enum PinValidationResult {
    static let completed = "5"
    static let approved = "6"
    static let denied = "7"
}

internal extension MSALNativeAuthMFASASResponse {
    private static let registrationIdField = "phoneAppDetailId"
    private static let tokenChangeResultField = "deviceTokenChangeResult"
    private static let validationResultField = "validationResult"
    private static let accountAccepted = "Success"

    func registrationId() throws -> String {
        let registrationId = try xml.value(Self.registrationIdField)
        guard !registrationId.isEmpty else { throw Failure.invalidResponse }
        return registrationId
    }

    func validateTokenChangeStart() throws {
        try requireSuccess(field: Self.tokenChangeResultField, operation: "DeviceTokenChange")
    }

    func validateTokenChangeCompletion(registrationId: String) throws {
        let operation = "CompleteDeviceTokenChange"
        try requireSuccess(field: Self.tokenChangeResultField, operation: operation)

        let results = try xml.child("accountValidationResults").children
        guard try results.contains(where: {
            try $0.value(Self.registrationIdField) == registrationId && $0.value(Self.validationResultField) == Self.accountAccepted
        }) else {
            throw Failure.serviceFailure(operation: operation, code: "AccountRejected")
        }
    }

    func numberMatchingDecision() throws -> MSALNativeAuthMFADecision {
        let code = try resultCode(field: Self.validationResultField)
        switch code {
        case PinValidationResult.completed: throw Failure.completedSession
        case PinValidationResult.approved: return .approved
        case PinValidationResult.denied: return .denied
        default: throw Failure.serviceFailure(operation: MSALNativeAuthSASLegacyPhoneAppOperation.pinValidation.rawValue, code: code)
        }
    }

    func validateAuthenticationResult() throws {
        try requireSuccess(field: "authenticationResultResult", operation: MSALNativeAuthSASLegacyPhoneAppOperation.authenticationResult.rawValue)
    }

    private func requireSuccess(field: String, operation: String) throws {
        let code = try resultCode(field: field)
        guard code == ResultCode.success else { throw Failure.serviceFailure(operation: operation, code: code) }
    }

    fileprivate func resultCode(field: String) throws -> String {
        let code = try xml.value(field)
        guard Int(code) != nil, code.count <= ResultCode.maximumLength else { throw Failure.invalidResponse }
        // Compare the original spelling: a zero-padded value is not a recognized result code.
        return code
    }
}

internal extension MSALNativeAuthSASPendingAuthentication {
    init?(response: MSALNativeAuthMFASASResponse) throws {
        let code = try response.resultCode(field: "checkForAuthenticationResult")
        switch code {
        case ResultCode.dosPreventerRejected:
            MSALNativeAuthLogger.log(level: .error, context: nil, format: "Pending MFA discovery rejected the DOS preventer.")
            return nil
        case ResultCode.noPendingAuthentication:
            return nil
        case ResultCode.success:
            break
        default:
            throw Failure.serviceFailure(operation: "CheckForAuthentication", code: code)
        }

        let xml = response.xml
        let host = try xml.value("padUrl")
        guard !host.isEmpty else { return nil }
        let registrationId = try response.registrationId()
        guard let counter = UInt64(try xml.value("oathCounter")) else { throw Failure.invalidResponse }
        try self.init(
            guid: "",
            registrationId: registrationId,
            groupKey: xml.optionalValue("groupKey") ?? "",
            endpoint: MSALNativeAuthSASEndpointValidator.notification(host),
            username: xml.value("username"),
            counter: counter
        )
    }
}
