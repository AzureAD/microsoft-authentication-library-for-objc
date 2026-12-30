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

internal class MSALNativeAuthSASActivationResponse {
    typealias Response = MSALNativeAuthMFASASResponse
    private static let soapFaultCode = "SOAPFault"
    private static let maximumErrorCodeLength = 10
    private static let errorElement = "error"

    class func parse(_ envelope: Response, operation: MSALNativeAuthSASActivationOperation) throws -> Response {
        let xml = envelope.xml
        guard xml.name == MSALNativeAuthSASActivationOperation.envelopeName else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        let body = try xml.child("Body")
        if body.children.contains(where: { $0.name == "Fault" }) {
            throw MSALNativeAuthMFAError.Reason.serviceFailure(operation: operation.rawValue, code: Self.soapFaultCode)
        }

        let response = try body.child(operation.rawValue + "Response")
        let outcome = try response.value(operation.rawValue + "Result").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch outcome {
        case "true", "1":
            return Response(response)
        case "false", "0":
            let code = try enrollmentRejectionCode(in: response)
            throw MSALNativeAuthMFAError.Reason.enrollmentRejected(code: code)
        default:
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
    }

    private static func enrollmentRejectionCode(in response: MSALNativeAuthMFAXMLElement) throws -> String {
        guard response.children.contains(where: { $0.name == Self.errorElement }),
              let value = try response.child(Self.errorElement).optionalValue("Code") else {
            return Response.rejectedCode
        }

        // Only propagate short numeric codes, never arbitrary service text.
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        guard !code.isEmpty, code.utf8.count <= Self.maximumErrorCodeLength, code.utf8.allSatisfy(digits.contains) else {
            return Response.rejectedCode
        }
        return code
    }
}
