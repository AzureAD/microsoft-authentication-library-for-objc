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

internal enum MSALNativeAuthSASLegacyActivationOperation: String {
    static let envelopeName = "Envelope"

    case activateNew = "ActivateNew"
    case confirmActivation = "ConfirmActivation"
}

internal class MSALNativeAuthSASLegacyActivationRequest: MSALNativeAuthMFASASRequest {
    private static let namespace = "http://www.phonefactor.com/PfPaWs"
    private static let soapActionHeader = "SOAPAction"
    private static let activationService = "PfPaWs.asmx"

    private let operation: MSALNativeAuthSASLegacyActivationOperation

    init(
        operation: MSALNativeAuthSASLegacyActivationOperation,
        endpoint registrationURL: URL,
        fields: [XML],
        usesEEID: Bool = false,
        makeSessionManager: SessionFactory
    ) throws {
        self.operation = operation
        let base = try usesEEID ? registrationURL : MSALNativeAuthSASEndpointValidator.activation(registrationURL.absoluteString)
        let endpoint = base.lastPathComponent.caseInsensitiveCompare(Self.activationService) == .orderedSame
            ? base : base.appendingPathComponent(Self.activationService)
        let method = XML(name: operation.rawValue, attributes: ["xmlns": Self.namespace], children: fields)
        let envelope = XML(
            name: "soap:" + MSALNativeAuthSASLegacyActivationOperation.envelopeName,
            attributes: ["xmlns:soap": "http://schemas.xmlsoap.org/soap/envelope/"],
            children: [XML(name: "soap:Body", children: [method])]
        )
        let route: any MSALNativeAuthMFASASRoute = usesEEID ? MSALNativeAuthSASEEIDRoute.activation : MSALNativeAuthSASLegacyRoute.activation
        try super.init(
            endpoint: endpoint,
            envelope: envelope,
            headers: usesEEID ? [:] : [Self.soapActionHeader: Self.namespace + "/" + operation.rawValue],
            route: route,
            correlationId: MSALNativeAuthMFAManager.currentOperationCorrelationId ?? UUID(),
            makeSessionManager: makeSessionManager
        )
    }

    func sendSASRequest(isolation: isolated (any Actor)? = #isolation) async throws -> MSALNativeAuthMFASASResponse {
        let response = try await sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self, isolation: isolation)
        return try response.activationResponse(for: operation)
    }
}
