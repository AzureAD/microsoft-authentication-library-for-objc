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

internal struct MSALNativeAuthSASPhoneAppOperation: Sendable {
    static let envelopeName = "pfpMessage"

    static let validateDeviceToken = Self("ValidateDeviceToken")
    static let startDeviceTokenChange = Self("StartDeviceTokenChangeV2", includesRequestSuffix: true)
    static let completeDeviceTokenChange = Self("CompleteDeviceTokenChangeV2", includesRequestSuffix: true)
    static let checkForAuthentication = Self("CheckForAuthentication")
    static let authentication = Self("Authentication")
    static let pinValidation = Self("PinValidation")
    static let authenticationResult = Self("AuthenticationResult")

    let rawValue: String
    let xmlTags: (request: String, response: String)

    init(_ name: String, includesRequestSuffix: Bool = false) {
        let tag = "phoneApp" + name
        xmlTags = (tag + "Request", tag + "Response")
        // Only V2 token-change actions include "Request" in the HTTP header.
        rawValue = "PhoneApp" + name + (includesRequestSuffix ? "Request" : "")
    }
}

internal class MSALNativeAuthSASPhoneAppRequest: MSALNativeAuthMFASASRequest {
    static let phoneAppActionHeader = "x-ms-mac-action"
    static let protocolVersion = "1.6"
    static let requestIdKey = "request-id"
    private let requestId: String
    private let operation: MSALNativeAuthSASPhoneAppOperation

    init(
        operation: MSALNativeAuthSASPhoneAppOperation,
        endpoint: URL,
        fields: [XML],
        headers: [String: String] = [:],
        route: any MSALNativeAuthMFASASRoute,
        makeSessionManager: SessionFactory
    ) throws {
        self.operation = operation
        let requestId = UUID().uuidString.lowercased()
        self.requestId = requestId
        let request = XML(name: operation.xmlTags.request, children: fields)
        var requestHeaders = headers.filter { !$0.value.isEmpty }
        guard requestHeaders.values.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        requestHeaders[Self.phoneAppActionHeader] = operation.rawValue

        try super.init(
            endpoint: endpoint,
            envelope: Self.makeEnvelope(for: request, requestId: requestId),
            headers: requestHeaders,
            route: route,
            correlationId: MSALNativeAuthMFAManager.currentOperationCorrelationId ?? UUID(),
            makeSessionManager: makeSessionManager
        )
    }

    func sendSASRequest(
        using parser: MSALNativeAuthSASPhoneAppResponse.Type,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> MSALNativeAuthMFASASResponse {
        let response = try await sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self, isolation: isolation)
        return try parser.parse(response, operation: operation, requestId: requestId)
    }

    private static func makeEnvelope(for request: XML, requestId: String) -> XML {
        let header = XML(
            name: "header",
            children: [
                XML(
                    name: "source",
                    children: [
                        XML(
                            name: "component",
                            attributes: ["type": "pfsvc", "role": "master"],
                            children: [
                                XML(name: "host", attributes: ["ip": "", "hostname": "", "serverId": ""])
                            ]
                        )
                    ]
                )
            ]
        )
        let attributes = [requestIdKey: requestId, "language": "en", "async": "0", "response-url": ""]
        return XML(
            name: MSALNativeAuthSASPhoneAppOperation.envelopeName,
            attributes: ["version": protocolVersion],
            children: [header, XML(name: "request", attributes: attributes, children: [request])]
        )
    }

    static func decisionContext(guid: String, token: String) -> [XML] {
        [
            phoneAppContext(guid: guid, token: token, proof: "", needsDos: false),
            XML(name: "oathCounter", text: MSALNativeAuthSASDeviceMetadata.counter),
            XML(name: "completedInteractively", text: "yes")
        ]
    }

    static var versionFields: [XML] {
        [
            XML(name: "version", text: MSALNativeAuthSASDeviceMetadata.version),
            XML(name: "osVersion", text: MSALNativeAuthSASDeviceMetadata.osVersion)
        ]
    }

    static func phoneAppContext(guid: String, token: String, proof: String, needsDos: Bool) -> XML {
        XML(
            name: "phoneAppContext",
            children: [
                XML(name: "guid", text: guid),
                XML(name: "oathCode", text: proof),
                XML(name: "needDosPreventer", text: needsDos ? "yes" : "no"),
                XML(name: "deviceToken", text: token)
            ] + versionFields
        )
    }

    static func routingHeaders(_ account: MSALNativeAuthMFAAccountRecord) -> [String: String] {
        [
            "x-ms-client-tenant-id": account.tenantId,
            "x-ms-client-replication-scope": account.replicationScope,
            "x-ms-routing-hint": account.routingHint,
            "x-ms-client-tenant-country-code": account.countryCode
        ]
    }
}
