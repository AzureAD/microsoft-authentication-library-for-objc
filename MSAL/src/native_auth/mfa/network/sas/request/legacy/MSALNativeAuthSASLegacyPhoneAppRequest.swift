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

internal enum MSALNativeAuthSASLegacyPhoneAppOperation: String {
    static let envelopeName = "pfpMessage"

    case validateDeviceToken = "PhoneAppValidateDeviceToken"
    case startDeviceTokenChange = "PhoneAppStartDeviceTokenChangeV2Request"
    case completeDeviceTokenChange = "PhoneAppCompleteDeviceTokenChangeV2Request"
    case checkForAuthentication = "PhoneAppCheckForAuthentication"
    case authentication = "PhoneAppAuthentication"
    case pinValidation = "PhoneAppPinValidation"
    case authenticationResult = "PhoneAppAuthenticationResult"
    case getEndpoints = "PhoneAppGetEndpoints"

    // Only the V2 token-change actions include "Request" in the HTTP header.
    var xmlTags: (request: String, response: String) {
        switch self {
        case .validateDeviceToken:
            return ("phoneAppValidateDeviceTokenRequest", "phoneAppValidateDeviceTokenResponse")
        case .startDeviceTokenChange:
            return ("phoneAppStartDeviceTokenChangeV2Request", "phoneAppStartDeviceTokenChangeV2Response")
        case .completeDeviceTokenChange:
            return ("phoneAppCompleteDeviceTokenChangeV2Request", "phoneAppCompleteDeviceTokenChangeV2Response")
        case .checkForAuthentication:
            return ("phoneAppCheckForAuthenticationRequest", "phoneAppCheckForAuthenticationResponse")
        case .authentication:
            return ("phoneAppAuthenticationRequest", "phoneAppAuthenticationResponse")
        case .pinValidation:
            return ("phoneAppPinValidationRequest", "phoneAppPinValidationResponse")
        case .authenticationResult:
            return ("phoneAppAuthenticationResultRequest", "phoneAppAuthenticationResultResponse")
        case .getEndpoints:
            return ("phoneAppGetEndpointsRequest", "phoneAppGetEndpointsResponse")
        }
    }
}

internal class MSALNativeAuthSASLegacyPhoneAppRequest: MSALNativeAuthMFASASRequest {
    private static let phoneAppActionHeader = "x-ms-mac-action"
    private static let protocolVersion = "1.6"
    private let operation: MSALNativeAuthSASLegacyPhoneAppOperation

    init(
        operation: MSALNativeAuthSASLegacyPhoneAppOperation,
        endpoint: URL,
        fields: [XML],
        headers: [String: String] = [:],
        makeSessionManager: SessionFactory
    ) throws {
        self.operation = operation
        let request = XML(name: operation.xmlTags.request, children: fields)
        var requestHeaders = headers
        requestHeaders[Self.phoneAppActionHeader] = operation.rawValue

        try super.init(
            endpoint: endpoint,
            envelope: Self.makeEnvelope(for: request),
            headers: requestHeaders,
            route: MSALNativeAuthSASLegacyRoute.phoneApp,
            correlationId: MSALNativeAuthMFAManager.currentOperationCorrelationId ?? UUID(),
            makeSessionManager: makeSessionManager
        )
    }

    func sendSASRequest(isolation: isolated (any Actor)? = #isolation) async throws -> MSALNativeAuthMFASASResponse {
        let response = try await sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self, isolation: isolation)
        return try response.phoneAppResponse(for: operation)
    }

    private static func makeEnvelope(for request: XML) -> XML {
        XML(
            name: MSALNativeAuthSASLegacyPhoneAppOperation.envelopeName, attributes: ["version": protocolVersion],
            children: [
                XML(name: "header", children: [
                    XML(name: "source", children: [
                        XML(name: "component", attributes: ["type": "pfsvc", "role": "master"], children: [
                            XML(name: "host", attributes: ["ip": "", "hostname": "", "serverId": ""])
                        ])
                    ])
                ]),
                XML(name: "request", attributes: [
                    "request-id": UUID().uuidString.lowercased(), "async": "0", "response-url": "", "language": "en"
                ], children: [request])
            ]
        )
    }

    static func phoneAppContext(guid: String, token: String, proof: String, needsDos: Bool) -> XML {
        XML(name: "phoneAppContext", children: [
            XML(name: "guid", text: guid), XML(name: "oathCode", text: proof),
            XML(name: "needDosPreventer", text: needsDos ? "yes" : "no"),
            XML(name: "deviceToken", text: token),
            XML(name: "version", text: MSALNativeAuthSASLegacyDeviceMetadata.version),
            XML(name: "osVersion", text: MSALNativeAuthSASLegacyDeviceMetadata.osVersion)
        ])
    }

    static func appLockFields(used: Bool?) -> [XML] {
        guard let used else { return [] }
        let usageKey = "isAppLockUsed"
        return [XML(name: usageKey, text: used ? "yes" : "no")]
    }

    static func routingHeaders(_ account: MSALNativeAuthMFAAccountRecord) -> [String: String] {
        [
            "x-ms-client-tenant-id": account.tenantId, "x-ms-client-replication-scope": account.replicationScope,
            "x-ms-routing-hint": account.routingHint, "x-ms-client-tenant-country-code": account.countryCode
        ]
    }
}
