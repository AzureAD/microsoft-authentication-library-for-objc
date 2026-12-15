// ------------------------------------------------------------------------------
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
// ------------------------------------------------------------------------------

import Foundation
@_implementationOnly import MSAL_Private

internal final class MSALNativeAuthMFASASResponseSerializer: NSObject, MSIDResponseSerialization {
    private typealias Failure = MSALNativeAuthMFAError.Reason
    enum Envelope {
        case raw
        case activation(operation: String)
        case phoneApp(operation: String, responseTag: String)
    }

    private let route: any MSALNativeAuthMFASASRoute
    private let envelope: Envelope

    init(_ route: any MSALNativeAuthMFASASRoute, envelope: Envelope = .raw) {
        self.route = route
        self.envelope = envelope
    }

    func responseObject(for response: HTTPURLResponse?, data: Data?, context: MSIDRequestContext?) throws -> Any {
        guard let response else { throw MSALNativeAuthMFAError.Reason.invalidResponse }
        try route.validateSASResponse(response)

        // Core has already buffered the response. The XML parser also checks the actual byte count.
        guard response.expectedContentLength <= MSALNativeAuthMFAXml.maximumResponseBytes, let data else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        let xml = try MSALNativeAuthMFAXml.parse(data)
        switch envelope {
        case .raw:
            return MSALNativeAuthMFASASResponse(xml)
        case .phoneApp(let operation, let responseTag):
            let response = try xml.child("response")
            guard try response.child("status").attributes["disposition"] == "success" else {
                throw Failure.serviceFailure(operation: operation, code: "Rejected")
            }
            return try MSALNativeAuthMFASASResponse(response.child(responseTag))
        case .activation(let operation):
            return try MSALNativeAuthMFASASResponse(activationResult(in: xml, operation: operation))
        }
    }

    private func activationResult(in xml: MSALNativeAuthMFAXml, operation: String) throws -> MSALNativeAuthMFAXml {
        let body = try xml.child("Body")
        if body.children.contains(where: { $0.name == "Fault" }) {
            throw Failure.serviceFailure(operation: operation, code: "SOAPFault")
        }
        let result = try body.child(operation + "Response")
        let outcome = try result.value(operation + "Result").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["true", "1", "false", "0"].contains(outcome) else { throw Failure.invalidResponse }
        if outcome == "false" || outcome == "0" {
            var code = "Rejected"
            if result.children.contains(where: { $0.name == "error" }),
               let value = try result.child("error").optionalValue("Code") {
                let numericCode = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !numericCode.isEmpty, numericCode.utf8.count <= 10,
                   numericCode.utf8.allSatisfy({ (48...57).contains($0) }) {
                    code = numericCode
                }
            }
            throw Failure.enrollmentRejected(code: code)
        }
        return result
    }
}
