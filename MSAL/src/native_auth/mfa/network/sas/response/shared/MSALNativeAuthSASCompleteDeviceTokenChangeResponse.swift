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

internal class MSALNativeAuthSASCompleteDeviceTokenChangeResponse {
    typealias Response = MSALNativeAuthMFASASResponse
    typealias XML = MSALNativeAuthMFAXMLElement
    private typealias Failure = MSALNativeAuthMFAError.Reason
    private static let accountAccepted = "Success"

    final class func validate(_ response: Response, registrationId: String) throws {
        let operation = "CompleteDeviceTokenChange"
        try response.requireSuccess(field: Response.tokenChangeResultField, operation: operation)

        let results = try response.xml.child("accountValidationResults").children
        guard try results.contains(where: {
            try $0.value(Response.registrationIdField) == registrationId && $0.value(Response.validationResultField) == Self.accountAccepted
        }) else {
            throw Failure.serviceFailure(operation: operation, code: "AccountRejected")
        }
        try self.validateAccountResults(results)
    }

    class func validateAccountResults(_ results: [XML]) throws {}
}
