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

internal class MSALNativeAuthSASPhoneAppResponse {
    typealias Response = MSALNativeAuthMFASASResponse
    typealias XML = MSALNativeAuthMFAXMLElement
    private static let successDisposition = "success"

    class func validateStatus(_ status: XML, response: XML, operation: MSALNativeAuthSASPhoneAppOperation, requestId: String) throws {}

    final class func parse(_ envelope: Response, operation: MSALNativeAuthSASPhoneAppOperation, requestId: String) throws -> Response {
        let xml = envelope.xml
        guard xml.name == MSALNativeAuthSASPhoneAppOperation.envelopeName else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        let response = try xml.child("response")
        let status = try response.child("status")
        try self.validateStatus(status, response: response, operation: operation, requestId: requestId)
        guard status.attributes["disposition"] == Self.successDisposition else {
            throw MSALNativeAuthMFAError.Reason.serviceFailure(operation: operation.rawValue, code: Response.rejectedCode)
        }
        return try MSALNativeAuthMFASASResponse(response.child(operation.xmlTags.response))
    }
}
