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

internal enum MSALNativeAuthSASLegacyDeviceMetadata {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static var counter: String { String(UInt64(Date().timeIntervalSince1970 / 30)) }
    static var osVersion: String { ProcessInfo.processInfo.operatingSystemVersionString }
}

internal class MSALNativeAuthSASLegacyPhoneAppRequest: MSALNativeAuthMFASASRequest {
    private typealias Failure = MSALNativeAuthMFAError.Reason

    private static let phoneAppActionHeader = "x-ms-mac-action"
    private static let requestSuffix = "Request"
    private let operation: String
    private let responseTag: String

    init(operation: String, endpoint: URL, fields: [XML], headers: [String: String] = [:], makeSessionManager: SessionFactory) throws {
        self.operation = operation
        let tag = operation.prefix(1).lowercased() + operation.dropFirst()
        let operationTag = tag.hasSuffix(Self.requestSuffix) ? String(tag.dropLast(Self.requestSuffix.count)) : tag
        responseTag = operationTag + "Response"
        let body = XML(
            name: "pfpMessage", attributes: ["version": "1.6"],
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
                ], children: [
                    XML(name: operationTag + Self.requestSuffix, children: fields)
                ])
            ]
        )
        var requestHeaders = headers
        requestHeaders[Self.phoneAppActionHeader] = operation
        try super.init(
            endpoint: endpoint, envelope: body, headers: requestHeaders,
            route: MSALNativeAuthMFASASEndpoint.Route.phoneApp, correlationId: MSALNativeAuthMFAManager.currentOperationCorrelationId ?? UUID(),
            makeSessionManager: makeSessionManager
        )
    }

    override func execute(isolation: isolated (any Actor)? = #isolation) async throws -> XML {
        let result = try await super.execute(isolation: isolation)
        let response = try result.child("response")
        guard try response.child("status").attributes["disposition"] == "success" else {
            throw Failure.serviceFailure(operation: operation, code: "Rejected")
        }
        return try response.child(responseTag)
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

    static func routingHeaders(_ account: MSALNativeAuthMFAAccountRecord) -> [String: String] {
        [
            "x-ms-client-tenant-id": account.tenantId, "x-ms-client-replication-scope": account.replicationScope,
            "x-ms-routing-hint": account.routingHint, "x-ms-client-tenant-country-code": account.countryCode
        ]
    }
}
