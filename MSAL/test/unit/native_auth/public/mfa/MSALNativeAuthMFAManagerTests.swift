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
// furnished to do so, subject to the following conditions:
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

import XCTest
@_spi(MFA) @testable import MSAL
@_implementationOnly import MSAL_Private

private func captureMFAOperationError<Value: Sendable>(
    _ operation: @Sendable () async throws -> Value
) async -> Error? {
    do {
        _ = try await operation()
        return nil
    } catch {
        return error
    }
}

final class MSALNativeAuthMFAManagerTests: XCTestCase {
    private typealias Failure = MSALNativeAuthMFAError.Reason

    private struct DeviceMetadata: Sendable {
        var name: String? = "Unit Test Device"
        var calls = 0
    }

    private var sas: MSALNativeAuthMFASASClientMock?
    private var storage: MSALNativeAuthMFAStorageMock?
    private var graph: MSALNativeAuthMFAGraphRequestFactoryMock?
    private var provider: MSALNativeAuthMFATokenProviderMock?
    private var device: MSALNativeAuthMFAMockState<DeviceMetadata>?
    private var account: MSALNativeAuthMFAAccountRecord?
    private var endpoint: URL?
    private let guid = "11111111-2222-3333-4444-555555555555"
    private let token = "apns2-00"
    private let serverContext = Data("unit-test-context".utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let account = MSALNativeAuthMFAAccountRecord(
            phoneAppDetailId: "registration-one", name: "Test account", username: "user@example.test",
            secret: "unit-test-secret", groupKey: "unit-test-group",
            tenantId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            objectId: "11111111-aaaa-bbbb-cccc-222222222222",
            endpoint: endpoint, replicationScope: "", routingHint: "", countryCode: "",
            activatedToken: token, dosPreventer: "unit-test-dos"
        )
        self.endpoint = endpoint
        self.account = account
        sas = MSALNativeAuthMFASASClientMock()
        storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
        graph = MSALNativeAuthMFAGraphRequestFactoryMock(parameters: MSALTokenProviderParameters(
            authorityURL: try XCTUnwrap(URL(string: "https://login.example.test/tenant")),
            scopes: ["unit-test-graph-scope"],
            tenantId: account.tenantId, objectId: account.objectId
        ))
        provider = MSALNativeAuthMFATokenProviderMock()
        device = MSALNativeAuthMFAMockState(DeviceMetadata())
    }

    override func tearDownWithError() throws {
        // Break cycles from callbacks that retain the manager or another mock.
        sas?.state.withValue {
            $0.onResolveEndpoint = nil
            $0.onActivate = nil
            $0.onConfirmActivation = nil
            $0.onValidateDeviceToken = nil
            $0.onStartTokenChange = nil
            $0.onCompleteTokenChange = nil
            $0.onAuthentication = nil
            $0.onCheckForAuthentication = nil
            $0.onDecision = nil
        }
        graph?.state.withValue { $0.onSend = nil }
        provider?.state.withValue { $0.onAcquire = nil }
        sas = nil
        storage = nil
        graph = nil
        provider = nil
        device = nil
        account = nil
        endpoint = nil
        try super.tearDownWithError()
    }

    func testPush_whenCallbackURLIsUntrusted_shouldRejectBeforeLoadingAccountsOrCallingSAS() async throws {
        // Arrange
        let manager = try makeManager()
        let payload = ["type": "auth", "guid": guid, "url": "https://example.invalid/pad"]

        // Act
        let error = await captureMFAOperationError { try await manager.handlePushNotification(payload: payload) }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .untrustedEndpoint)
        XCTAssertEqual(try XCTUnwrap(storage).state.snapshot.loadCount, 0)
        XCTAssertTrue(try XCTUnwrap(sas).state.snapshot.calls.isEmpty)
    }

    func testNotificationEndpoint_whenTrusted_shouldNormalizeHostsAndPreserveServiceURLs() throws {
        // Arrange
        let legacy = "https://sas.phonefactor.net/pad"
        let government = "https://sas.microsoft.us:443/pad"
        let china = "https://sas.microsoft.cn/mac/MobileAppCommunicator.svc/"
        let communicator = "https://mobileappcommunicator.auth.microsoft.com/mac/MobileAppCommunicator.svc"
        let routed = communicator + "?su=test&su=other&routingHint=a%2Bb&flag&empty="
        let cases = [
            ("sas.phonefactor.net", legacy),
            ("https://sas.phonefactor.net", legacy),
            ("sas.microsoft.us:443", government),
            (legacy, legacy),
            (government, government),
            (china, china),
            (communicator, communicator),
            (routed, routed)
        ]

        for (input, expected) in cases {
            // Act
            let endpoint = try MSALNativeAuthSASLegacyEndpointValidator.notification(input)

            // Assert
            XCTAssertEqual(endpoint.absoluteString, expected, input)
        }
    }

    func testNotificationEndpoint_whenAuthorityPathOrQueryIsInvalid_shouldReject() {
        // Arrange
        let host = "sas.microsoft.com"
        let service = "https://\(host)"
        let communicator = service + "/mac/MobileAppCommunicator.svc"
        let invalidURLs = [
            "http://\(host)/pad",
            "\(service):8443/pad",
            "https://user:password@\(host)/pad",
            "\(service)/pad#fragment",
            "https://%73as.microsoft.com/pad",
            "%73as.microsoft.com",
            "\(service)?su=test",
            "\(service)/",
            "https://sas.microsoft.com.example.invalid/pad",
            "\(service)/other",
            "\(service)/pad?su=test",
            "https://sas.phonefactor.net/mac/MobileAppCommunicator.svc",
            "\(communicator)/other",
            "\(communicator)?ignored=%0A"
        ]

        for input in invalidURLs {
            // Act
            let result = Result { try MSALNativeAuthSASLegacyEndpointValidator.notification(input) }

            // Assert
            XCTAssertThrowsError(try result.get(), input) { error in
                XCTAssertEqual(error as? Failure, .untrustedEndpoint, input)
            }
        }
    }

    func testPhoneAppEndpoint_whenHostHasNoPath_shouldDefaultToPadOnlyForNotifications() throws {
        // Arrange
        let host = "https://sas.microsoft.com"

        // Act
        let notification = try MSALNativeAuthSASLegacyEndpointValidator.notification(host)
        let direct = Result { try MSALNativeAuthSASLegacyEndpointValidator.phoneApp(host) }

        // Assert
        XCTAssertEqual(notification.absoluteString, host + "/pad")
        XCTAssertThrowsError(try direct.get()) { XCTAssertEqual($0 as? Failure, .untrustedEndpoint) }
    }

    func testLegacyRoutes_whenActivationURLHasServicePath_shouldRejectItForPhoneApp() throws {
        // Arrange
        let endpoint = "https://sas.microsoft.com/PfPaWs.asmx"

        // Act
        let activation = Result { try MSALNativeAuthSASLegacyRoute.activation.url(endpoint) }
        let phoneApp = Result { try MSALNativeAuthSASLegacyRoute.phoneApp.url(endpoint) }

        // Assert
        XCTAssertNoThrow(try activation.get())
        XCTAssertThrowsError(try phoneApp.get()) { XCTAssertEqual($0 as? Failure, .untrustedEndpoint) }
    }

    func testNotification_whenTopLevelTypePresent_shouldNotUseWrappedPayload() throws {
        // Arrange
        let wrapped = enhancedPushFields()
        let client = MSALNativeAuthSASLegacyClient()
        var payload = try legacyValidationPayload()
        payload["data"] = wrapped

        // Act
        let validation = try legacyValidation(payload)
        let unrelated = try MSALNativeAuthSASNotification.parse(["type": "other", "data": wrapped], client: client)
        let malformed = Result { try MSALNativeAuthSASNotification.parse(["type": NSNull(), "data": wrapped], client: client) }

        // Assert
        XCTAssertEqual(validation.scenario, .tokenChange)
        XCTAssertNil(unrelated)
        XCTAssertThrowsError(try malformed.get())
    }

    @MainActor
    func testSASRequest_whenSerializedByCore_shouldPreserveXMLAndActionHeader() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let envelope = MSALNativeAuthMFAXMLElement(name: "request", text: "A&B")
        let correlationId = UUID()
        let request = try MSALNativeAuthMFASASRequest(
            endpoint: endpoint,
            envelope: envelope,
            headers: ["x-ms-mac-action": "GetDetails"],
            route: MSALNativeAuthSASLegacyRoute.phoneApp,
            correlationId: correlationId
        )

        let transport = MSALNativeAuthMFAURLSessionMock()
        transport.state.withValue {
            $0.statusCode = 200
            $0.responseBody = Data("<result>accepted</result>".utf8)
        }
        request.sessionManager.session.invalidateAndCancel()
        request.sessionManager = try XCTUnwrap(MSALNativeAuthMFAURLSessionManagerMock(session: transport))

        let response = try await request.sendMFARequest(expecting: MSALNativeAuthMFASASResponse.self).xml

        let sent = try XCTUnwrap(transport.state.snapshot.requests.first)
        XCTAssertEqual(sent.url, endpoint)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.httpBody, Data("<request>A&amp;B</request>".utf8))
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Type"), "text/xml; charset=utf-8")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "x-ms-mac-action"), "GetDetails")
        XCTAssertEqual(request.context?.correlationId(), correlationId)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "client-request-id"), correlationId.uuidString)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "AppName"), Bundle.main.bundleIdentifier)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "AppVersion"), Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertEqual(response.name, "result")
        XCTAssertEqual(response.text, "accepted")
    }

    private enum EEIDFixture {
        static let gateway = "https://mobileappcommunicator.auth.microsoft.com"
        static let mac = gateway + "/eeid/mac/MobileAppCommunicator.svc?su=sample"
        static let activation = gateway + "/eeid/activatev2/entropy/target/PfPaWs.asmx"

        static func response(_ request: URLRequest, fields: String) throws -> Data {
            let root = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let message = try root.child("request")
            let requestId = try XCTUnwrap(message.attributes["request-id"])
            let operation = try XCTUnwrap(message.children.first).name
            XCTAssertEqual(message.attributes["async"], "0")
            XCTAssertEqual(message.attributes["language"], "en")
            XCTAssertNil(message.attributes["synthetic"])
            let component = try root.child("header").child("source").child("component")
            XCTAssertEqual(component.attributes["type"], "pfsvc")
            XCTAssertEqual(component.attributes["role"], "master")
            XCTAssertEqual(try component.child("host").attributes, ["ip": "", "hostname": "", "serverId": ""])
            XCTAssertEqual(root.attributes["version"], "1.6")
            let tag = String(operation.dropLast("Request".count)) + "Response"
            return Data("""
            <pfpMessage><response request-id="\(requestId)"><status disposition="success"><error-id>0</error-id></status>
            <\(tag)>\(fields)</\(tag)></response></pfpMessage>
            """.utf8)
        }
    }

    private func eeidClient(
        _ session: MSALNativeAuthMFAURLSessionMock,
        clientId: UUID = UUID()
    ) -> MSALNativeAuthSASEEIDClient {
        session.state.withValue {
            $0.statusCode = 200
            $0.responseHeaders = ["Content-Type": "text/xml; charset=utf-8"]
        }
        return MSALNativeAuthSASEEIDClient(clientId: clientId) {
            try XCTUnwrap(MSALNativeAuthMFAURLSessionManagerMock(session: session))
        }
    }

    func testEEIDRoutesRejectCrossProtocolAndAmbiguousPaths() throws {
        let route = MSALNativeAuthSASEEIDRoute.self
        XCTAssertThrowsError(try route.activation.url(EEIDFixture.mac))
        XCTAssertThrowsError(try route.phoneApp.url(EEIDFixture.activation))
        XCTAssertThrowsError(try route.phoneApp.url(EEIDFixture.gateway + "/pad"))
        XCTAssertThrowsError(try route.activation.url(EEIDFixture.activation.replacingOccurrences(of: "entropy", with: "a%2Fb")))
        XCTAssertThrowsError(try MSALNativeAuthSASLegacyEndpointValidator.activation(EEIDFixture.activation))
        XCTAssertThrowsError(try MSALNativeAuthSASLegacyEndpointValidator.notification(EEIDFixture.mac))
    }

    func testEEIDRoutesPreserveOpaqueSegmentsAndRoutingParameters() throws {
        let route = MSALNativeAuthSASEEIDRoute.self
        let activation = EEIDFixture.activation.replacingOccurrences(of: "entropy/target", with: "a.b~c/region%2B1")
        let previousURLLimit = 4_096
        let query = "?ts=true&su=region.1&su=other&routingHint=a%2Bb&flag&empty=&opaque=" + String(repeating: "x", count: previousURLLimit)
        let callback = EEIDFixture.gateway + "/eeid/mac/MobileAppCommunicator.svc" + query

        XCTAssertEqual(try route.activation.url(activation + query).absoluteString, activation + query)
        XCTAssertEqual(try route.notification(String(callback.dropFirst("https://".count))).absoluteString, callback)
    }

    func testEEIDRoutesRejectAmbiguousSegmentsAndControlCharacters() {
        let route = MSALNativeAuthSASEEIDRoute.self
        for segment in ["", ".", "..", "%2e%2E", "a%5Cb", "a%252Fb", "%00"] {
            let input = EEIDFixture.activation.replacingOccurrences(of: "entropy", with: segment)
            XCTAssertThrowsError(try route.activation.url(input), segment)
        }
        XCTAssertThrowsError(try route.phoneApp.url(EEIDFixture.mac + "&hint=%0A"))
    }

    func testBothActivationRoutesRejectUntrustedAuthorities() {
        let routes: [(any MSALNativeAuthMFASASRoute, String)] = [
            (MSALNativeAuthSASLegacyRoute.activation, EEIDFixture.gateway + "/PfPaWs.asmx"),
            (MSALNativeAuthSASEEIDRoute.activation, EEIDFixture.activation)
        ]
        for (route, validURL) in routes {
            XCTAssertNoThrow(try route.url(validURL))
            for host in ["%6Dobileappcommunicator.auth.microsoft.com", "user@mobileappcommunicator.auth.microsoft.com",
                         "mobileappcommunicator.auth.microsoft.com:8443", "mobileappcommunicator.auth.microsoft.com.example.invalid"] {
                let input = validURL.replacingOccurrences(of: EEIDFixture.gateway, with: "https://" + host)
                XCTAssertThrowsError(try route.url(input)) { XCTAssertEqual($0 as? Failure, .untrustedEndpoint) }
            }
        }
    }

    func testValidationCallbackChecksSelectedRouteBeforeRejectingMalformedObjectId() throws {
        let legacy = MSALNativeAuthSASLegacyClient()
        let eeid = MSALNativeAuthSASEEIDClient(clientId: UUID())
        var payload = try legacyValidationPayload()
        payload["userObjectId"] = NSNull()

        XCTAssertThrowsError(try MSALNativeAuthSASNotification.parse(payload, client: legacy)) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
        XCTAssertThrowsError(try MSALNativeAuthSASNotification.parse(payload, client: eeid)) {
            XCTAssertEqual($0 as? Failure, .untrustedEndpoint)
        }

        payload["url"] = EEIDFixture.mac
        XCTAssertThrowsError(try MSALNativeAuthSASNotification.parse(payload, client: legacy)) {
            XCTAssertEqual($0 as? Failure, .untrustedEndpoint)
        }
        XCTAssertThrowsError(try MSALNativeAuthSASNotification.parse(payload, client: eeid)) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
    }

    func testValidationCallback_whenObjectIdSupplied_shouldMatchAccountOrHashForBothClients() throws {
        var account = try legacyValidationAccount()
        let clients: [(any MSALNativeAuthSASClient, String)] = [
            (MSALNativeAuthSASLegacyClient(), account.endpoint.absoluteString),
            (MSALNativeAuthSASEEIDClient(clientId: UUID()), EEIDFixture.mac)
        ]
        let hash = try XCTUnwrap(enhancedPushFields()["userObjectId"])
        let cases: [(objectId: String?, matches: Bool)] = [
            (nil, true), (account.objectId.uppercased(), true), (hash, true), (guid, false)
        ]
        for (client, url) in clients {
            account.endpoint = try XCTUnwrap(URL(string: url))
            var payload = try legacyValidationPayload()
            payload["url"] = url
            for (objectId, matches) in cases {
                payload["userObjectId"] = objectId

                let parsed = try MSALNativeAuthSASNotification.parse(payload, client: client)
                guard case .validation(let notification) = try XCTUnwrap(parsed) else {
                    return XCTFail("Expected a validation callback")
                }

                if matches {
                    XCTAssertNoThrow(try notification.validateTokenChange(for: account))
                } else {
                    XCTAssertThrowsError(try notification.validateTokenChange(for: account)) {
                        XCTAssertEqual($0 as? Failure, .unexpectedNotification)
                    }
                }
            }
        }
    }

    func testEEIDRejectsAnOtherwiseSuccessfulResponseForAnotherRequest() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(session)
        let endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        let guid = self.guid
        let token = self.token
        session.state.withValue {
            $0.respondToRequest = { _ in
                Data("""
                <pfpMessage><response request-id="unrelated"><status disposition="success"><error-id>0</error-id></status>
                <phoneAppValidateDeviceTokenResponse><username/><accountName>Display</accountName><dosPreventer>dos</dosPreventer>
                </phoneAppValidateDeviceTokenResponse></response></pfpMessage>
                """.utf8)
            }
        }

        let error = await captureMFAOperationError {
            try await client.validateDeviceToken(guid: guid, token: token, endpoint: endpoint)
        }

        XCTAssertEqual(error as? Failure, .invalidResponse)
        XCTAssertEqual(session.state.snapshot.requests.count, 1)
    }

    func testEEIDNumberMatchingRejectsApprovalThroughAuthenticationResultBeforeSending() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(session)
        let endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        let account = try XCTUnwrap(self.account)
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let token = self.token

        let error = await captureMFAOperationError {
            try await client.authenticationResult(
                challenge: challenge,
                token: token,
                account: account,
                approved: true,
                endpoint: endpoint,
                appLockEvidence: .notUsed
            )
        }

        XCTAssertEqual(error as? Failure, .unsupportedPolicy)
        XCTAssertTrue(session.state.snapshot.requests.isEmpty)
    }

    func testEEIDEnrollmentBindsBlankUsernameCallbackToActivationAndPersistsRouting() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [] }
        let account = try XCTUnwrap(self.account)
        let guid = self.guid
        let sut = MSALNativeAuthMFAManager(sasClient: eeidClient(session), storage: storage, deviceNameProvider: { "Device" })
        defer { session.state.withValue { $0.respondToRequest = nil } }
        session.state.withValue {
            $0.respondToRequest = { request in
                if request.url?.absoluteString == EEIDFixture.mac {
                    XCTAssertNil(request.value(forHTTPHeaderField: "SOAPAction"))
                    let root = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
                    let validation = try root.child("request").child("phoneAppValidateDeviceTokenRequest")
                    XCTAssertEqual(validation.children.map(\.name), ["phoneAppContext", "validationResult", "accounts"])
                    return try EEIDFixture.response(request, fields: """
                    <username/><accountName>Display</accountName><dosPreventer>dos</dosPreventer><accountValidationResults/>
                    """)
                }
                XCTAssertEqual(request.url?.absoluteString, EEIDFixture.activation)
                let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
                let method = try XCTUnwrap(xml.child("Body").children.first)
                XCTAssertEqual(request.value(forHTTPHeaderField: "SOAPAction"), "http://www.phonefactor.com/PfPaWs/" + method.name)
                let fields: String
                if method.name == "ActivateNew" {
                    let params = try method.child("activationParams")
                    XCTAssertEqual(params.children.map(\.name), ["ActivationCode", "BundleId", "DeviceToken", "DeviceName", "OathCounter", "Version"])
                    XCTAssertEqual(try params.value("BundleId"), Bundle.main.bundleIdentifier)
                    _ = try await sut.handlePushNotification(payload: [
                        "type": "validate", "url": EEIDFixture.mac, "guid": guid,
                        "tenantId": account.tenantId, "userObjectId": account.objectId, "validationScenario": "qrregistration"
                    ])
                    fields = """
                    <activationInfo><Username>\(account.username)</Username><TenantId>\(account.tenantId.uppercased())</TenantId>
                    <AzureObjectId>\(account.objectId.uppercased())</AzureObjectId><OathTokenSecretKey>\(ProofFixture.base32)</OathTokenSecretKey>
                    <ConfirmationCode>confirm</ConfirmationCode><ReplicationScope>region</ReplicationScope></activationInfo>
                    """
                } else {
                    XCTAssertEqual(method.name, "ConfirmActivation")
                    XCTAssertEqual(try method.value("confirmationCode"), "confirm")
                    fields = "<phoneAppDetailId>registered</phoneAppDetailId>"
                }
                return Data("""
                <Envelope><Body><\(method.name)Response><\(method.name)Result>true</\(method.name)Result>
                \(fields)<error><Code>0</Code></error></\(method.name)Response></Body></Envelope>
                """.utf8)
            }
        }

        let result = try await sut.registerAuthMethod(registrationParameters: .init(activationCode: "code", activationURL: EEIDFixture.activation))

        XCTAssertEqual(result.username, account.username)
        let saved = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
        XCTAssertEqual(saved.replicationScope, "region")
        XCTAssertEqual(saved.tenantId, account.tenantId.uppercased())
        XCTAssertEqual(saved.objectId, account.objectId.uppercased())
        XCTAssertEqual(saved.endpoint.absoluteString, EEIDFixture.mac)
        XCTAssertEqual(saved.name, "Display")
        XCTAssertEqual(session.state.snapshot.requests.count, 3)
    }

    func testPhoneAppRoutingHeaders_shouldRejectControlsButPreserveOpaqueValuesForBothClients() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let clients: [(any MSALNativeAuthSASClient, URL)] = [
            (MSALNativeAuthSASLegacyClient(mockSession: session), try XCTUnwrap(endpoint)),
            (eeidClient(session), try XCTUnwrap(URL(string: EEIDFixture.mac)))
        ]
        let previousLimit = 4_096
        let hint = "region A " + String(repeating: "x", count: previousLimit)
        let replacement = "apns2-11"
        session.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<deviceTokenChangeResult>1</deviceTokenChangeResult>")
            }
        }

        for (client, url) in clients {
            var account = try XCTUnwrap(self.account)
            account.endpoint = url
            account.routingHint = hint

            try await client.startDeviceTokenChange(account: account, token: replacement, environment: .production, endpoint: url)

            let request = try XCTUnwrap(session.state.snapshot.requests.last)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-routing-hint"), hint)
            XCTAssertNil(request.value(forHTTPHeaderField: "x-ms-client-tenant-country-code"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-ms-client-replication-scope"))

            let sent = session.state.snapshot.requests.count
            account.routingHint = "region\r\nother"
            let error = await captureMFAOperationError { [account] in
                try await client.startDeviceTokenChange(account: account, token: replacement, environment: .production, endpoint: url)
            }
            XCTAssertEqual(error as? Failure, .invalidResponse)
            XCTAssertEqual(session.state.snapshot.requests.count, sent)
        }
    }

    func testEEIDRotation_whenEnvironmentChanges_shouldSendReplacementEnvironment() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let client: any MSALNativeAuthSASClient = eeidClient(session)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        let sandboxToken = "sb-apns2-11"

        session.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<deviceTokenChangeResult>1</deviceTokenChangeResult>")
            }
        }

        try await client.startDeviceTokenChange(account: account, token: sandboxToken, environment: .sandbox, endpoint: endpoint)

        let request = try XCTUnwrap(session.state.snapshot.requests.first)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let fields = try xml.child("request").child("phoneAppStartDeviceTokenChangeV2Request")
        XCTAssertEqual(try fields.value("newDeviceToken"), sandboxToken)
        XCTAssertEqual(try fields.value("notificationType"), "APNS_SANDBOX")
    }

    func testEEIDRotationUsesEnrolledClientAndRequiresMatchingAccountSuccess() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let clientId = UUID()
        let client = eeidClient(session, clientId: clientId)
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        account.secret = ProofFixture.base32
        account.replicationScope = "region"
        let registrationId = account.phoneAppDetailId
        let replacement = "apns2-11"
        session.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<deviceTokenChangeResult>1</deviceTokenChangeResult>")
            }
        }

        try await client.startDeviceTokenChange(account: account, token: replacement, environment: .production, endpoint: account.endpoint)

        let start = try XCTUnwrap(session.state.snapshot.requests.first)
        XCTAssertEqual(start.value(forHTTPHeaderField: "x-ms-client-replication-scope"), "region")
        let startXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(start.httpBody))
        let startFields = try startXML.child("request").child("phoneAppStartDeviceTokenChangeV2Request")
        XCTAssertEqual(
            startFields.children.map(\.name),
            ["customerAppId", "newDeviceToken", "version", "osVersion", "appPackageName", "notificationType"]
        )
        XCTAssertEqual(try startFields.value("customerAppId"), clientId.uuidString.lowercased())
        XCTAssertEqual(try startFields.value("appPackageName"), Bundle.main.bundleIdentifier)

        for (overall, detail, status) in [("1", registrationId, "Success"), ("1", "other", "Success"),
                                          ("1", registrationId, "TransientFailure"), ("0", registrationId, "Success")] {
            session.state.withValue {
                $0.respondToRequest = { request in
                    try EEIDFixture.response(request, fields: """
                    <deviceTokenChangeResult>\(overall)</deviceTokenChangeResult><accountValidationResults><accountValidationResult>
                    <phoneAppDetailId>\(detail)</phoneAppDetailId><username>different</username><validationResult>\(status)</validationResult>
                    </accountValidationResult></accountValidationResults>
                    """)
                }
            }
            let error = await captureMFAOperationError { [account] in
                try await client.completeDeviceTokenChange(
                    account: account,
                    token: replacement,
                    counter: ProofFixture.counter,
                    endpoint: account.endpoint
                )
            }
            XCTAssertEqual(error == nil, overall == "1" && detail == registrationId && status == "Success")
        }
        let completeXML = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(session.state.snapshot.requests.last?.httpBody))
        let fields = try completeXML.child("request").child("phoneAppCompleteDeviceTokenChangeV2Request")
        XCTAssertEqual(fields.children.map(\.name), ["newDeviceToken", "version", "osVersion", "accounts", "customerAppId"])
        let proof = try fields.child("accounts").child("account")
        XCTAssertEqual(proof.children.map(\.name), ["azureObjectId", "azureTenantId", "phoneAppDetailId", "oathCode"])
        XCTAssertEqual(try fields.value("customerAppId"), clientId.uuidString.lowercased())
        XCTAssertEqual(try proof.value("oathCode"), ProofFixture.digest)
    }

    func testEEIDPollingUsesCounterProofAndDoesNotTreatInvalidDeviceAsNoWork() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(session)
        var record = try XCTUnwrap(self.account)
        record.secret = ProofFixture.base32
        record.endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        let account = record
        let guid = self.guid
        session.state.withValue {
            $0.respondToRequest = { request in
                switch request.value(forHTTPHeaderField: "x-ms-mac-action") {
                case "PhoneAppCheckForAuthentication":
                    return try EEIDFixture.response(request, fields: """
                    <checkForAuthenticationResult>1</checkForAuthenticationResult><padUrl>\(EEIDFixture.mac)</padUrl>
                    <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><username>\(account.username)</username>
                    <groupKey>\(account.groupKey)</groupKey><oathCounter>\(ProofFixture.counter)</oathCounter>
                    """)
                case "PhoneAppAuthentication":
                    let root = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
                    let context = try root.child("request").child("phoneAppAuthenticationRequest").child("phoneAppContext")
                    XCTAssertEqual(try context.value("guid"), "")
                    XCTAssertEqual(try context.value("oathCode"), ProofFixture.digest)
                    return try EEIDFixture.response(request, fields: """
                    <guid>\(guid)</guid><oathCounter>42</oathCounter><dosPreventer>dos</dosPreventer><phoneAppInfo mode="standard">
                    <tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId>
                    <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><sasSessionId>session</sasSessionId>
                    <returnLocationData>no</returnLocationData><isSilent>no</isSilent>
                    <firstEntropyChallenge>11</firstEntropyChallenge><secondEntropyChallenge>22</secondEntropyChallenge>
                    <thirdEntropyChallenge>33</thirdEntropyChallenge><userCredentialPolicy/></phoneAppInfo>
                    """)
                case "PhoneAppPinValidation":
                    let root = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
                    let pin = try root.child("request").child("phoneAppPinValidationRequest")
                    XCTAssertEqual(try pin.value("authenticate"), "no")
                    XCTAssertEqual(try pin.value("selectedEntropyNumber"), "11")
                    XCTAssertNotEqual(try pin.value("oathCounter"), "42")
                    return try EEIDFixture.response(request, fields: "<validationResult>6</validationResult><username>other</username>")
                default: throw Failure.invalidResponse
                }
            }
        }
        let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: storage)

        let sessions = try await manager.pullPendingNotifications()
        let decision = try await manager.respond(authSession: XCTUnwrap(sessions.first), action: .approve(number: "11"))

        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(session.state.snapshot.requests.count, 3)
        session.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<checkForAuthenticationResult>101</checkForAuthenticationResult>")
            }
        }
        let error = await captureMFAOperationError {
            try await client.checkForAuthentication(account: account, previousToken: nil, endpoint: account.endpoint)
        }
        XCTAssertEqual(error as? Failure, .serviceFailure(operation: "CheckForAuthentication", code: "101"))
    }

    private func eeidEnhancedPush() -> [String: String] {
        var fields = enhancedPushFields()
        fields["url"] = EEIDFixture.mac
        fields["sasSessionId"] = nil
        fields["userCredentialPolicy"] = nil
        fields["firstEntropyChallenge"] = "11"
        fields["secondEntropyChallenge"] = "22"
        fields["thirdEntropyChallenge"] = "33"
        return fields
    }

    func testEEIDEnhancedPush_whenComplete_shouldSkipFetchButSubmitNumberToSAS() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(transport)
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: try XCTUnwrap(storage))
        let payload = eeidEnhancedPush()
        transport.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<validationResult>6</validationResult>")
            }
        }

        let sessions = try await manager.handlePushNotification(payload: ["data": payload])
        let session = try XCTUnwrap(sessions.first)
        XCTAssertTrue(transport.state.snapshot.requests.isEmpty)
        XCTAssertEqual(session.accountName, account?.name)
        XCTAssertTrue(session.requiresNumberMatching)
        let before = try XCTUnwrap(UInt64(MSALNativeAuthSASDeviceMetadata.counter))
        let decision = try await manager.respond(authSession: session, action: .approve(number: "11"))
        let after = try XCTUnwrap(UInt64(MSALNativeAuthSASDeviceMetadata.counter))

        XCTAssertEqual(decision, .approved)
        let requests = transport.state.snapshot.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, EEIDFixture.mac)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppPinValidation")
        let root = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let pin = try root.child("request").child("phoneAppPinValidationRequest")
        XCTAssertEqual(try pin.value("authenticate"), "no")
        let counter = try XCTUnwrap(UInt64(pin.value("oathCounter")))
        XCTAssertGreaterThanOrEqual(counter, before)
        XCTAssertLessThanOrEqual(counter, after)
        XCTAssertEqual(try pin.value("selectedEntropyNumber"), "11")
    }

    func testEEIDOrdinaryApprovalUsesAuthenticationResultForEnhancedAndFetchedChallenges() async throws {
        let account = try XCTUnwrap(self.account)
        let returnedGuid = "ABCD1234-AAAA-BBBB-CCCC-123456789ABC"
        for enhanced in [true, false] {
            let transport = MSALNativeAuthMFAURLSessionMock()
            let manager = MSALNativeAuthMFAManager(sasClient: eeidClient(transport), storage: try XCTUnwrap(storage))
            var payload = enhancedPushFields()
            payload["url"] = EEIDFixture.mac
            payload["guid"] = enhanced ? returnedGuid : returnedGuid.lowercased()
            if !enhanced { payload["expiration"] = nil }
            transport.state.withValue {
                $0.respondToRequest = { request in
                    if request.value(forHTTPHeaderField: "x-ms-mac-action") == "PhoneAppAuthentication" {
                        return try EEIDFixture.response(request, fields: """
                        <guid>\(returnedGuid)</guid><dosPreventer>dos</dosPreventer><phoneAppInfo mode="standard">
                        <tenantId>\(account.tenantId.uppercased())</tenantId><azureObjectId>\(account.objectId.uppercased())</azureObjectId>
                        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId>
                        <returnLocationData>no</returnLocationData><isSilent>no</isSilent>
                        <firstEntropyChallenge/><secondEntropyChallenge/><thirdEntropyChallenge/></phoneAppInfo>
                        """)
                    }
                    return try EEIDFixture.response(request, fields: "<authenticationResultResult>1</authenticationResultResult>")
                }
            }

            let sessions = try await manager.handlePushNotification(payload: payload)
            let session = try XCTUnwrap(sessions.first)
            XCTAssertFalse(session.requiresNumberMatching)
            let decision = try await manager.respond(authSession: session, action: .approve(number: nil))

            XCTAssertEqual(decision, .approved)
            let requests = transport.state.snapshot.requests
            XCTAssertEqual(requests.count, enhanced ? 1 : 2)
            let request = try XCTUnwrap(requests.last)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppAuthenticationResult")
            let root = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let result = try root.child("request").child("phoneAppAuthenticationResultRequest")
            XCTAssertEqual(try result.child("phoneAppContext").value("guid"), returnedGuid)
            XCTAssertEqual(try result.value("authenticationResult"), "1")
            XCTAssertNil(try result.optionalValue("selectedEntropyNumber"))
        }
    }

    func testEEIDEnhancedPush_whenAlreadyCompletedAtSAS_shouldRejectApproval() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(transport)
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: try XCTUnwrap(storage))
        transport.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<validationResult>5</validationResult>")
            }
        }
        let sessions = try await manager.handlePushNotification(payload: eeidEnhancedPush())
        let session = try XCTUnwrap(sessions.first)

        let error = await captureMFAOperationError {
            try await manager.respond(authSession: session, action: .approve(number: "11"))
        }

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual(transport.state.snapshot.requests.compactMap { $0.value(forHTTPHeaderField: "x-ms-mac-action") }, ["PhoneAppPinValidation"])
    }

    func testEEIDEnhancedPush_whenAppLockRequired_shouldBlockUnverifiedApprovalButSendDenial() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(transport)
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: try XCTUnwrap(storage))
        var payload = eeidEnhancedPush()
        payload["isAppLockRequired"] = "true"
        payload["userCredentialPolicy"] = "EgIoAg=="
        transport.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<authenticationResultResult>1</authenticationResultResult>")
            }
        }

        let sessions = try await manager.handlePushNotification(payload: payload)
        let session = try XCTUnwrap(sessions.first)
        let error = await captureMFAOperationError {
            try await manager.respond(authSession: session, action: .approve(number: "11"))
        }
        XCTAssertTrue(session.requiresAppLock)
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .appLockVerificationRequired)
        XCTAssertTrue(transport.state.snapshot.requests.isEmpty)

        let decision = try await manager.respond(authSession: session, action: .deny)

        XCTAssertEqual(decision, .denied)
        let requests = transport.state.snapshot.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppAuthenticationResult")
    }

    func testEEIDEnhancedPush_whenIncompleteOrUnmatched_shouldUseFetchedPolicy() async throws {
        let account = try XCTUnwrap(self.account)
        let guid = self.guid
        for key in ["pinChangeRequired", "oathCounter", "expiration", "phoneAppDetailId"] {
            let transport = MSALNativeAuthMFAURLSessionMock()
            let client = eeidClient(transport)
            var payload = eeidEnhancedPush()
            payload["isAppLockRequired"] = "true"
            payload[key] = nil
            if key == "phoneAppDetailId" { payload["groupKey"] = nil }
            transport.state.withValue {
                $0.respondToRequest = { request in
                    try EEIDFixture.response(request, fields: """
                    <guid>\(guid)</guid><dosPreventer>dos</dosPreventer><phoneAppInfo mode="standard">
                    <tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId>
                    <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId>
                    <returnLocationData>no</returnLocationData><isSilent>no</isSilent>
                    <firstEntropyChallenge>11</firstEntropyChallenge><secondEntropyChallenge>22</secondEntropyChallenge>
                    <thirdEntropyChallenge>33</thirdEntropyChallenge></phoneAppInfo>
                    """)
                }
            }

            let challenge = try await client.resolveAuthenticationChallenge(
                guid: guid,
                token: token,
                account: nil,
                counter: nil,
                endpoint: XCTUnwrap(URL(string: EEIDFixture.mac)),
                pushFields: payload,
                accounts: [account]
            )

            let requests = transport.state.snapshot.requests
            XCTAssertEqual(requests.count, 1, key)
            XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppAuthentication", key)
            XCTAssertFalse(challenge.requiresAppLock, key)
            XCTAssertEqual(challenge.registrationId, account.phoneAppDetailId, key)
            XCTAssertTrue(challenge.requiresNumberMatching, key)
            XCTAssertNil(challenge.serverContext, key)
        }
    }

    func testEEIDEnhancedPush_whenInvalid_shouldRejectWithoutFetchingOrSubmitting() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(transport)
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: try XCTUnwrap(storage))
        let invalidFields: [(String, String, Failure)] = [
            ("userObjectId", "not-a-hash", .invalidResponse),
            ("tenantId", guid, .unknownAccount), ("expiration", "1", .completedSession),
            ("userCredentialPolicy", "!", .unsupportedPolicy), ("returnLocationData", "true", .unsupportedPolicy),
            ("firstEntropyChallenge", "invalid", .unsupportedPolicy), ("thirdEntropyChallenge", "", .unsupportedPolicy),
            ("secondEntropyChallenge", " ", .unsupportedPolicy), ("oathCounter", "invalid", .invalidResponse)
        ]
        for (key, value, expected) in invalidFields {
            var payload = eeidEnhancedPush()
            payload[key] = value

            let error = await captureMFAOperationError { [payload] in
                try await manager.handlePushNotification(payload: payload)
            }

            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, expected, key)
            XCTAssertTrue(transport.state.snapshot.requests.isEmpty, key)
        }
    }

    func testFetchedChallengeRequiresExplicitLocationAndSilentFlagsForBothClients() throws {
        let account = try XCTUnwrap(self.account)
        let parsers: [MSALNativeAuthSASAuthenticationChallengeResponse.Type] = [
            MSALNativeAuthSASLegacyAuthenticationChallengeResponse.self,
            MSALNativeAuthSASEEIDAuthenticationChallengeResponse.self
        ]
        for flag in ["<returnLocationData>no</returnLocationData>", "<isSilent>no</isSilent>"] {
            let xml = """
            <phoneAppAuthenticationResponse><guid>\(guid)</guid><dosPreventer>dos</dosPreventer>
            <phoneAppInfo mode="standard"><phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId>
            <tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId><replicationScope/>
            <firstEntropyChallenge>11</firstEntropyChallenge><secondEntropyChallenge>22</secondEntropyChallenge>
            <thirdEntropyChallenge>33</thirdEntropyChallenge>\(flag)</phoneAppInfo></phoneAppAuthenticationResponse>
            """
            let response = try MSALNativeAuthMFASASResponse(MSALNativeAuthMFAXMLParser.parse(Data(xml.utf8)))

            for parser in parsers {
                XCTAssertThrowsError(try parser.parse(response, guid: guid, account: account)) {
                    XCTAssertEqual($0 as? Failure, .invalidResponse)
                }
            }
        }
    }

    func testEEIDFetchedChallengeValidatesEntropyAndUsesFetchedAppLockPolicy() async throws {
        let session = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(session)
        let endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        let account = try XCTUnwrap(self.account)
        let guid = self.guid
        let token = self.token
        let numbers = "<firstEntropyChallenge>11</firstEntropyChallenge><secondEntropyChallenge>22</secondEntropyChallenge>"
        let complete = numbers + "<thirdEntropyChallenge>33</thirdEntropyChallenge>"
        let cases: [(policy: String, expectedLock: Bool?)] = [
            ("<firstEntropyChallenge/><userCredentialPolicy>EgIoAg==</userCredentialPolicy>", false),
            (numbers, nil),
            (numbers + "<thirdEntropyChallenge>x</thirdEntropyChallenge>", nil),
            (complete + "<userCredentialPolicy>!</userCredentialPolicy>", nil),
            (complete + "<pinChangeRequired>yes</pinChangeRequired>", nil),
            (complete, false),
            (complete + "<isAppLockRequired>no</isAppLockRequired>", false),
            (complete + "<isAppLockRequired>yes</isAppLockRequired>", true)
        ]
        for (policy, expectedLock) in cases {
            session.state.withValue {
                $0.respondToRequest = { request in
                    try EEIDFixture.response(request, fields: """
                    <guid>\(guid)</guid><oathCounter>42</oathCounter><dosPreventer>dos</dosPreventer><phoneAppInfo mode="standard">
                    <tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId>
                    <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><sasSessionId>session</sasSessionId>
                    <returnLocationData>no</returnLocationData><isSilent>no</isSilent>\(policy)</phoneAppInfo>
                    """)
                }
            }
            do {
                let challenge = try await client.resolveAuthenticationChallenge(
                    guid: guid,
                    token: token,
                    account: nil,
                    counter: nil,
                    endpoint: endpoint
                )
                XCTAssertTrue(challenge.requiresNumberMatching)
                XCTAssertEqual(challenge.requiresAppLock, try XCTUnwrap(expectedLock))
                guard challenge.requiresAppLock else { continue }
                let error = await captureMFAOperationError {
                    try await client.submitNumberMatchingResponse(
                        challenge: challenge,
                        token: token,
                        account: account,
                        number: "11",
                        endpoint: endpoint,
                        appLockEvidence: .notUsed
                    )
                }
                XCTAssertEqual(error as? Failure, .appLockVerificationRequired)
                session.state.withValue {
                    $0.respondToRequest = { request in
                        try EEIDFixture.response(request, fields: "<authenticationResultResult>1</authenticationResultResult>")
                    }
                }
                try await client.authenticationResult(
                    challenge: challenge,
                    token: token,
                    account: account,
                    approved: false,
                    endpoint: endpoint,
                    appLockEvidence: .notUsed
                )
                let sent = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(session.state.snapshot.requests.last?.httpBody))
                let denial = try sent.child("request").child("phoneAppAuthenticationResultRequest")
                XCTAssertEqual(try denial.value("authenticationResult"), "2")
                XCTAssertNotEqual(try denial.value("oathCounter"), "42")
            } catch Failure.unsupportedPolicy {
                XCTAssertNil(expectedLock)
            }
        }
    }

    func testLegacyActivation_whenAccepted_shouldSendActivationParametersAndParseAccount() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/PfPaWs.asmx"))
        let namespace = "http://www.phonefactor.com/PfPaWs"
        let soap = "http://schemas.xmlsoap.org/soap/envelope/"
        let code = "test-activation"
        let deviceName = "Test & <Device>"
        let confirmation = "test-confirmation"
        let transport = MSALNativeAuthMFAURLSessionMock()
        transport.state.withValue {
            $0.statusCode = 200
            $0.responseBody = Data("""
            <soap:Envelope xmlns:soap="\(soap)"><soap:Body><ActivateNewResponse xmlns="\(namespace)">
            <ActivateNewResult>true</ActivateNewResult><activationInfo>
            <Username>\(account.username)</Username><OathTokenSecretKey>\(ProofFixture.base32)</OathTokenSecretKey>
            <ConfirmationCode>\(confirmation)</ConfirmationCode><TenantId>\(account.tenantId)</TenantId>
            <AzureObjectId>\(account.objectId)</AzureObjectId><ReplicationScope>scope</ReplicationScope>
            </activationInfo></ActivateNewResponse></soap:Body></soap:Envelope>
            """.utf8)
        }
        let client = MSALNativeAuthSASLegacyClient(mockSession: transport)

        let result = try await client.activate(
            code: code, endpoint: endpoint.deletingLastPathComponent(), token: token, deviceName: deviceName
        )

        XCTAssertEqual(transport.state.snapshot.requests.count, 1)
        let sent = try XCTUnwrap(transport.state.snapshot.requests.first)
        XCTAssertEqual(sent.url, endpoint)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "SOAPAction"), namespace + "/ActivateNew")
        XCTAssertNil(sent.value(forHTTPHeaderField: "x-ms-mac-action"))
        let body = try XCTUnwrap(sent.httpBody)
        let xml = try XCTUnwrap(String(data: body, encoding: .utf8))
        XCTAssertTrue(xml.contains("<soap:Envelope xmlns:soap=\"\(soap)\">"))
        XCTAssertTrue(xml.contains("<ActivateNew xmlns=\"\(namespace)\">"))
        let envelope = try MSALNativeAuthMFAXMLParser.parse(body)
        let params = try envelope.child("Body").child("ActivateNew").child("activationParams")
        XCTAssertEqual(params.children.map(\.name), ["ActivationCode", "DeviceToken", "DeviceName", "OathCounter", "Version"])
        XCTAssertEqual(try params.value("ActivationCode"), code)
        XCTAssertEqual(try params.value("DeviceToken"), token)
        XCTAssertEqual(try params.value("DeviceName"), deviceName)
        XCTAssertNotNil(UInt64(try params.value("OathCounter")))
        XCTAssertEqual(try params.value("Version"), MSALNativeAuthSASDeviceMetadata.version)
        XCTAssertEqual(result.username, account.username)
        XCTAssertEqual(result.secret, ProofFixture.base32)
        XCTAssertEqual(result.confirmationCode, confirmation)
        XCTAssertEqual(result.tenantId, account.tenantId)
        XCTAssertEqual(result.objectId, account.objectId)
        XCTAssertEqual(result.replicationScope, "scope")
    }

    func testConfirmation_whenSOAPRejects_shouldPreserveClientSpecificErrors() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let eeid = eeidClient(transport)
        let legacy = MSALNativeAuthSASLegacyClient(mockSession: transport)
        let code = "12"
        transport.state.withValue {
            $0.responseBody = Data("""
            <Envelope><Body><ConfirmActivationResponse>
            <ConfirmActivationResult>false</ConfirmActivationResult><error><Code>\(code)</Code></error>
            </ConfirmActivationResponse></Body></Envelope>
            """.utf8)
        }
        let cases: [(any MSALNativeAuthSASClient, String, Failure)] = [
            (legacy, "https://sas.microsoft.com/PfPaWs.asmx", .enrollmentRejected(code: code)),
            (eeid, EEIDFixture.activation, .serviceFailure(operation: "ConfirmActivation", code: code))
        ]

        for (client, url, expected) in cases {
            let endpoint = try XCTUnwrap(URL(string: url))
            let error = await captureMFAOperationError {
                try await client.confirmActivation(code: "test-confirmation", endpoint: endpoint)
            }

            XCTAssertEqual(error as? Failure, expected)
        }
    }

    func testLegacyActivation_whenRejectedOrMalformed_shouldReportSpecificFailure() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/PfPaWs.asmx"))
        let cases: [(String, Failure)] = [
            ("<ActivateNewResult>false</ActivateNewResult><error><Code>12</Code></error>", .enrollmentRejected(code: "12")),
            ("<ActivateNewResult>invalid</ActivateNewResult>", .invalidResponse),
            ("<ActivateNewResult>true</ActivateNewResult>", .invalidResponse),
            ("<ActivateNewResult>true</ActivateNewResult><activationInfo/>", .invalidResponse)
        ]
        for (fields, expected) in cases {
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in
                Data("<Envelope><Body><ActivateNewResponse>\(fields)</ActivateNewResponse></Body></Envelope>".utf8)
            })

            let error = await captureMFAOperationError { [token] in
                try await client.activate(code: "test-activation", endpoint: endpoint, token: token, deviceName: "Test Device")
            }

            XCTAssertEqual(error as? Failure, expected, fields)
        }
    }

    func testLegacyTokenChangeStart_shouldUseV2ActionAndCorrespondingEnvelope() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let replacementToken = "apns2-replacement"
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
            XCTAssertEqual(request.url, endpoint)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppStartDeviceTokenChangeV2Request")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-client-tenant-id"), account.tenantId)
            let envelope = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let fields = try envelope.child("request").child("phoneAppStartDeviceTokenChangeV2Request")
            XCTAssertEqual(fields.children.map(\.name), ["newDeviceToken", "version", "osVersion", "appPackageName", "notificationType"])
            XCTAssertEqual(try fields.value("newDeviceToken"), replacementToken)
            XCTAssertEqual(try fields.value("notificationType"), "APNS_SANDBOX")
            return Data("""
                <pfpMessage><response><status disposition="success"/><phoneAppStartDeviceTokenChangeV2Response>
                <deviceTokenChangeResult>1</deviceTokenChangeResult></phoneAppStartDeviceTokenChangeV2Response></response></pfpMessage>
                """.utf8)
        })
        try await client.startDeviceTokenChange(account: account, token: replacementToken, environment: .sandbox, endpoint: endpoint)
    }

    func testLegacyConfirmation_whenSentThroughCore_shouldBindSOAPActionToEnvelope() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/PfPaWs.asmx"))
        let namespace = "http://www.phonefactor.com/PfPaWs"
        let registrationId = "test-registration"
        let confirmationCode = "test-confirmation"
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
            XCTAssertEqual(request.url, endpoint)
            XCTAssertEqual(request.value(forHTTPHeaderField: "SOAPAction"), namespace + "/ConfirmActivation")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-ms-mac-action"))
            let envelope = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let method = try envelope.child("Body").child("ConfirmActivation")
            XCTAssertEqual(try method.value("confirmationCode"), confirmationCode)
            return Data("""
                <Envelope><Body><ConfirmActivationResponse><ConfirmActivationResult>true</ConfirmActivationResult>
                <phoneAppDetailId>\(registrationId)</phoneAppDetailId></ConfirmActivationResponse></Body></Envelope>
                """.utf8)
        })
        for registrationURL in [endpoint.deletingLastPathComponent(), endpoint] {
            let confirmed = try await client.confirmActivation(code: confirmationCode, endpoint: registrationURL)
            XCTAssertEqual(confirmed, registrationId)
        }
    }

    func testLegacyConfirmation_whenSOAPFails_shouldDistinguishFaultRejectionAndMalformedResult() async throws {
        // Arrange
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/PfPaWs.asmx"))
        let cases: [(String, Failure)] = [
            ("<Fault/>", .serviceFailure(operation: "ConfirmActivation", code: "SOAPFault")),
            ("""
            <ConfirmActivationResponse>
                <ConfirmActivationResult> FALSE </ConfirmActivationResult><error><Code> 0012 </Code></error>
            </ConfirmActivationResponse>
            """, .enrollmentRejected(code: "0012")),
            ("""
            <ConfirmActivationResponse>
                <ConfirmActivationResult>0</ConfirmActivationResult><error><Code>service text</Code></error>
            </ConfirmActivationResponse>
            """, .enrollmentRejected(code: "Rejected")),
            ("""
            <ConfirmActivationResponse>
                <ConfirmActivationResult>yes</ConfirmActivationResult><phoneAppDetailId>unexpected</phoneAppDetailId>
            </ConfirmActivationResponse>
            """, .invalidResponse)
        ]
        for (body, expected) in cases {
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in
                Data("<Envelope><Body>\(body)</Body></Envelope>".utf8)
            })

            // Act
            let error = await captureMFAOperationError {
                try await client.confirmActivation(code: "test-confirmation", endpoint: endpoint)
            }

            // Assert
            XCTAssertEqual(error as? Failure, expected)
        }
    }

    func testLegacyConfirmation_whenValidBodyHasWrongRoot_shouldRejectResponse() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/PfPaWs.asmx"))
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in
            Data("""
            <WrongRoot><Body><ConfirmActivationResponse><ConfirmActivationResult>true</ConfirmActivationResult>
            <phoneAppDetailId>registration</phoneAppDetailId></ConfirmActivationResponse></Body></WrongRoot>
            """.utf8)
        })

        let error = await captureMFAOperationError {
            try await client.confirmActivation(code: "test-confirmation", endpoint: endpoint)
        }

        XCTAssertEqual(error as? Failure, .invalidResponse)
    }

    func testLegacyGetEndpoints_whenPhoneAppResponseIsRejectedOrMismatched_shouldFailBeforeReadingFields() async throws {
        // Arrange
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let fields = "<version>1</version><defaultUrl>\(endpoint.absoluteString)</defaultUrl><endpoints/>"
        let cases: [(String, String, String, Failure)] = [
            ("pfpMessage", "failure", "phoneAppGetEndpointsResponse", .serviceFailure(operation: "PhoneAppGetEndpoints", code: "Rejected")),
            ("pfpMessage", "success", "phoneAppAuthenticationResponse", .invalidResponse),
            ("WrongRoot", "success", "phoneAppGetEndpointsResponse", .invalidResponse)
        ]
        for (root, disposition, tag, expected) in cases {
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in
                Data("""
                <\(root)><response><status disposition="\(disposition)"/>
                <\(tag)>\(fields)</\(tag)></response></\(root)>
                """.utf8)
            })

            // Act
            let error = await captureMFAOperationError { try await client.getEndpoints(endpoint: endpoint) }

            // Assert
            XCTAssertEqual(error as? Failure, expected)
        }
    }

    func testSASSerializer_whenContentTypeIsMissingOrMisleading_shouldValidateTheXMLBody() throws {
        let endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        let serializer = MSALNativeAuthMFASASResponseSerializer()
        let xml = Data("<result>accepted</result>".utf8)
        let malformed = Data("<result>".utf8)
        let headers: [[String: String]] = [
            [:],
            ["Content-Type": "text/plain"],
            ["Content-Type": "text/xml; charset=utf-8"],
            ["Content-Type": "application/xml", "X-MS-EEID-Validation-Only": "true"]
        ]
        for fields in headers {
            let response = try XCTUnwrap(HTTPURLResponse(url: endpoint, statusCode: 200, httpVersion: nil, headerFields: fields))

            XCTAssertNoThrow(try serializer.responseObject(for: response, data: xml, context: nil))
            XCTAssertThrowsError(try serializer.responseObject(for: response, data: malformed, context: nil)) {
                XCTAssertEqual($0 as? Failure, .invalidResponse)
            }
        }
    }

    func testSASSerializer_whenLengthUnknown_shouldRedactDescription() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let response = try XCTUnwrap(HTTPURLResponse(url: endpoint, statusCode: 200, httpVersion: nil, headerFields: nil))
        let serializer = MSALNativeAuthMFASASResponseSerializer()
        let marker = "private-xml-marker"
        let xml = Data("<result>\(marker)</result>".utf8)

        let serialized = try serializer.responseObject(for: response, data: xml, context: nil)

        let result = try XCTUnwrap(serialized as? MSALNativeAuthMFASASResponse)
        XCTAssertEqual(result.xml.text, marker)
        XCTAssertFalse(result.description.contains(marker))
    }

    func testSASSerializer_whenValidXMLExceedsOneMiB_shouldParseResponse() throws {
        let oneMiB = 1_048_576
        let payload = String(repeating: "x", count: oneMiB)
        let xml = Data("<result>\(payload)</result>".utf8)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: endpoint, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": String(xml.count)]
        ))
        let serializer = MSALNativeAuthMFASASResponseSerializer()

        let serialized = try serializer.responseObject(for: response, data: xml, context: nil)

        let result = try XCTUnwrap(serialized as? MSALNativeAuthMFASASResponse)
        XCTAssertEqual(result.xml.text.utf8.count, payload.utf8.count)
    }

    func testLegacyConfirmation_whenHTTPFailsOrXMLIsMalformed_shouldDistinguishErrors() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/PfPaWs.asmx"))
        let cases: [(Int, Failure)] = [(404, .httpFailure(statusCode: 404)), (200, .invalidResponse)]
        for (status, reason) in cases {
            let transport = MSALNativeAuthMFAURLSessionMock()
            transport.state.withValue {
                $0.statusCode = status
                $0.responseBody = Data("<incomplete".utf8)
            }
            let client = MSALNativeAuthSASLegacyClient(mockSession: transport)
            let error = await captureMFAOperationError { try await client.confirmActivation(code: "test-confirmation", endpoint: endpoint) }
            XCTAssertEqual(error as? Failure, reason)
            XCTAssertEqual(transport.state.snapshot.requests.count, 1)
        }
    }

    func testGraphRequest_inheritsMSALHTTPSettingsAndEphemeralSessionTimeouts() throws {
        let account = try XCTUnwrap(self.account)
        let request = try MSALNativeAuthMFAGraphDeletionRequest(
            objectId: account.objectId,
            phoneAppDetailId: account.phoneAppDetailId,
            correlationId: UUID(),
            accessToken: "test-token"
        )
        defer { request.sessionManager.session.finishTasksAndInvalidate() }

        let configuration = request.sessionManager.configuration
        let defaults = URLSessionConfiguration.ephemeral
        XCTAssertEqual(request.retryCounter, MSALGlobalConfig.httpConfig.retryCount)
        XCTAssertEqual(request.requestTimeoutInterval, MSALGlobalConfig.httpConfig.timeoutIntervalForRequest)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, defaults.timeoutIntervalForRequest)
        XCTAssertEqual(configuration.timeoutIntervalForResource, defaults.timeoutIntervalForResource)
    }

    func testGraphDeletionSerializer_returnsConfirmedHTTPStatus() throws {
        let url = try XCTUnwrap(URL(string: "https://graph.microsoft.com"))
        let serializer = MSALNativeAuthMFAGraphDeletionSerializer()
        for status in [204, 404] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            let result = try serializer.responseObject(for: response, data: nil, context: nil)
            XCTAssertEqual(result as? Int, status)
        }
    }

    @MainActor
    func testGraphRequest_whenValid_shouldSendDeleteWithHeadersAndRejectReuse() async throws {
        for status in [204, 404] {
            let transport = MSALNativeAuthMFAURLSessionMock()
            transport.state.withValue { $0.statusCode = status }
            let request = try makeRealGraphRequest(transport: transport)
            let token = try graphToken(request.tokenParameters, scheme: "bearer", scopes: ["UserAuthenticationMethod.ReadWrite"])

            let provider = tokenProvider(returning: token)
            try await request.execute(tokenProvider: provider) {
                XCTAssertEqual(provider.state.snapshot.requests.map(\.correlationId), [request.tokenParameters.correlationId])
                XCTAssertTrue(transport.state.snapshot.requests.isEmpty)
            }

            let sent = try XCTUnwrap(transport.state.snapshot.requests.first)
            XCTAssertEqual(transport.state.snapshot.requests.count, 1)
            XCTAssertEqual(sent.httpMethod, "DELETE")
            XCTAssertEqual(sent.cachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertNil(sent.httpBody)
            XCTAssertEqual(sent.url?.absoluteString,
                           "https://graph.microsoft.com/v1.0/users/11111111-aaaa-bbbb-cccc-222222222222"
                           + "/authentication/microsoftAuthenticatorMethods/registration-one")
            XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer unit-test-access-token")
            XCTAssertEqual(sent.value(forHTTPHeaderField: "client-request-id"), request.tokenParameters.correlationId.uuidString)
            XCTAssertEqual(transport.state.snapshot.events, ["creating", "created", "resumed", "invalidated"])
            do {
                try await request.execute(tokenProvider: provider) { XCTFail("Reused operation must not submit") }
                XCTFail("A Graph request must be single-use")
            } catch {
                XCTAssertEqual(error as? Failure, .operationInProgress)
            }
            XCTAssertEqual(transport.state.snapshot.requests.count, 1)
            XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        }
    }

    @MainActor
    func testGraphDeletionOperation_whenTokenExceeds64KiB_shouldForwardItUnchanged() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let operation = try makeRealGraphRequest(transport: transport)
        let accessToken = String(repeating: "x", count: 65_537)
        let token = try graphToken(operation.tokenParameters, accessToken: accessToken)
        try await operation.execute(tokenProvider: tokenProvider(returning: token)) {}
        let sent = try XCTUnwrap(transport.state.snapshot.requests.first)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer " + accessToken)
    }

    @MainActor
    func testGraphDeletionOperation_whenTokenInvalid_shouldRejectBeforeHTTP() async throws {
        let parameters = try makeRealGraphRequest(transport: MSALNativeAuthMFAURLSessionMock()).tokenParameters
        let cases: [(MSALTokenProviderResult, Failure)] = [
            (try graphToken(parameters, accessToken: ""), .invalidDeletionToken),
            (try graphToken(parameters, accessToken: "token with-space"), .invalidDeletionToken),
            (try graphToken(parameters, accessToken: "token\r\ninjection"), .invalidDeletionToken),
            (try graphToken(parameters, expires: nil), .invalidDeletionToken),
            (try graphToken(parameters, expires: .distantPast), .invalidDeletionToken),
            (try graphToken(parameters, scheme: "PoP"), .invalidDeletionToken),
            (try graphToken(parameters, scopes: ["User.Read"]), .invalidDeletionToken),
            (try graphToken(parameters, tenant: "wrong-tenant"), .deletionAccountMismatch),
            (try graphToken(parameters, object: "wrong-object"), .deletionAccountMismatch),
            (try graphToken(parameters, authority: "http://login.microsoftonline.com/tenant"), .deletionAccountMismatch),
            (try graphToken(parameters, authority: "https://untrusted.example/tenant"), .deletionAccountMismatch)
        ]
        for (token, expected) in cases {
            let transport = MSALNativeAuthMFAURLSessionMock()
            let request = try makeRealGraphRequest(transport: transport)
            do {
                try await request.execute(tokenProvider: tokenProvider(returning: token)) {}
                XCTFail("Invalid metadata must not reach HTTP")
            } catch {
                XCTAssertEqual(error as? Failure, expected)
            }
            XCTAssertTrue(transport.state.snapshot.requests.isEmpty)
        }
    }

    @MainActor
    func testGraphRequest_whenIdentifiersAreOpaque_shouldEncodeEachPathSegment() throws {
        let longId = String(repeating: "a", count: 1025)
        for (id, encoded) in [("", ""), (longId, longId), ("a/b?#%", "a%2Fb%3F%23%25")] {
            let request = try MSALNativeAuthMFAGraphDeletionRequest(
                objectId: "user/name", phoneAppDetailId: id, correlationId: UUID(), accessToken: "test-token"
            )
            defer { request.sessionManager.session.finishTasksAndInvalidate() }
            XCTAssertEqual(request.urlRequest?.url?.absoluteString, "https://graph.microsoft.com/v1.0/users/user%2Fname"
                + "/authentication/microsoftAuthenticatorMethods/" + encoded)
        }
    }

    @MainActor
    func testHttpStartup_whenCancelledDuringSend_shouldFinishRequest() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        transport.state.withValue { $0.cancelBeforeTaskCreation = true }
        let request = try makeRealGraphRequest(transport: transport)
        let provider = try tokenProvider(returning: graphToken(request.tokenParameters))
        let operation = Task<Error?, Never> { @MainActor in
            do {
                try await request.execute(tokenProvider: provider) {}
                return nil
            } catch {
                return error
            }
        }

        let error = await operation.value

        XCTAssertTrue(operation.isCancelled)
        XCTAssertNil(error)
        XCTAssertFalse(transport.state.snapshot.createdAfterInvalidation)
        XCTAssertEqual(transport.state.snapshot.events, ["creating", "cancelled", "created", "resumed", "invalidated"])
        XCTAssertEqual(transport.state.snapshot.requests.count, 1)
    }

    @MainActor
    func testHttpStartup_whenAlreadyCancelled_shouldNotCreateTask() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let request = try makeRealGraphRequest(transport: transport)
        let provider = try tokenProvider(returning: graphToken(request.tokenParameters))
        let operation = Task<Error?, Never> { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await request.execute(tokenProvider: provider) {}
                return nil
            } catch {
                return error
            }
        }

        let error = await operation.value

        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(transport.state.snapshot.requests.isEmpty)
        XCTAssertTrue(transport.state.snapshot.events.isEmpty)
        XCTAssertTrue(provider.state.snapshot.requests.isEmpty)
        do {
            try await request.execute(tokenProvider: provider) {}
            XCTFail("A cancelled deletion operation cannot be reused")
        } catch {
            XCTAssertEqual(error as? Failure, .operationInProgress)
        }
        XCTAssertTrue(transport.state.snapshot.requests.isEmpty)
    }

    @MainActor
    private func makeRealGraphRequest(
        transport: MSALNativeAuthMFAURLSessionMock
    ) throws -> MSALNativeAuthMFAGraphDeletionOperation {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))

        let correlationId = UUID()
        let parameters = try MSALNativeAuthMFAGraphDeletionOperation.tokenParameters(for: account, correlationId: correlationId)
        return MSALNativeAuthMFAGraphDeletionOperation(tokenParameters: parameters) { [account] token, isolation in
            let request = try MSALNativeAuthMFAGraphDeletionRequest(
                objectId: account.objectId,
                phoneAppDetailId: account.phoneAppDetailId,
                correlationId: correlationId,
                accessToken: token
            )

            request.sessionManager.session.invalidateAndCancel()
            request.sessionManager = try XCTUnwrap(MSALNativeAuthMFAURLSessionManagerMock(session: transport))
            _ = try await request.sendMFARequest(expecting: Int.self, isolation: isolation)
        }
    }

    private func tokenProvider(returning token: MSALTokenProviderResult) -> MSALNativeAuthMFATokenProviderMock {
        let provider = MSALNativeAuthMFATokenProviderMock()
        provider.state.withValue { $0.result = .success(token) }
        return provider
    }

    private func graphToken(
        _ parameters: MSALTokenProviderParameters,
        accessToken: String = "unit-test-access-token",
        expires: Date? = Date(timeIntervalSince1970: 4_000_000_000),
        scheme: String = "Bearer",
        scopes: [String]? = nil,
        tenant: String? = nil,
        object: String? = nil,
        authority: String? = nil
    ) throws -> MSALTokenProviderResult {
        MSALTokenProviderResult(
            accessToken: accessToken,
            expiresOn: expires,
            scopes: scopes ?? parameters.scopes,
            tenantId: try tenant ?? XCTUnwrap(parameters.tenantId).uppercased(),
            objectId: try object ?? XCTUnwrap(parameters.objectId).uppercased(),
            authorityURL: try authority.map { try XCTUnwrap(URL(string: $0)) } ?? parameters.authorityURL,
            authenticationScheme: scheme
        )
    }

    func testXmlCodec_whenValidResponse_shouldReadNamespacedValuesAndCDATA() throws {
        let xml = """
        <s:Envelope xmlns:s="urn:soap"><s:Body><Response><result>Success</result>\
        <detail><![CDATA[<challenge>&value]]></detail></Response></s:Body></s:Envelope>
        """
        let root = try MSALNativeAuthMFAXMLParser.parse(Data(xml.utf8))
        let response = try root.child("Body").child("Response")
        XCTAssertEqual(root.name, "Envelope")
        XCTAssertEqual(try response.value("result"), "Success")
        XCTAssertEqual(try response.value("detail"), "<challenge>&value")
        XCTAssertNil(try response.optionalValue("absent"))
    }

    func testXmlCodec_whenEncodingReservedCharacters_shouldRoundTripTextAndAttributes() throws {
        let value = "quotes \"' <tag> & value"
        let node = MSALNativeAuthMFAXMLElement(
            name: "response", attributes: ["id": value], children: [MSALNativeAuthMFAXMLElement(name: "value", text: value)]
        )

        let encoded = node.encoded
        let decoded = try MSALNativeAuthMFAXMLParser.parse(Data(encoded.utf8))

        XCTAssertTrue(encoded.contains("&quot;&apos; &lt;tag&gt; &amp; value"))
        XCTAssertEqual(decoded.attributes["id"], value)
        XCTAssertEqual(try decoded.value("value"), value)
    }

    func testXmlCodec_whenMalformedOrEntityDeclared_shouldReject() {
        let invalid = [
            "", "<r>", "<r></other>", "<a/><b/>", "<r>&unknown;</r>",
            "<!DOCTYPE r [<!ENTITY x 'expanded'>]><r>&x;</r>",
            "<!DOCTYPE r SYSTEM 'https://untrusted.example/entity'><r/>",
            "<!ENTITY x 'expanded'><r/>"
        ].map { Data($0.utf8) } + [Data([0xFF, 0xFE, 0x00])]
        for data in invalid {
            XCTAssertThrowsError(try MSALNativeAuthMFAXMLParser.parse(data)) {
                XCTAssertEqual($0 as? Failure, .invalidResponse)
            }
        }
    }

    func testXmlCodec_whenUTF16WithoutBOMContainsEntityDeclaration_shouldRejectBothByteOrders() throws {
        let xml = "<?xml version=\"1.0\"?><!DOCTYPE r [<!ENTITY x 'value'>]><r>&x;</r>"
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
            let data = try XCTUnwrap(xml.data(using: encoding))

            let result = Result { try MSALNativeAuthMFAXMLParser.parse(data) }

            XCTAssertThrowsError(try result.get(), "\(encoding)") {
                XCTAssertEqual($0 as? Failure, .invalidResponse)
            }
        }
    }

    func testXmlCodec_whenChildDuplicatedOrNotScalar_shouldRejectLookup() throws {
        let root = try MSALNativeAuthMFAXMLParser.parse(Data("<r><v>one</v><v>two</v><nested><v/></nested></r>".utf8))
        XCTAssertThrowsError(try root.child("v")) { XCTAssertEqual($0 as? Failure, .invalidResponse) }
        XCTAssertThrowsError(try root.value("v")) { XCTAssertEqual($0 as? Failure, .invalidResponse) }
        XCTAssertThrowsError(try root.optionalValue("v")) { XCTAssertEqual($0 as? Failure, .invalidResponse) }
        XCTAssertThrowsError(try root.value("nested")) { XCTAssertEqual($0 as? Failure, .invalidResponse) }
        XCTAssertThrowsError(try root.child("absent")) { XCTAssertEqual($0 as? Failure, .invalidResponse) }
    }

    func testXmlCodec_whenDeeplyNested_shouldParseAllLevels() throws {
        let depth = 33
        let xml = String(repeating: "<n>", count: depth) + "leaf" + String(repeating: "</n>", count: depth)

        var node = try MSALNativeAuthMFAXMLParser.parse(Data(xml.utf8))

        for _ in 1..<depth {
            node = try node.child("n")
        }
        XCTAssertEqual(node.text, "leaf")
    }

    func testXmlCodec_whenManyElements_shouldPreserveAllChildren() throws {
        let childCount = 4_096
        let xml = "<r>" + String(repeating: "<n/>", count: childCount) + "</r>"

        let root = try MSALNativeAuthMFAXMLParser.parse(Data(xml.utf8))

        XCTAssertEqual(root.children.count, childCount)
    }

    func testWrappedAuthNotification_shouldPreserveEnhancedFieldsAndIgnoreValidationOnlyFields() throws {
        // Arrange
        var expected = enhancedPushFields()
        expected["authDetails"] = String(repeating: "a", count: 4097)
        var payload: [AnyHashable: Any] = expected
        payload["validationScenario"] = NSNull()
        payload["deviceToken"] = 42
        var malformed = payload
        malformed["userCredentialPolicy"] = NSNull()

        // Act
        let parsed = try XCTUnwrap(MSALNativeAuthSASNotification.parse(["data": payload], client: MSALNativeAuthSASLegacyClient()))
        let invalidPolicy = Result { try MSALNativeAuthSASNotification.parse(malformed, client: MSALNativeAuthSASLegacyClient()) }

        // Assert
        guard case .authentication(_, _, let fields) = parsed else { return XCTFail("Expected authentication") }
        XCTAssertEqual(fields, expected)

        XCTAssertThrowsError(try invalidPolicy.get()) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
    }

    func testValidationNotification_shouldReadOnlyValidationFieldsAndUseVersionOnlyAsFallback() throws {
        // Arrange
        var payload = try legacyValidationPayload()
        payload["validationScenario"] = "QrRegistration"
        payload["deviceTokenChangeVersion"] = NSNull()
        payload["userCredentialPolicy"] = NSNull()
        var missingScenario = payload
        missingScenario["validationScenario"] = ""
        var fallback = missingScenario
        fallback["deviceTokenChangeVersion"] = "v2"
        var malformed = fallback
        malformed["routingHint"] = NSNull()

        // Act
        let explicitScenario = try legacyValidation(payload).scenario
        let invalidVersion = Result { try legacyValidation(missingScenario) }
        let fallbackScenario = try legacyValidation(fallback).scenario
        let invalidRouting = Result { try legacyValidation(malformed) }

        // Assert
        XCTAssertEqual(explicitScenario, .enrollment)
        XCTAssertThrowsError(try invalidVersion.get())
        XCTAssertEqual(fallbackScenario, .tokenChange)
        XCTAssertThrowsError(try invalidRouting.get()) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
    }

    func testEnhancedChallenge_whenBoundByPhoneAppDetailId_shouldUseAccountAndNonblankRouting() throws {
        var account = try XCTUnwrap(self.account)
        account.replicationScope = "stored-scope"
        account.routingHint = "stored-hint"
        account.countryCode = "stored-country"
        account.dosPreventer = "stored-dos"
        var fields = enhancedPushFields()
        fields["phoneAppDetailId"] = account.phoneAppDetailId.uppercased()
        fields["groupKey"] = "EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE"
        fields["userObjectId"] = String(repeating: "0", count: 64)
        fields["mode"] = "sTaNdArD"
        fields["pinChangeRequired"] = "FaLsE"
        fields["oathTokenEnabled"] = "TrUe"
        fields["replicationScope"] = "new-scope"
        fields["routingHint"] = " \n"
        fields["countryCode"] = ""
        fields["dosPreventer"] = "new-dos"

        let result = try XCTUnwrap(MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: [account]
        ))

        XCTAssertEqual(result.account.phoneAppDetailId, account.phoneAppDetailId)
        XCTAssertEqual(result.expiresAt, Date(timeIntervalSince1970: 4_000_000_000))
        XCTAssertEqual(result.counter, 7)
        XCTAssertFalse(result.requiresNumberMatching)
        XCTAssertEqual(result.replicationScope, "new-scope")
        XCTAssertEqual(result.routingHint, account.routingHint)
        XCTAssertEqual(result.countryCode, account.countryCode)
        XCTAssertEqual(result.dosPreventer, "new-dos")
    }

    func testEnhancedChallenge_whenBoundByHashAndGroup_shouldUseExactObjectIdUTF8AndRejectAADGroup() throws {
        var account = try XCTUnwrap(self.account)
        var fields = enhancedPushFields()
        fields["phoneAppDetailId"] = nil
        fields["groupKey"] = account.groupKey.uppercased()
        fields["userObjectId"] = fields["userObjectId"]?.uppercased()
        let matched = try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account])
        XCTAssertEqual(matched?.account.phoneAppDetailId, account.phoneAppDetailId)

        account.objectId = account.objectId.uppercased()
        XCTAssertNil(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        fields["userObjectId"] = "575ae2e1ef8f184fdc9524d017714622c33faad6fbd31da6a20918744c0aeb44"
        XCTAssertNotNil(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))

        fields["groupKey"] = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
        account.groupKey = "EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE"
        XCTAssertNil(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
    }

    func testEnhancedChallenge_whenIncompleteOrUnmatched_shouldRequestFetchFallback() throws {
        let account = try XCTUnwrap(self.account)
        for key in ["guid", "url", "expiration", "userObjectId", "mode", "pinChangeRequired", "userCanChangePin",
                    "pinRetries", "fraudAllowed", "fraudBlock", "oathTokenEnabled", "oathCounter"] {
            var fields = enhancedPushFields()
            fields[key] = nil
            XCTAssertNil(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        }
        var fields = enhancedPushFields()
        fields["userObjectId"] = " \n"
        XCTAssertNil(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        XCTAssertNil(try MSALNativeAuthMFANotification.enhancedChallenge(from: enhancedPushFields(), guid: guid, accounts: []))
        fields = enhancedPushFields()
        fields["phoneAppDetailId"] = "unmatched"
        fields["groupKey"] = "unmatched"
        XCTAssertNil(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
    }

    func testEnhancedChallenge_whenIdentityMalformedOrAmbiguous_shouldReject() throws {
        let account = try XCTUnwrap(self.account)
        for (key, value) in [("userObjectId", account.objectId), ("userObjectId", String(repeating: "z", count: 64)),
                             ("guid", "not-a-guid"), ("tenantId", "different-tenant")] {
            var fields = enhancedPushFields()
            fields[key] = value
            XCTAssertThrowsError(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        }
        XCTAssertThrowsError(try MSALNativeAuthMFANotification.enhancedChallenge(
            from: enhancedPushFields(), guid: guid, accounts: [account, account]
        ))
    }

    func testEnhancedChallenge_whenNumericBoundsExceeded_shouldRejectWithoutChangingExpirySemantics() throws {
        let account = try XCTUnwrap(self.account)
        for (key, value) in [("expiration", "-1"), ("expiration", "18446744073709551616"),
                             ("oathCounter", "-1"), ("oathCounter", "18446744073709551616"),
                             ("pinRetries", "-2147483649"), ("pinRetries", "2147483648")] {
            var fields = enhancedPushFields()
            fields[key] = value
            XCTAssertThrowsError(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        }
        var fields = enhancedPushFields()
        fields["expiration"] = "0"
        fields["oathCounter"] = "18446744073709551615"
        fields["pinRetries"] = "-2147483648"
        let result = try XCTUnwrap(MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        XCTAssertEqual(result.expiresAt, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(result.counter, UInt64.max)
    }

    func testEnhancedChallenge_whenUnsupportedPolicyPresent_shouldNeverDowngradeToFetch() throws {
        let account = try XCTUnwrap(self.account)
        for (key, value) in [("mode", "pIn"), ("mode", "voiceprint"), ("mode", "unknown"),
                             ("pinChangeRequired", "true"), ("returnLocationData", "true"),
                             ("isSilent", "true"), ("isAppLockRequired", "yes"),
                             ("fraudAllowed", "yes"), ("oathTokenEnabled", "no"), ("userCredentialPolicy", "not-base64")] {
            for incomplete in [false, true] {
                var fields = enhancedPushFields()
                fields[key] = value
                if incomplete { fields["expiration"] = nil }
                XCTAssertThrowsError(try MSALNativeAuthMFANotification.enhancedChallenge(
                    from: fields, guid: guid, accounts: [account]
                )) {
                    XCTAssertEqual($0 as? Failure, .unsupportedPolicy)
                }
            }
        }
    }

    func testEnhancedChallenge_whenNumberMatchingOrEEIDPolicyPresent_shouldDecodeWithoutWideningLegacy() throws {
        let account = try XCTUnwrap(self.account)
        var fields = enhancedPushFields()
        fields["firstEntropyChallenge"] = "10"
        XCTAssertThrowsError(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        fields["secondEntropyChallenge"] = "20"
        fields["thirdEntropyChallenge"] = "30"
        XCTAssertTrue(try XCTUnwrap(MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: [account]
        )).requiresNumberMatching)

        fields = enhancedPushFields()
        fields["userCredentialPolicy"] = Data([0x12, 0x04, 0x10, 0x01, 0x28, 0x02]).base64EncodedString()
        XCTAssertTrue(try XCTUnwrap(MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: [account]
        )).requiresNumberMatching)
        fields["userCredentialPolicy"] = Data([0x12, 0x00]).base64EncodedString()
        XCTAssertThrowsError(try MSALNativeAuthMFANotification.enhancedChallenge(from: fields, guid: guid, accounts: [account]))
        XCTAssertNotNil(try MSALNativeAuthMFANotification.enhancedChallenge(
            from: fields, guid: guid, accounts: [account], allowsDeviceBasedPush: true
        ))
    }

    func testCredentialPolicy_whenCapabilitiesSupported_shouldCombineNumberMatchingRequirements() throws {
        // Arrange
        let phone: [UInt8] = [0x12, 2, 0x10, 1]
        let matchingPhone: [UInt8] = [0x12, 4, 0x10, 2, 0x28, 2]
        let cases: [(String, [UInt8], Bool)] = [
            ("phone only", phone, false),
            ("phone with availability", [0x12, 6, 0x08, 1, 0x10, 2, 0x38, 2], false),
            ("companion requires matching", phone + [0x22, 4, 0x28, 2, 0x38, 2], true),
            ("companion cannot clear phone matching", matchingPhone + [0x22, 2, 0x28, 0], true),
            ("platform disabled", phone + [0x2A, 2, 0x08, 0], false)
        ]
        for (name, bytes, requiresNumberMatching) in cases {
            let encoded = Data(bytes).base64EncodedString()

            // Act
            let policy = try MSALNativeAuthMFACredentialPolicy(encoded: encoded)

            // Assert
            XCTAssertEqual(policy.requiresNumberMatching, requiresNumberMatching, name)
        }
    }

    func testCredentialPolicy_whenCapabilitiesUnsupported_shouldRejectPolicy() {
        // Arrange
        let phone: [UInt8] = [0x12, 2, 0x10, 1]
        let cases: [(String, [UInt8])] = [
            ("missing phone", [0x22, 0]),
            ("unsupported phone mode", [0x12, 2, 0x10, 3]),
            ("unsupported phone matching", [0x12, 4, 0x10, 1, 0x28, 1]),
            ("unsupported phone availability", [0x12, 4, 0x10, 1, 0x38, 3]),
            ("unsupported companion matching", phone + [0x22, 2, 0x28, 1]),
            ("unsupported companion availability", phone + [0x22, 2, 0x38, 3]),
            ("unknown companion capability", phone + [0x22, 2, 0x10, 1]),
            ("platform enabled", phone + [0x2A, 2, 0x08, 1]),
            ("unknown platform capability", phone + [0x2A, 2, 0x10, 0])
        ]
        for (name, bytes) in cases {
            assertUnsupportedPolicy(Data(bytes).base64EncodedString(), name)
        }
    }

    func testCredentialPolicy_whenProtobufMalformed_shouldRejectPolicy() {
        // Arrange
        let phone: [UInt8] = [0x12, 2, 0x10, 1]
        let overflowingVarint = [UInt8](repeating: 0x80, count: 9) + [0x02]
        let cases: [(String, [UInt8])] = [
            ("length exceeds remaining bytes", [0x12, 3, 0x10, 1]),
            ("duplicate phone", phone + phone),
            ("duplicate mode", [0x12, 4, 0x10, 1, 0x10, 2]),
            ("unknown message", phone + [0x32, 0]),
            ("unknown phone field", [0x12, 4, 0x10, 1, 0x48, 0]),
            ("zero field number", phone + [0, 0]),
            ("scalar instead of message", phone + [0x20, 0]),
            ("message instead of scalar", [0x12, 4, 0x10, 1, 0x2A, 0]),
            ("unsupported wire type", phone + [0x25, 0, 0, 0, 0]),
            ("truncated tag", phone + [0x80]),
            ("truncated length", phone + [0x22, 0x80]),
            ("truncated scalar", [0x12, 4, 0x10, 1, 0x28, 0x80]),
            ("overflowing scalar", phone + [0x22, 11, 0x28] + overflowingVarint)
        ]
        for (name, bytes) in cases {
            assertUnsupportedPolicy(Data(bytes).base64EncodedString(), name)
        }
    }

    private func assertUnsupportedPolicy(_ encoded: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        // Act
        let result = Result { try MSALNativeAuthMFACredentialPolicy(encoded: encoded) }

        // Assert
        XCTAssertThrowsError(try result.get(), name, file: file, line: line) { error in
            XCTAssertEqual(error as? Failure, .unsupportedPolicy, name, file: file, line: line)
        }
    }

    func testAccountRecord_whenDecodingExistingStorage_shouldPreserveIDKeyOnRoundTrip() throws {
        // Arrange
        let legacyRecord: [String: String] = [
            "id": "registration-one", "name": "Test account", "username": "user@example.test",
            "secret": "unit-test-secret", "groupKey": "unit-test-group",
            "tenantId": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "objectId": "11111111-aaaa-bbbb-cccc-222222222222",
            "endpoint": "https://sas.microsoft.com/pad",
            "replicationScope": "", "routingHint": "", "countryCode": "",
            "activatedToken": "unit-test-apns-token", "dosPreventer": "unit-test-dos"
        ]
        let data = try JSONSerialization.data(withJSONObject: legacyRecord)

        // Act
        let decoded = try JSONDecoder().decode(MSALNativeAuthMFAAccountRecord.self, from: data)
        let encoded = try JSONEncoder().encode(decoded)
        let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: String])

        // Assert
        XCTAssertEqual(decoded.phoneAppDetailId, "registration-one")
        XCTAssertEqual(roundTrip, legacyRecord)
        XCTAssertNil(roundTrip["phoneAppDetailId"])
    }

    func testAccountRecord_whenLegacyTokenMissingOrNull_shouldDecodeEmptyToken() throws {
        let account = try XCTUnwrap(self.account)
        var accountJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
        for missing in [true, false] {
            if missing {
                accountJSON.removeValue(forKey: "activatedToken")
            } else {
                accountJSON["activatedToken"] = NSNull()
            }
            let decoded = try JSONDecoder().decode(
                MSALNativeAuthMFAAccountRecord.self, from: JSONSerialization.data(withJSONObject: accountJSON)
            )
            XCTAssertTrue(decoded.activatedToken.isEmpty)
            XCTAssertEqual(decoded.phoneAppDetailId, account.phoneAppDetailId)
        }
    }

    func testTokenStorage_whenDecodingGlobalHistory_shouldRequireNonemptyActivatedToken() throws {
        for activatedToken in ["", token] {
            let snapshot: [String: Any] = [
                "accounts": [],
                "activatedToken": activatedToken,
                "previousToken": "previous"
            ]
            let decoded = try JSONDecoder().decode(
                MSALNativeAuthMFAStoredState.self, from: JSONSerialization.data(withJSONObject: snapshot)
            )
            XCTAssertEqual(decoded.activatedToken, activatedToken.isEmpty ? nil : token)
            XCTAssertEqual(decoded.previousToken, activatedToken.isEmpty ? nil : "previous")
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
            XCTAssertEqual(encoded["activatedToken"] as? String, decoded.activatedToken)
            XCTAssertEqual(encoded["previousToken"] as? String, decoded.previousToken)
        }
    }

    func testTokenStorage_whenAccountTokenMissing_shouldDecodeAndMigrateWithoutNetwork() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var accountJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
        for missing in [true, false] {
            if missing {
                accountJSON.removeValue(forKey: "activatedToken")
            } else {
                accountJSON["activatedToken"] = NSNull()
            }
            let decoded = try JSONDecoder().decode(
                MSALNativeAuthMFAAccountRecord.self, from: JSONSerialization.data(withJSONObject: accountJSON)
            )
            storage.state.withValue {
                $0.stored = MSALNativeAuthMFAStoredState(accounts: [decoded], activatedToken: token, previousToken: "previous")
            }
            let sut = try makeManager()

            // Act
            try await sut.updatePushRegistration(deviceToken: Data([0]), apnsEnvironment: .production)

            // Assert
            XCTAssertTrue(decoded.activatedToken.isEmpty)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, token)
            XCTAssertEqual(storage.state.snapshot.stored.previousToken, "previous")
        }
        XCTAssertFalse(sas.state.snapshot.calls.contains {
            if case .startTokenChange = $0 { return true }
            return false
        })
    }

    func testUpdatePushRegistration_whenEmptyAccountStartFails_shouldRetryV2AfterRestart() async throws {
        // Arrange
        let expectedToken = "apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = ""
            $0.stored.previousToken = "previous"
        }
        sas.state.withValue {
            $0.startTokenChange = .failure(Failure.transportFailure)
        }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, "previous")
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)

        // Arrange
        let restarted = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
            )))
            $0.onStartTokenChange = { _ in
                _ = try await restarted.handlePushNotification(payload: sas.notificationPayload())
            }
        }

        // Act
        try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, expectedToken, .production, endpoint),
            .startTokenChange(account.phoneAppDetailId, expectedToken, .production, endpoint),
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, endpoint)
        ])
    }

    func testTokenStorage_whenMissingTokenMigrationSaveFails_shouldReportStorageFailure() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = ""
            $0.saveError = Failure.storageFailure(status: -1)
        }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([0]), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testTokenStorage_whenNoAccounts_shouldRotateGlobalPairAndRetainEnvironmentIdentity() async throws {
        // Arrange
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored = MSALNativeAuthMFAStoredState() }
        let sut = try makeManager()

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)
        let previousAfterSandbox = storage.state.snapshot.stored.previousToken
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        let saved = storage.state.snapshot.stored
        let decoded = try JSONDecoder().decode(MSALNativeAuthMFAStoredState.self, from: JSONEncoder().encode(saved))

        // Assert
        XCTAssertNil(previousAfterSandbox)
        XCTAssertEqual(saved.activatedToken, "apns2-01")
        XCTAssertEqual(saved.previousToken, "sb-apns2-01")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 2)
        XCTAssertEqual(decoded.activatedToken, "apns2-01")
        XCTAssertEqual(decoded.previousToken, "sb-apns2-01")
    }

    func testTokenStorage_whenGlobalWriteFails_shouldKeepObservationOnlyUntilRestart() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let challenge = try makeChallenge()
        let sut = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .failure(Failure.transportFailure)
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge), .success(challenge)]
        }
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        storage.state.withValue { $0.saveError = nil }
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let restarted = try makeManager()
        _ = try await restarted.handlePushNotification(payload: sas.notificationPayload())
        let fetchedTokens = sas.state.snapshot.calls.compactMap { call -> String? in
            if case .authentication(_, let token, _, _, _) = call { return token }
            return nil
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(fetchedTokens, ["apns2-01", token])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
    }

    func testTokenStorage_whenGlobalChanges_shouldUpdateAllAccountsAndUseGlobalPredecessor() async throws {
        // Arrange
        let expectedToken = "apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        second.activatedToken = expectedToken
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = "older-account-token"
            $0.stored.accounts.append(second)
        }
        let sut = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
            )))
            $0.onStartTokenChange = { _ in _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testTokenStorage_whenAccountSaveFailsAndGlobalAlreadyMatches_shouldKeepConfirmedTokenInMemory() async throws {
        // Arrange
        let expectedToken = "apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        storage.state.withValue {
            $0.stored.activatedToken = expectedToken
            $0.saveError = Failure.storageFailure(status: -1)
        }
        let sut = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
            )))
            $0.onStartTokenChange = { _ in _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            $0.discoveries = [.success(nil), .success(nil)]
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        _ = try await sut.pullPendingNotifications()
        let restarted = try makeManager()
        _ = try await restarted.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
    }

    func testTokenStorage_whenEnrolling_shouldInitializeOnlyMissingGlobalToken() async throws {
        // Arrange
        let expectedToken = "apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let parameters = MSALNativeAuthMFARegistrationParameters(activationCode: "activation", activationURL: endpoint.absoluteString)
        for global in [nil, "existing-global"] as [String?] {
            let previous = global == nil ? nil : "previous"
            storage.state.withValue {
                $0.stored = MSALNativeAuthMFAStoredState(activatedToken: global, previousToken: previous)
                $0.saveError = Failure.storageFailure(status: -1)
            }
            let sut = try makeManager()
            let saveError = await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
            storage.state.withValue { $0.saveError = nil }
            sas.state.withValue {
                $0.activation = .success(MSALNativeAuthSASActivationResult(
                    username: account.username, secret: account.secret, confirmationCode: "confirmation",
                    tenantId: account.tenantId, objectId: account.objectId
                ))
                $0.validation = .success(MSALNativeAuthSASValidationResult(
                    username: account.username, accountName: account.name,
                    groupKey: account.groupKey, dosPreventer: account.dosPreventer
                ))
                $0.confirmation = .success(account.phoneAppDetailId)
                $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                    guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
                )))
                $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            }

            // Act
            _ = try await sut.registerAuthMethod(registrationParameters: parameters)

            // Assert
            XCTAssertEqual((saveError as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
            XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
            XCTAssertEqual(storage.state.snapshot.stored.activatedToken, global ?? expectedToken)
            XCTAssertEqual(storage.state.snapshot.stored.previousToken, previous)
        }
    }

    func testPendingTokenProjection_shouldPrecedeGroupingAndPreserveAccountIdentity() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        second.activatedToken = "different-account-token"
        storage.state.withValue {
            $0.stored.accounts.append(second)
            $0.stored.activatedToken = "global-token"
            $0.stored.previousToken = "global-previous"
        }
        sas.state.withValue {
            $0.discoveries = [.success(nil)]
        }
        let sut = try makeManager()

        // Act
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), ["global-token"])
        XCTAssertEqual(sas.state.snapshot.calls, [.discover(account.phoneAppDetailId, "global-previous", endpoint)])
        XCTAssertEqual(storage.state.snapshot.stored.accounts, [account, second])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)

        // Arrange
        let pending = try makePendingAuthentication()
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.discoveries = [.success(pending)]
            $0.authentications = [.success(challenge)]
        }

        // Act
        let discovered = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(discovered.count, 1)
        XCTAssertEqual(sas.state.snapshot.authenticationAccounts, [account])
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), ["global-token", "global-token"])
    }

    func testPendingTokenProjection_whenGlobalTokenMissing_shouldPreservePerAccountToken() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.activatedToken = nil }
        sas.state.withValue { $0.discoveries = [.success(nil)] }
        let sut = try makeManager()

        // Act
        _ = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), [token])
    }

    func testTokenStorage_whenEnrollingAfterEmptyAccountValidationFails_shouldRequireV2AfterRestart() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let parameters = MSALNativeAuthMFARegistrationParameters(activationCode: "activation", activationURL: endpoint.absoluteString)
        let guid = self.guid
        let replacementToken = "apns2-01"
        let newRegistrationId = "new-registration"
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = ""
            $0.stored.activatedToken = nil
        }
        sas.state.withValue {
            $0.startTokenChange = .failure(Failure.transportFailure)
        }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertNil(storage.state.snapshot.stored.activatedToken)
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, replacementToken, .production, endpoint)
        ])

        // Arrange
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(newRegistrationId)
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            )))
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        }

        // Act
        let registration = try await sut.registerAuthMethod(
            registrationParameters: parameters
        )

        // Assert
        XCTAssertEqual(registration.registrationId, newRegistrationId)
        let enrolledState = storage.state.snapshot
        XCTAssertEqual(enrolledState.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId, newRegistrationId])
        XCTAssertEqual(enrolledState.stored.accounts.map(\.activatedToken), ["", replacementToken])
        XCTAssertNil(enrolledState.stored.activatedToken)
        XCTAssertNil(enrolledState.stored.previousToken)
        XCTAssertEqual(enrolledState.saveAttempts.count, 1)

        // Arrange
        let restarted = try makeManager()
        sas.state.withValue {
            $0.calls = []
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { pendingAccount in
                sas.state.withValue {
                    $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                        guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: pendingAccount.tenantId
                    )))
                }
                _ = try await restarted.handlePushNotification(payload: sas.notificationPayload())
            }
        }

        // Act
        try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, replacementToken, .production, endpoint),
            .completeTokenChange(account.phoneAppDetailId, replacementToken, 7, endpoint),
            .startTokenChange(newRegistrationId, replacementToken, .production, endpoint),
            .completeTokenChange(newRegistrationId, replacementToken, 7, endpoint)
        ])
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [replacementToken, replacementToken])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, replacementToken)
        XCTAssertNil(storage.state.snapshot.stored.previousToken)
    }

    func testRegisteredAuthMethods_whenStored_shouldProjectMetadataAndCacheSnapshot() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let device = try XCTUnwrap(self.device)
        let account = try XCTUnwrap(self.account)
        let sut = try makeManager()

        // Act
        let registrations = try await sut.registeredAuthMethods()
        let repeated = try await sut.registeredAuthMethods()

        // Assert
        XCTAssertEqual(registrations.count, 1)
        XCTAssertEqual(registrations.first?.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(registrations.first?.accountName, account.name)
        XCTAssertEqual(registrations.first?.username, account.username)
        XCTAssertEqual(repeated.count, 1)
        XCTAssertEqual(storage.state.snapshot.loadCount, 1)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(graph.state.snapshot.accounts.isEmpty)
        XCTAssertEqual(device.snapshot.calls, 0)
    }

    func testUpdatePushRegistration_whenTokenOversized_shouldFailBeforeStorageOrNetwork() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let token = self.token
        let data = Data(repeating: 0, count: 4097)
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .sandbox)
        }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertEqual(failure.reason, .invalidDeviceToken)
        XCTAssertEqual(storage.state.snapshot.loadCount, 0)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(graph.state.snapshot.accounts.isEmpty)
        XCTAssertTrue(provider.state.snapshot.requests.isEmpty)
    }

    func testRegisteredAuthMethods_whenStorageThrowsUnknownError_shouldSanitizeAndCorrelateFailures() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue {
            $0.loadError = NSError(domain: "unit-test-private-domain", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "unit-test-sensitive-details"
            ])
        }
        let sut = try makeManager()

        // Act
        let first = await captureMFAOperationError { try await sut.registeredAuthMethods() }
        let second = await captureMFAOperationError { try await sut.registeredAuthMethods() }

        // Assert
        let firstError = try XCTUnwrap(first as? MSALNativeAuthMFAError)
        let secondError = try XCTUnwrap(second as? MSALNativeAuthMFAError)
        XCTAssertTrue(firstError.isGeneralError)
        XCTAssertNil(firstError.reason)
        XCTAssertEqual(firstError.errorDescription, "Unable to complete the MFA operation.")
        XCTAssertNotEqual(firstError.correlationId, secondError.correlationId)
        XCTAssertEqual(storage.state.snapshot.loadCount, 2)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testRegisteredAuthMethods_whenTaskCancelled_shouldPropagateCancellationBeforeStorage() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let sut = try makeManager()

        // Act
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await captureMFAOperationError { try await sut.registeredAuthMethods() }
        }
        let error = await operation.value

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(storage.state.snapshot.loadCount, 0)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testUpdatePushRegistration_whenNoAccounts_shouldPersistEncodedTokenWithoutNetwork() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [] }
        let data = Data([0x01, 0xab])
        let sut = try makeManager()

        // Act
        try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "sb-apns2-01ab")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testUpdatePushRegistration_whenTokenInvalid_shouldNotChangeStoredState() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let token = self.token
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data(), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidDeviceToken)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testUpdatePushRegistration_whenValidationArrives_shouldCompleteAccountsSequentially() async throws {
        let expectedToken = "apns2-03"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let token = self.token
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        let statesAtStart = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAStoredState]>([])
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(tokenChangePush)
            $0.onStartTokenChange = { _ in
                let saved = storage.state.snapshot.stored
                statesAtStart.withValue { $0.append(saved) }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }
        let data = Data([0x03])

        // Act
        try await sut.updatePushRegistration(deviceToken: data, apnsEnvironment: .production)

        // Assert
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(saved.previousToken, token)
        XCTAssertEqual(saved.activatedToken, expectedToken)
        let checkpoints = statesAtStart.snapshot
        XCTAssertEqual(checkpoints.count, 2)
        XCTAssertEqual(checkpoints.first?.activatedToken, token)
        XCTAssertEqual(checkpoints.first?.accounts.first?.activatedToken, token)
        XCTAssertEqual(checkpoints.last?.activatedToken, token)
        XCTAssertEqual(checkpoints.last?.accounts.last?.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, expectedToken, .production, endpoint),
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, endpoint),
            .startTokenChange(second.phoneAppDetailId, expectedToken, .production, endpoint),
            .completeTokenChange(second.phoneAppDetailId, expectedToken, 7, endpoint)
        ])
    }

    func testUpdatePushRegistration_whenStartFails_shouldContinueAndRetryOnSameManager() async throws {
        // Arrange
        let expectedToken = "apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    throw Failure.transportFailure
                }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let savedAfterFailure = storage.state.snapshot.stored
        let delayedPush = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        sas.state.withValue {
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(savedAfterFailure.accounts.map(\.activatedToken), [token, expectedToken])
        XCTAssertEqual(savedAfterFailure.activatedToken, expectedToken)
        XCTAssertEqual(savedAfterFailure.previousToken, token)
        XCTAssertEqual((delayedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId, account.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenAllStartsFail_shouldReportFirstFailureAndReleaseBusyState() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    throw Failure.transportFailure
                }
                throw Failure.invalidResponse
            }
        }

        for _ in 0..<2 {
            // Act
            let error = await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }

            // Assert
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        }

        // Assert
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [token, token])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "apns2-01")
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId, account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenConfirmedSaveFails_shouldRetainSuccessAndContinue() async throws {
        // Arrange
        let expectedToken = "apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let sut = try makeManager()
        let pushErrors = MSALNativeAuthMFAMockState<[Error?]>([])
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }
                }
                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                pushErrors.withValue { $0.append(error) }
                storage.state.withValue { $0.saveError = nil }
            }
        }

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let savedAfterFailure = storage.state.snapshot.stored
        sas.state.withValue {
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertNil(error)
        XCTAssertEqual(pushErrors.snapshot.count, 2)
        XCTAssertNil(pushErrors.snapshot[0])
        XCTAssertNil(pushErrors.snapshot[1])
        XCTAssertEqual(savedAfterFailure.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(savedAfterFailure.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenStartFailsDuringComplete_shouldSettleCallbackBeforeAdvancing() async throws {
        // Arrange
        let expectedToken = "apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let started = expectation(description: "First Start is in flight")
        let waiting = expectation(description: "Failed Start waits for already accepted Complete")
        let completionStarted = AsyncStream<Void>.makeStream()
        let finishCompletion = AsyncStream<Void>.makeStream()
        defer {
            completionStarted.continuation.finish()
            finishCompletion.continuation.finish()
        }
        let sut = try makeManager(onValidationWaitStarted: { waiting.fulfill() })
        let statesAtStart = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAStoredState]>([])
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                statesAtStart.withValue { $0.append(storage.state.snapshot.stored) }
                if current.phoneAppDetailId == account.phoneAppDetailId {
                    started.fulfill()
                    var iterator = completionStarted.stream.makeAsyncIterator()
                    _ = await iterator.next()
                    throw Failure.transportFailure
                }
                sas.state.withValue { $0.onCompleteTokenChange = nil }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
            $0.onCompleteTokenChange = {
                completionStarted.continuation.yield(())
                var iterator = finishCompletion.stream.makeAsyncIterator()
                _ = await iterator.next()
                try Task.checkCancellation()
            }
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [started], timeout: 1)
        let validation = Task { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        defer { validation.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let startsBeforeCompletion = statesAtStart.snapshot.count
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let overlap = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        finishCompletion.continuation.yield(())
        _ = try await validation.value
        let error = await update.value

        // Assert
        XCTAssertEqual(startsBeforeCompletion, 1)
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertEqual((overlap as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(statesAtStart.snapshot.count, 2)
        XCTAssertEqual(statesAtStart.snapshot.last?.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .completeTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenOutcomeUnknown_shouldStartFreshAfterRestart() async throws {
        let expectedToken = "apns2-01"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let token = self.token
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .failure(Failure.transportFailure)
            $0.notification = .success(tokenChangePush)
        }
        let sut = try makeManager()
        let statesAtStart = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAStoredState]>([])

        // Act
        let first = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let globalAfterFailure = storage.state.snapshot.stored.activatedToken
        let restarted = try makeManager()
        let delayedPush = await captureMFAOperationError {
            try await restarted.handlePushNotification(payload: sas.notificationPayload())
        }
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                statesAtStart.withValue { $0.append(storage.state.snapshot.stored) }
                _ = try await restarted.handlePushNotification(payload: sas.notificationPayload())
            }
        }
        try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual((delayedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        let stateAtStart = try XCTUnwrap(statesAtStart.snapshot.first)
        XCTAssertEqual(globalAfterFailure, expectedToken)
        XCTAssertEqual(stateAtStart.activatedToken, expectedToken)
        XCTAssertEqual(stateAtStart.accounts.first?.activatedToken, token)
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(saved.previousToken, token)
        XCTAssertEqual(saved.activatedToken, expectedToken)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .startTokenChange = $0 { return true }
            return false
        }.count, 2)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenCompletionFails_shouldAdvanceGlobalButNotAccountToken() async throws {
        let expectedToken = "apns2-02"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let token = self.token
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        let sut = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .failure(Failure.invalidResponse)
            $0.notification = .success(tokenChangePush)
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }

        // Act
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([2]), apnsEnvironment: .production)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.activatedToken, expectedToken)
        XCTAssertEqual(saved.accounts.first?.activatedToken, token)
        XCTAssertEqual(saved.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, expectedToken, .production, endpoint),
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, endpoint)
        ])
    }

    func testUpdatePushRegistration_whenCancelled_shouldAcceptDelayedValidationWithoutWaiter() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
            $0.completeTokenChange = .success(())
            $0.notification = .success(tokenChangePush)
        }
        let sut = try makeManager()

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        let error = await update.value
        let savesBeforePush = storage.state.snapshot.saveAttempts.count
        let overlappingUpdate = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual((overlappingUpdate as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(savesBeforePush, 0)
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "apns2-01")
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .startTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenWaiting_shouldResumeOnceDespiteDuplicatePushes() async throws {
        let expectedToken = "apns2-01"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let duplicateSessionCount = MSALNativeAuthMFAMockState<Int?>(nil)
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onCompleteTokenChange = {
                let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
                duplicateSessionCount.withValue { $0 = sessions.count }
            }
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let error = await update.value
        let repeatedPush = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

        // Assert
        XCTAssertNil(error)
        XCTAssertEqual(duplicateSessionCount.snapshot, 0)
        XCTAssertEqual((repeatedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenCancelledWhileWaiting_shouldDetachAndAcceptDelayedPush() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        update.cancel()
        let error = await update.value
        let stateBeforePush = storage.state.snapshot.stored
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(stateBeforePush.accounts.first?.activatedToken, token)
        XCTAssertEqual(stateBeforePush.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, "apns2-01")
        XCTAssertEqual(storage.state.snapshot.stored.accounts.last?.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenEnrollmentGraceIsImmediate_shouldStillWaitForValidation() async throws {
        let expectedToken = "apns2-01"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            XCTFail("Token updates must not start the enrollment grace period")
        }, onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let stateBeforePush = storage.state.snapshot.stored
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let error = await update.value

        // Assert
        XCTAssertNil(error)
        XCTAssertEqual(stateBeforePush.accounts.first?.activatedToken, token)
        XCTAssertEqual(stateBeforePush.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
    }

    func testUpdatePushRegistration_whenWaitingCompletionFails_shouldContinueAndRetryFailedAccount() async throws {
        let expectedToken = "apns2-01"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let waiting = expectation(description: "Validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .failure(Failure.invalidResponse)
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId != account.phoneAppDetailId {
                    sas.state.withValue { $0.completeTokenChange = .success(()) }
                    _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
                }
            }
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let pushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let updateError = await update.value
        let savedAfterFailure = storage.state.snapshot.stored
        sas.state.withValue {
            $0.onStartTokenChange = { _ in
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        // Assert
        XCTAssertEqual((pushError as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertEqual((updateError as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertEqual(savedAfterFailure.accounts.map(\.activatedToken), [token, expectedToken])
        XCTAssertEqual(savedAfterFailure.activatedToken, expectedToken)
        XCTAssertEqual(savedAfterFailure.previousToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId, account.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenNewTokenArrivesWhileWaiting_shouldNotStartAnotherRequest() async throws {
        let expectedToken = "apns2-01"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let waiting = expectation(description: "Token A validation continuation installed")
        let sut = try makeManager(onValidationWaitStarted: {
            waiting.fulfill()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(notification)
            $0.onStartTokenChange = { current in
                if current.phoneAppDetailId == "registration-two" {
                    _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
                }
            }
        }

        // Act
        let update = Task {
            await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
        }
        defer { update.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let overlapError = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([2]), apnsEnvironment: .production)
        }
        let stateBeforePush = storage.state.snapshot.stored
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let updateError = await update.value

        // Assert
        XCTAssertEqual((overlapError as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(stateBeforePush.activatedToken, token)
        XCTAssertNil(updateError)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, expectedToken, .production, endpoint),
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, endpoint),
            .startTokenChange(second.phoneAppDetailId, expectedToken, .production, endpoint),
            .completeTokenChange(second.phoneAppDetailId, expectedToken, 7, endpoint)
        ])

        // Arrange
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge), .success(challenge)]
        }

        // Act
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let restarted = try makeManager()
        _ = try await restarted.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .authentication(_, let token, _, _, _) = call { return token }
            return nil
        }, ["apns2-02", expectedToken])
    }

    func testRegistration_whenManualOrQR_shouldSendSameCodeAndURLToSAS() async throws {
        // Arrange
        let manager = try makeManager()
        let sas = try XCTUnwrap(self.sas)
        sas.state.withValue { $0.activation = .failure(Failure.invalidResponse) }
        let url = "https://sas.microsoft.com/activation"
        let manual = MSALNativeAuthMFARegistrationParameters(activationCode: " A+B ", activationURL: " \(url) ")
        let links = [
            "custom://activate_account?code=A%2BB&url=\(url)",
            "https://login.microsoftonline.com/authenticatorApp/activateAccount?accountType=mfa&code=A%2BB&url=\(url)",
            "https://login.microsoftonline.us/authenticatorapp/activateaccount?accountType=MFA&code=A%2BB&url=\(url)",
            "https://login.chinacloudapi.cn/authenticatorApp/activateAccount?accountType=mfa&code=A%2BB&url=\(url)"
        ]
        let inputs = [manual] + links.map { MSALNativeAuthMFARegistrationParameters(qrCode: $0) }

        for input in inputs {
            // Act
            let error = await captureMFAOperationError { try await manager.registerAuthMethod(registrationParameters: input) }

            // Assert
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        }

        // Assert
        XCTAssertEqual(sas.state.snapshot.calls.count, inputs.count)
        for call in sas.state.snapshot.calls {
            guard case .activate(let code, let endpoint, _, _) = call else { return XCTFail("Expected activation") }
            XCTAssertEqual(code, "A+B")
            XCTAssertEqual(endpoint.absoluteString, url)
        }
    }

    func testRegistrationParameters_whenMalformed_shouldFailBeforeStorageOrSAS() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let manager = try makeManager()
        let url = "https://sas.microsoft.com/activation"
        let malformedInputs = [
            MSALNativeAuthMFARegistrationParameters(qrCode: "custom://activate_account?code=a&code=b&url=\(url)"),
            MSALNativeAuthMFARegistrationParameters(qrCode: "custom://activate_account?code=a&url=\(url)&url=\(url)"),
            MSALNativeAuthMFARegistrationParameters(qrCode:
                "https://login.microsoftonline.com/authenticatorApp/activateAccount?accountType=mfa&accountType=msa&code=a&url=\(url)"),
            MSALNativeAuthMFARegistrationParameters(qrCode: "https://example.test/activateAccount?code=a&url=\(url)"),
            MSALNativeAuthMFARegistrationParameters(activationCode: "  ", activationURL: url),
            MSALNativeAuthMFARegistrationParameters(activationCode: "a", activationURL: "relative")
        ]
        for parameters in malformedInputs {
            // Act
            let error = await captureMFAOperationError { try await manager.registerAuthMethod(registrationParameters: parameters) }

            // Assert
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidActivationInput)
        }
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertEqual(storage.state.snapshot.loadCount, 0)
    }

    func testRegisterAuthMethod_whenPushTokenMissing_shouldFailWithoutActivation() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let device = try XCTUnwrap(self.device)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.activatedToken = nil }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: activation)
        }

        // Assert
        XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isPushTokenMissing == true)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(device.snapshot.calls, 0)
    }

    func testRegisterAuthMethod_whenValidationArrivesDuringActivation_shouldConfirmAndPersistRegistration() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let device = try XCTUnwrap(self.device)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let token = self.token
        let enrollmentPush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username,
                secret: account.secret,
                confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId,
                objectId: account.objectId,
                replicationScope: "region",
                routingHint: "hint",
                countryCode: "US"
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(enrollmentPush)
        }
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            XCTFail("Completed validation must not start a grace period")
        })
        let savesBeforeConfirmation = MSALNativeAuthMFAMockState<Int?>(nil)
        sas.state.withValue {
            $0.onActivate = {
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
                savesBeforeConfirmation.withValue { $0 = storage.state.snapshot.saveAttempts.count }
            }
        }

        // Act
        let result = try await sut.registerAuthMethod(
            registrationParameters: activation
        )

        // Assert
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(result.username, account.username)
        XCTAssertEqual(device.snapshot.calls, 1)
        XCTAssertEqual(savesBeforeConfirmation.snapshot, 0)
        let saved = storage.state.snapshot
        XCTAssertEqual(saved.stored.accounts.first?.secret, account.secret)
        XCTAssertEqual(saved.stored.accounts.first?.replicationScope, "region")
        XCTAssertEqual(saved.stored.accounts.first?.routingHint, "hint")
        XCTAssertEqual(saved.stored.accounts.first?.countryCode, "US")
        XCTAssertEqual(saved.stored.accounts.first?.activatedToken, token)
        XCTAssertEqual(saved.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenValidationInFlightAtActivationResponse_shouldFinishWithinGrace() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let waiting = expectation(description: "Enrollment continuation installed")
        let deadlineStopped = expectation(description: "Enrollment deadline cancelled")
        let activationStarted = expectation(description: "Activation started")
        let validationStarted = AsyncStream<Void>.makeStream()
        let finishValidation = AsyncStream<Void>.makeStream()
        let deadline = AsyncStream<Void>.makeStream()
        defer {
            deadline.continuation.finish()
            validationStarted.continuation.finish()
            finishValidation.continuation.finish()
        }
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            defer { deadlineStopped.fulfill() }
            waiting.fulfill()
            var iterator = deadline.stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(notification)
            $0.onActivate = {
                activationStarted.fulfill()
                var iterator = validationStarted.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
            $0.onValidateDeviceToken = {
                validationStarted.continuation.yield(())
                var iterator = finishValidation.stream.makeAsyncIterator()
                _ = await iterator.next()
                try Task.checkCancellation()
            }
        }

        // Act
        let registration = Task {
            try await sut.registerAuthMethod(registrationParameters: activation)
        }
        defer { registration.cancel() }
        await fulfillment(of: [activationStarted], timeout: 1)
        let validation = Task { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        defer { validation.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let stateBeforePush = storage.state.snapshot.stored
        let latePushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        finishValidation.continuation.yield(())
        _ = try await validation.value
        let result = try await registration.value
        await fulfillment(of: [deadlineStopped], timeout: 1)

        // Assert
        XCTAssertTrue(stateBeforePush.accounts.isEmpty)
        XCTAssertEqual((latePushError as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenPushMissesActivationWindow_shouldRejectLateAndRestartedPushes() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let waiting = expectation(description: "Enrollment grace started")
        let finished = expectation(description: "Enrollment wait ended")
        let deadline = AsyncStream<Void>.makeStream()
        defer { deadline.continuation.finish() }
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            waiting.fulfill()
            var iterator = deadline.stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(notification)
        }

        // Act
        let registration = Task {
            defer { finished.fulfill() }
            return await captureMFAOperationError {
                try await sut.registerAuthMethod(registrationParameters: activation)
            }
        }
        defer { registration.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        let duringGraceError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        deadline.continuation.yield(())
        await fulfillment(of: [finished], timeout: 1)
        registration.cancel()
        let error = await registration.value
        let stateBeforePush = storage.state.snapshot.stored
        let lateError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let restarted = try makeManager()
        let restartedError = await captureMFAOperationError { try await restarted.handlePushNotification(payload: sas.notificationPayload()) }
        let writesBeforeRetry = storage.state.snapshot.saveAttempts.count
        sas.state.withValue {
            $0.onActivate = { _ = try await restarted.handlePushNotification(payload: sas.notificationPayload()) }
        }
        let result = try await restarted.registerAuthMethod(
            registrationParameters: activation
        )

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .validationTimedOut)
        XCTAssertEqual((duringGraceError as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual((lateError as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual((restartedError as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(writesBeforeRetry, 0)
        XCTAssertTrue(stateBeforePush.accounts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenInFlightValidationOutlastsGrace_shouldNotConfirmAutomatically() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activationStarted = expectation(description: "Activation started")
        let waiting = expectation(description: "Enrollment grace started")
        let finished = expectation(description: "Enrollment wait ended")
        let validationStarted = AsyncStream<Void>.makeStream()
        let finishValidation = AsyncStream<Void>.makeStream()
        let deadline = AsyncStream<Void>.makeStream()
        defer {
            deadline.continuation.finish()
            validationStarted.continuation.finish()
            finishValidation.continuation.finish()
        }
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            waiting.fulfill()
            var iterator = deadline.stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        })
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(notification)
            $0.onActivate = {
                activationStarted.fulfill()
                var iterator = validationStarted.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
            $0.onValidateDeviceToken = {
                validationStarted.continuation.yield(())
                var iterator = finishValidation.stream.makeAsyncIterator()
                _ = await iterator.next()
                try Task.checkCancellation()
            }
        }

        // Act
        let registration = Task {
            defer { finished.fulfill() }
            return await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        }
        defer { registration.cancel() }
        await fulfillment(of: [activationStarted], timeout: 1)
        let validation = Task { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        defer { validation.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        deadline.continuation.yield(())
        await fulfillment(of: [finished], timeout: 1)
        registration.cancel()
        let error = await registration.value
        let latePushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let overlapError = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        finishValidation.continuation.yield(())
        _ = try await validation.value
        let afterValidation = storage.state.snapshot.stored
        let writesBeforeRetry = storage.state.snapshot.saveAttempts.count
        let callsBeforeRetry = sas.state.snapshot.calls
        sas.state.withValue {
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            $0.onValidateDeviceToken = nil
        }
        let result = try await sut.registerAuthMethod(registrationParameters: activation)

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .validationTimedOut)
        XCTAssertEqual((latePushError as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual((overlapError as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertTrue(afterValidation.accounts.isEmpty)
        XCTAssertEqual(writesBeforeRetry, 0)
        XCTAssertEqual(callsBeforeRetry, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint)
        ])
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(sas.state.snapshot.calls, callsBeforeRetry + [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenActivationFails_shouldRejectNewValidationWithoutGrace() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .failure(Failure.transportFailure)
            $0.notification = .success(notification)
        }
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            XCTFail("Activation failure must not start a grace period")
        })

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: activation)
        }
        let lateError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let restarted = try makeManager()
        let restartedError = await captureMFAOperationError { try await restarted.handlePushNotification(payload: sas.notificationPayload()) }
        let freshActivation = MSALNativeAuthMFARegistrationParameters(activationCode: "fresh-activation", activationURL: endpoint.absoluteString)
        let retryError = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: freshActivation)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual((lateError as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual((restartedError as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual((retryError as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .activate("fresh-activation", endpoint, token, "Unit Test Device")
        ])
    }

    func testRegisterAuthMethod_whenActivationSecretInvalidDespiteValidation_shouldNotConfirmOrPersist() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = account.endpoint
        let code = "test-activation"
        let parameters = MSALNativeAuthMFARegistrationParameters(activationCode: code, activationURL: endpoint.absoluteString)
        let notification = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        )
        for secret in [" \t\n", "MYA", "MY="] {
            let xml = try MSALNativeAuthMFAXMLParser.parse(Data("""
            <ActivateNewResponse><activationInfo>
            <Username>\(account.username)</Username><OathTokenSecretKey>\(secret)</OathTokenSecretKey>
            <ConfirmationCode>confirmation</ConfirmationCode><TenantId>\(account.tenantId)</TenantId>
            <AzureObjectId>\(account.objectId)</AzureObjectId></activationInfo></ActivateNewResponse>
            """.utf8))
            let sas = MSALNativeAuthMFASASClientMock()
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [], activatedToken: token))
            let manager = MSALNativeAuthMFAManager(sasClient: sas, storage: storage, deviceNameProvider: { "Test Device" })
            sas.state.withValue {
                $0.activation = Result { try MSALNativeAuthSASActivationResult(xml: xml) }
                $0.notification = .success(.validation(notification))
                $0.validation = .success(MSALNativeAuthSASValidationResult(
                    username: account.username, accountName: account.name, groupKey: account.groupKey, dosPreventer: account.dosPreventer
                ))
                $0.confirmation = .success(account.phoneAppDetailId)
                $0.onActivate = { [weak manager, weak sas] in
                    guard let manager, let sas else { return XCTFail("Enrollment dependencies released") }
                    _ = try await manager.handlePushNotification(payload: sas.notificationPayload())
                }
            }

            let error = await captureMFAOperationError { try await manager.registerAuthMethod(registrationParameters: parameters) }

            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
            XCTAssertEqual(sas.state.snapshot.calls, [.activate(code, endpoint, token, "Test Device"), .validate(guid, token, endpoint)])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
            XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        }
    }

    func testRegisterAuthMethod_whenActivationRejected_shouldNotWriteRegistration() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let token = self.token
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .failure(Failure.enrollmentRejected(code: "Rejected"))
        }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: activation)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .enrollmentRejected(code: "Rejected"))
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device")
        ])
    }

    func testRegisterAuthMethod_whenConfirmationFails_shouldStartFreshOnSameManagerAndAfterRestart() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let device = try XCTUnwrap(self.device)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let enrollmentPush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .failure(Failure.transportFailure)
            $0.notification = .success(enrollmentPush)
        }
        let sut = try makeManager()
        sas.state.withValue {
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        }

        // Act
        let first = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        let retry = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        let writesBeforeRestart = storage.state.snapshot.saveAttempts.count
        let restarted = try makeManager()
        sas.state.withValue {
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.onActivate = { _ = try await restarted.handlePushNotification(payload: sas.notificationPayload()) }
        }
        let result = try await restarted.registerAuthMethod(registrationParameters: activation)

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual((retry as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(writesBeforeRestart, 0)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .confirm = $0 { return true }
            return false
        }.count, 3)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .activate = $0 { return true }
            return false
        }.count, 3)
        XCTAssertEqual(device.snapshot.calls, 3)
    }

    func testRegisterAuthMethod_whenConfirmationRejected_shouldActivateAndValidateAgainOnRetry() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let device = try XCTUnwrap(self.device)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let enrollmentPush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .failure(Failure.enrollmentRejected(code: "Rejected"))
            $0.notification = .success(enrollmentPush)
        }
        let sut = try makeManager()
        sas.state.withValue {
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        }

        // Act
        let first = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        let writesBeforeRetry = storage.state.snapshot.saveAttempts.count
        sas.state.withValue { $0.confirmation = .success(account.phoneAppDetailId) }
        let result = try await sut.registerAuthMethod(registrationParameters: activation)

        // Assert
        XCTAssertEqual((first as? MSALNativeAuthMFAError)?.reason, .enrollmentRejected(code: "Rejected"))
        XCTAssertEqual(writesBeforeRetry, 0)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(device.snapshot.calls, 2)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .activate = $0 { return true }
            return false
        }.count, 2)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .validate = $0 { return true }
            return false
        }.count, 2)
    }

    func testRegisterAuthMethod_whenConfirmedSaveFails_shouldReportFailureAndAllowFreshEnrollment() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        storage.state.withValue {
            $0.stored.accounts = []
            $0.saveError = Failure.storageFailure(status: -1)
        }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(notification)
        }
        let sut = try makeManager()
        sas.state.withValue { $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) } }

        // Act
        let error = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        let afterFailure = storage.state.snapshot
        storage.state.withValue { $0.saveError = nil }
        let freshActivation = MSALNativeAuthMFARegistrationParameters(activationCode: "fresh-activation", activationURL: endpoint.absoluteString)
        let result = try await sut.registerAuthMethod(
            registrationParameters: freshActivation
        )

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertTrue(afterFailure.stored.accounts.isEmpty)
        XCTAssertEqual(afterFailure.saveAttempts.count, 1)
        XCTAssertEqual(afterFailure.saveAttempts.first?.accounts.first?.phoneAppDetailId, account.phoneAppDetailId)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint),
            .activate("fresh-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenCancelledDuringConfirmation_shouldPersistSuccessWithoutAllowingOverlap() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            )))
        }
        let sut = try makeManager()
        let overlap = MSALNativeAuthMFAMockState<Error?>(nil)
        let writesAtConfirmation = MSALNativeAuthMFAMockState<Int?>(nil)
        sas.state.withValue {
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            $0.onConfirmActivation = {
                writesAtConfirmation.withValue { $0 = storage.state.snapshot.saveAttempts.count }
                let error = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
                overlap.withValue { $0 = error }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        // Act
        let registration = Task { try await sut.registerAuthMethod(registrationParameters: activation) }
        let result = try await registration.value

        // Assert
        XCTAssertEqual((overlap.snapshot as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(writesAtConfirmation.snapshot, 0)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.secret, account.secret)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenAddingRegistration_shouldPreserveExistingAccountAndGlobalHistory() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "fresh-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.previousToken = "previous-token" }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "fresh-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success("new-registration")
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            )))
        }
        let sut = try makeManager()
        sas.state.withValue { $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) } }

        // Act
        let orphanedPush = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let result = try await sut.registerAuthMethod(
            registrationParameters: activation
        )

        // Assert
        let saved = storage.state.snapshot.stored
        XCTAssertEqual((orphanedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(result.registrationId, "new-registration")
        XCTAssertEqual(saved.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId, "new-registration"])
        XCTAssertEqual(saved.accounts.first?.secret, account.secret)
        XCTAssertEqual(saved.activatedToken, token)
        XCTAssertEqual(saved.previousToken, "previous-token")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("fresh-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("fresh-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenCancelledDuringGrace_shouldDiscardPendingStateAndAllowFreshEnrollment() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let waiting = expectation(description: "Enrollment waiting for validation")
        let deadline = AsyncStream<Void>.makeStream()
        defer { deadline.continuation.finish() }
        let sut = try makeManager(waitForEnrollmentValidationGracePeriod: {
            waiting.fulfill()
            var iterator = deadline.stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        })
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            )))
        }

        // Act
        let registration = Task {
            await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        }
        defer { registration.cancel() }
        await fulfillment(of: [waiting], timeout: 1)
        registration.cancel()
        let error = await registration.value
        let afterCancellation = storage.state.snapshot
        let latePush = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        sas.state.withValue { $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) } }
        let result = try await sut.registerAuthMethod(registrationParameters: activation)

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(afterCancellation.saveAttempts.isEmpty)
        XCTAssertTrue(afterCancellation.stored.accounts.isEmpty)
        XCTAssertEqual((latePush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    @MainActor
    func testHandlePushNotification_whenUnrelated_shouldReturnNoSessionsWithoutNetworkOrWrites() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let sut = try makeManager()
        let marker = NSObject()
        let payload: [AnyHashable: Any] = ["unrelated": marker]

        // Act
        let sessions = try await sut.handlePushNotification(payload: payload)

        // Assert
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertTrue(payload["unrelated"] as? NSObject === marker)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testHandlePushNotification_whenChallengeValid_shouldPersistRoutingAndSuppressDuplicate() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let token = self.token
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        // Act
        let first = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let second = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        let session = try XCTUnwrap(first.first)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(session.registrationId, account.phoneAppDetailId)
        let saved = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
        XCTAssertEqual(saved.replicationScope, "test-scope")
        XCTAssertEqual(saved.routingHint, "test-route")
        XCTAssertEqual(saved.countryCode, "US")
        XCTAssertEqual(saved.dosPreventer, "updated-test-dos")
        XCTAssertEqual(sas.state.snapshot.calls, [
            .authentication(guid, token, nil, nil, endpoint)
        ])
    }

    func testHandlePushNotification_whenGuidCaseDiffers_shouldSuppressDuplicatesAndPreserveWireValues() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let lower = "abcdefab-cdef-abcd-efab-cdefabcdefab"
        let upper = lower.uppercased()
        let emptyLookup = MSALNativeAuthSASPendingAuthentication(
            guid: "", registrationId: account.phoneAppDetailId, groupKey: account.groupKey,
            endpoint: endpoint, username: account.username, counter: 7
        )

        for (requestGuid, responseGuid) in [(lower, upper), (upper, lower)] {
            let sut = try makeManager()
            let challenge = try makeChallenge(guid: responseGuid)
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(.authentication(guid: requestGuid, endpoint: endpoint))
                $0.authentications = [.success(challenge), .success(challenge)]
                $0.discoveries = [.success(emptyLookup)]
            }

            // Act
            let first = try await sut.handlePushNotification(payload: sas.notificationPayload())
            let repeated = try await sut.handlePushNotification(payload: sas.notificationPayload())
            sas.state.withValue { $0.notification = .success(.authentication(guid: responseGuid, endpoint: endpoint)) }
            let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
            let polled = try await sut.pullPendingNotifications()

            // Assert
            let session = try XCTUnwrap(first.first)
            XCTAssertEqual(session.guid, responseGuid)
            XCTAssertTrue(repeated.isEmpty)
            XCTAssertTrue(duplicate.isEmpty)
            XCTAssertTrue(session === polled.first)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)
            XCTAssertEqual(sas.state.snapshot.calls, [
                .authentication(requestGuid, token, nil, nil, endpoint),
                .discover(account.phoneAppDetailId, nil, endpoint),
                .authentication("", token, account.phoneAppDetailId, 7, endpoint)
            ])
        }
    }

    func testEnhancedPush_whenSameGuidArrivesDuringFetch_shouldReturnOnlyFirstIssuedSession() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let lower = "abcdefab-cdef-abcd-efab-cdefabcdefab"
        let upper = lower.uppercased()
        let fetched = try makeChallenge(guid: upper)
        let enhanced = try makeChallenge(guid: lower)
        let nestedSession = MSALNativeAuthMFAMockState<MSALNativeAuthMFAAuthSession?>(nil)
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: upper, endpoint: endpoint))
            $0.authentications = [.success(fetched)]
            $0.enhancedChallenge = .success(enhanced)
            $0.onAuthentication = {
                sas.state.withValue {
                    $0.onAuthentication = nil
                    $0.notification = .success(.authentication(guid: lower, endpoint: endpoint, fields: ["expiration": "4000000000"]))
                }
                let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
                nestedSession.withValue { $0 = sessions.first }
            }
        }

        // Act
        let fetchedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        sas.state.withValue { $0.notification = .success(.authentication(guid: upper, endpoint: endpoint)) }
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        let session = try XCTUnwrap(nestedSession.snapshot)
        XCTAssertEqual(session.guid, lower)
        XCTAssertTrue(fetchedSessions.isEmpty)
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .authentication(upper, token, nil, nil, endpoint),
            .enhancedAuthentication(lower, token, endpoint)
        ])
    }

    func testHandlePushNotification_whenDetailsRequestsOverlap_shouldDeliverOnceAndReturnWinnerOnPoll() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let manager = try makeManager()
        let pending = try makePendingAuthentication()
        let challenge = try makeChallenge()
        let winner = MSALNativeAuthMFAMockState<MSALNativeAuthMFAAuthSession?>(nil)
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: pending.endpoint))
            $0.authentications = [.success(challenge), .success(challenge)]
            $0.discoveries = [.success(pending)]
            $0.onAuthentication = {
                sas.state.withValue { $0.onAuthentication = nil }
                let sessions = try await manager.handlePushNotification(payload: sas.notificationPayload())
                XCTAssertEqual(sessions.count, 1)
                winner.withValue { $0 = sessions.first }
            }
        }

        let late = try await manager.handlePushNotification(payload: sas.notificationPayload())
        let polled = try await manager.pullPendingNotifications()

        XCTAssertTrue(late.isEmpty)
        let issued = try XCTUnwrap(winner.snapshot)
        XCTAssertTrue(polled.first === issued)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .authentication(guid, token, nil, nil, pending.endpoint),
            .authentication(guid, token, nil, nil, pending.endpoint),
            .discover(pending.registrationId, nil, pending.endpoint)
        ])
    }

    func testHandlePushNotification_whenIdentityOrPolicyInvalid_shouldNotPersistOrExposeSession() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let cases: [(MSALNativeAuthSASAuthenticationResult, Failure)] = [
            (try makeChallenge(tenantId: "different-tenant"), .unknownAccount),
            (try makeChallenge(policySupported: false), .unsupportedPolicy),
            (try makeChallenge(guid: "different-guid"), .invalidResponse)
        ]
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = cases.map { .success($0.0) }
        }
        let sut = try makeManager()

        // Act
        var errors: [Error?] = []
        for _ in cases {
            errors.append(await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) })
        }

        // Assert
        XCTAssertEqual(errors.compactMap { ($0 as? MSALNativeAuthMFAError)?.reason }, cases.map { $0.1 })
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.replicationScope, "")
    }

    func testPullPendingNotifications_whenFirstDiscoverySucceeds_shouldNotCheckLaterAccounts() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let token = self.token
        let pending = MSALNativeAuthSASPendingAuthentication(
            guid: guid, registrationId: account.phoneAppDetailId, groupKey: account.groupKey,
            endpoint: endpoint, username: account.username.uppercased(), counter: 7
        )
        let challenge = try makeChallenge()
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue {
            $0.stored.accounts.append(second)
            $0.stored.previousToken = "previous-token"
        }
        sas.state.withValue {
            $0.discoveries = [.success(pending), .success(pending)]
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        // Act
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sessions.map(\.guid), [guid])
        XCTAssertEqual(sas.state.snapshot.calls, [
            .discover(account.phoneAppDetailId, "previous-token", endpoint),
            .authentication(guid, token, account.phoneAppDetailId, 7, endpoint)
        ])
        XCTAssertEqual(sas.state.snapshot.discoveries.count, 1)
    }

    func testPullPendingNotifications_whenLaterAccountFails_shouldReturnFirstWithoutCheckingLaterAccount() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let pending = MSALNativeAuthSASPendingAuthentication(
            guid: guid, registrationId: account.phoneAppDetailId, groupKey: account.groupKey,
            endpoint: endpoint, username: account.username.uppercased(), counter: 7
        )
        let challenge = try makeChallenge()
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        sas.state.withValue {
            $0.discoveries = [.success(pending), .failure(Failure.transportFailure)]
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        // Act
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sessions.map(\.guid), [guid])
        XCTAssertEqual(sas.state.snapshot.discoveries.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .discover(account.phoneAppDetailId, nil, endpoint),
            .authentication(guid, token, account.phoneAppDetailId, 7, endpoint)
        ])
    }

    func testPullPendingNotifications_whenQueriesEquivalent_shouldGroupOnlyAtSameEndpoint() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        var third = account
        third.phoneAppDetailId = "registration-three"
        third.endpoint = try XCTUnwrap(URL(string: "https://other.microsoft.com/pad"))
        for shared in [true, false] {
            second.dosPreventer = shared ? account.dosPreventer : "different-proof"
            storage.state.withValue { $0.stored.accounts = [account, second, third] }
            sas.state.withValue {
                $0.calls = []
                $0.discoveries = [.success(nil), .success(nil), .success(nil)]
            }
            let sut = try makeManager()

            // Act
            let sessions = try await sut.pullPendingNotifications()

            // Assert
            XCTAssertTrue(sessions.isEmpty)
            let discoveries = sas.state.snapshot.calls.filter { if case .discover = $0 { return true }; return false }
            var expected: [MSALNativeAuthMFASASClientMock.Call] = [.discover(account.phoneAppDetailId, nil, account.endpoint)]
            if !shared { expected.append(.discover(second.phoneAppDetailId, nil, second.endpoint)) }
            expected.append(.discover(third.phoneAppDetailId, nil, third.endpoint))
            XCTAssertEqual(discoveries, expected)
        }
    }

    func testPullPendingNotifications_whenRecognizedDetailsUnavailable_shouldFinishEmptyWithoutCheckingNextAccount() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let pending = try makePendingAuthentication()
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let unsupported = try makeChallenge(policySupported: false)
        let outcomes: [(Result<MSALNativeAuthSASAuthenticationResult, Error>, Failure)] = [
            (.failure(Failure.expiredAuthenticationChallenge), .expiredAuthenticationChallenge),
            (.success(unsupported), .unsupportedPolicy)
        ]
        for (outcome, expectedReason) in outcomes {
            sas.state.withValue {
                $0.calls = []
                $0.discoveries = [.success(pending), .failure(Failure.transportFailure)]
                $0.authentications = [outcome, outcome]
                $0.notification = .success(.authentication(guid: pending.guid, endpoint: pending.endpoint))
            }
            let sut = try makeManager()

            // Act
            let sessions = try await sut.pullPendingNotifications()

            // Assert
            XCTAssertTrue(sessions.isEmpty)
            XCTAssertEqual(sas.state.snapshot.discoveries.count, 1)
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)

            // Act
            let pushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            // Assert
            let failure = try XCTUnwrap(pushError as? MSALNativeAuthMFAError)
            XCTAssertEqual(failure.reason, expectedReason)
            XCTAssertEqual(failure.isInvalidChallenge, expectedReason == .expiredAuthenticationChallenge)
        }
    }

    func testPullPendingNotifications_whenOtherDetailsFail_shouldPropagateWithoutCheckingNextAccount() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let pending = try makePendingAuthentication()
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let failures: [Error] = [
            Failure.transportFailure, Failure.invalidResponse, Failure.unknownAccount, Failure.untrustedEndpoint,
            Failure.serviceFailure(operation: "PhoneAppAuthentication", code: "2"), CancellationError()
        ]
        for failure in failures {
            sas.state.withValue {
                $0.discoveries = [.success(pending), .success(nil)]
                $0.authentications = [.failure(failure)]
            }
            let sut = try makeManager()

            // Act
            let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }

            // Assert
            if failure is CancellationError {
                XCTAssertTrue(error is CancellationError)
            } else {
                XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, failure as? Failure)
            }
            XCTAssertEqual(sas.state.snapshot.discoveries.count, 1)
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        }
    }

    func testPullPendingNotifications_whenNoWork_thenPositiveDiscovery_shouldFetchKnownRegistration() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let pending = try makePendingAuthentication()
        let challenge = try makeChallenge()
        var second = account
        second.phoneAppDetailId = "registration-two"
        second.dosPreventer = "different-proof"
        storage.state.withValue { $0.stored.accounts.append(second) }
        sas.state.withValue {
            $0.discoveries = [.success(nil), .success(pending)]
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        // Act
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sessions.map(\.registrationId), [account.phoneAppDetailId])
        XCTAssertTrue(sas.state.snapshot.discoveries.isEmpty)
    }

    private func makePendingAuthentication() throws -> MSALNativeAuthSASPendingAuthentication {
        let account = try XCTUnwrap(self.account)
        return MSALNativeAuthSASPendingAuthentication(
            guid: guid, registrationId: account.phoneAppDetailId, groupKey: account.groupKey,
            endpoint: account.endpoint, username: account.username, counter: 7
        )
    }

    func testTokenValidation_whenCallbackFails_shouldRetainSanitizedCauseForInitiator() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let failures: [(Error, Failure)] = [
            (CancellationError(), .validationInterrupted),
            (NSError(domain: "private-domain", code: 4, userInfo: [NSLocalizedDescriptionKey: "private-value"]), .internalFailure),
            (Failure.storageFailure(status: -50), .storageFailure(status: -50))
        ]
        for (callbackFailure, expected) in failures {
            let sut = try makeManager()
            let callbackError = MSALNativeAuthMFAMockState<Error?>(nil)
            sas.state.withValue {
                $0.startTokenChange = .success(())
                $0.completeTokenChange = .failure(callbackFailure)
                $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                    guid: guid, endpoint: account.endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
                )))
                $0.onStartTokenChange = { _ in
                    let failure = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                    callbackError.withValue { $0 = failure }
                }
            }

            // Act
            let failure = await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)
            }

            // Assert
            let mapped = try XCTUnwrap(failure as? MSALNativeAuthMFAError)
            XCTAssertEqual(mapped.reason, expected)
            XCTAssertTrue(mapped.isGeneralError)
            XCTAssertFalse(mapped.errorDescription?.contains("private-value") == true)
            if callbackFailure is CancellationError {
                XCTAssertTrue(callbackError.snapshot is CancellationError)
            } else if let callback = callbackError.snapshot as? MSALNativeAuthMFAError {
                XCTAssertNotEqual(callback.correlationId, mapped.correlationId)
            }
        }
    }

    func testChallenge_whenResponseWinsCancellation_shouldReconcileMetadataAndIssueSession() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: account.endpoint))
            $0.authentications = [.success(challenge)]
            $0.onAuthentication = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let sut = try makeManager()

        // Act
        let operation = Task { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let sessions = try await operation.value

        // Assert
        XCTAssertEqual(sessions.first?.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.replicationScope, "test-scope")
    }

    func testDecision_whenResponseWinsCancellation_shouldCompleteWithoutResubmission() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let session = try await issueSession(sut, guid: guid)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let operation = Task { try await sut.respond(authSession: session, action: .deny) }
        let decision = try await operation.value
        XCTAssertEqual(decision, .denied)
        let error = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .completedSession)
    }

    func testPullPendingNotifications_whenSavingMetadataFails_shouldKeepSessionAndInMemoryMetadata() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let pending = try makePendingAuthentication()
        let challenge = try makeChallenge()
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -50) }
        sas.state.withValue {
            $0.discoveries = [.success(pending)]
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        // Act
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.replicationScope, "")

        // Arrange
        sas.state.withValue { $0.discoveries = [.success(nil)] }

        // Act
        _ = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts.last?.replicationScope, "test-scope")
    }

    func testChallengeMetadata_whenBlankAndUnchanged_shouldPreserveAccountWithoutSaving() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var challenge = MSALNativeAuthSASAuthenticationResult(
            guid: guid, registrationId: account.phoneAppDetailId, tenantId: account.tenantId,
            objectId: account.objectId, replicationScope: "", routingHint: "", countryCode: "",
            dosPreventer: "", requiresNumberMatching: false, policySupported: true, serverContext: nil
        )
        challenge.accountName = ""
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: account.endpoint))
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        // Act
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertEqual(sessions.first?.accountName, account.name)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testRespond_whenApproved_shouldRejectConcurrentAndCompletedDecisionsWithoutSavingHistory() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let serverContext = self.serverContext
        let challenge = try makeChallenge()
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        let savesBeforeDecision = storage.state.snapshot.saveAttempts.count
        let concurrentError = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                sas.state.withValue { $0.onDecision = nil }
                let error = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
                concurrentError.withValue { $0 = error }
            }
        }

        // Act
        let decision = try await sut.respond(authSession: session, action: .approve(number: nil))
        let retry = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }

        // Assert
        XCTAssertEqual(decision, .approved)
        XCTAssertEqual((concurrentError.snapshot as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertTrue((retry as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertEqual(sas.state.snapshot.calls.last, .decision(guid, true, serverContext))
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeDecision)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .decision = $0 { return true }
            return false
        }.count, 1)
    }

    func testRespond_whenMatchingNumberMalformed_shouldAllowCorrectionWithoutSubmittingInvalidInput() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let token = self.token
        let serverContext = self.serverContext
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        sas.state.withValue { $0.pin = .success(.approved) }
        let invalid: [String?] = [nil, "", "1a", "12345678901", "\u{FF11}\u{FF12}"]

        // Act
        var errors: [Error?] = []
        for number in invalid {
            errors.append(await captureMFAOperationError {
                try await sut.respond(authSession: session, action: .approve(number: number))
            })
        }
        let decision = try await sut.respond(authSession: session, action: .approve(number: "42"))

        // Assert
        XCTAssertEqual(errors.count, invalid.count)
        XCTAssertTrue(errors.allSatisfy { ($0 as? MSALNativeAuthMFAError)?.isInvalidCode == true })
        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .authentication(guid, token, nil, nil, endpoint),
            .pin(guid, "42", serverContext)
        ])
    }

    func testRespond_whenNumberRejected_shouldReturnDeniedAndCompleteWithoutAdditionalRequest() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
            $0.pin = .success(.denied)
        }
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(sessions.first)
        let savesBeforeDecision = storage.state.snapshot.saveAttempts.count

        // Act
        let decision = try await sut.respond(authSession: session, action: .approve(number: "42"))
        let retry = await captureMFAOperationError {
            try await sut.respond(authSession: session, action: .approve(number: "43"))
        }
        let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

        // Assert
        XCTAssertEqual(decision, .denied)
        XCTAssertEqual((retry as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual((duplicate as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeDecision)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .pin = $0 { return true }
            return false
        }, [.pin(guid, "42", serverContext)])
        XCTAssertFalse(sas.state.snapshot.calls.contains {
            if case .decision = $0 { return true }
            return false
        })
    }

    func testRespond_whenNumberValidationFails_shouldThrowWithoutDenialFallback() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let failures: [(Error, Failure?)] = [
            (Failure.completedSession, .completedSession),
            (Failure.transportFailure, .transportFailure),
            (Failure.serviceFailure(operation: "PhoneAppPinValidation", code: "8"),
             .serviceFailure(operation: "PhoneAppPinValidation", code: "8")),
            (Failure.invalidResponse, .invalidResponse),
            (CancellationError(), nil)
        ]

        for (failure, expected) in failures {
            let sut = try makeManager()
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(challenge)]
                $0.pin = .failure(failure)
            }
            let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
            let session = try XCTUnwrap(sessions.first)

            // Act
            let error = await captureMFAOperationError {
                try await sut.respond(authSession: session, action: .approve(number: "42"))
            }

            // Assert
            if let expected {
                XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, expected)
                XCTAssertFalse((error as? MSALNativeAuthMFAError)?.isInvalidCode == true)
            } else {
                XCTAssertTrue(error is CancellationError)
            }
            XCTAssertEqual(sas.state.snapshot.calls.filter {
                if case .pin = $0 { return true }
                return false
            }.count, 1)
            XCTAssertFalse(sas.state.snapshot.calls.contains {
                if case .decision = $0 { return true }
                return false
            })

            // Arrange
            sas.state.withValue { $0.pin = .success(.approved) }
            if expected == .completedSession {
                // Act
                let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                let retry = await captureMFAOperationError {
                    try await sut.respond(authSession: session, action: .approve(number: "43"))
                }

                // Assert
                XCTAssertTrue((duplicate as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
                XCTAssertTrue((retry as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
                XCTAssertEqual(sas.state.snapshot.calls.filter {
                    if case .pin = $0 { return true }
                    return false
                }.count, 1)
            } else {
                // Act
                let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
                let retry = try await sut.respond(authSession: session, action: .approve(number: "43"))

                // Assert
                XCTAssertTrue(duplicate.isEmpty)
                XCTAssertEqual(retry, .approved)
            }
        }
    }

    func testRespond_whenRegistrationReplacedDuringAcknowledgment_shouldPreserveReservationAndReplacement() async throws {
        try await assertDecisionPreservesReplacement(serviceReportsCompletion: false)
    }

    func testRespond_whenDecisionSettlesBeforeReplacement_shouldClearOnlyReplacedRegistrationHistory() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        var unrelatedAccount = account
        unrelatedAccount.phoneAppDetailId = "unrelated-registration"
        let unrelatedGUID = "00000000-0000-0000-0000-000000000099"
        let originalGUID = "abcdefab-cdef-abcd-efab-cdefabcdefab"
        let reissuedGUID = originalGUID.uppercased()
        let unrelatedChallenge = MSALNativeAuthSASAuthenticationResult(
            guid: unrelatedGUID, registrationId: unrelatedAccount.phoneAppDetailId, tenantId: unrelatedAccount.tenantId,
            objectId: unrelatedAccount.objectId, replicationScope: "", routingHint: "", countryCode: "",
            dosPreventer: "", requiresNumberMatching: false, policySupported: true, serverContext: serverContext
        )
        for requiresNumberMatching in [false, true] {
            for serviceReportsCompletion in [false, true] {
                storage.state.withValue { $0.stored.accounts = [account, unrelatedAccount] }
                let sut = try makeManager()
                sas.state.withValue {
                    $0.calls = []
                    $0.notification = .success(.authentication(guid: unrelatedGUID, endpoint: endpoint))
                    $0.authentications = [.success(unrelatedChallenge)]
                    $0.decision = .success(())
                }
                let unrelatedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
                let unrelated = try XCTUnwrap(unrelatedSessions.first)
                _ = try await sut.respond(authSession: unrelated, action: .deny)

                let originalChallenge = try makeChallenge(guid: originalGUID, requiresNumberMatching: requiresNumberMatching)
                sas.state.withValue {
                    $0.notification = .success(.authentication(guid: originalGUID, endpoint: endpoint))
                    $0.authentications = [.success(originalChallenge)]
                    $0.decision = serviceReportsCompletion ? .failure(Failure.completedSession) : .success(())
                    $0.pin = serviceReportsCompletion ? .failure(Failure.completedSession) : .success(.denied)
                }
                let originalSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
                let original = try XCTUnwrap(originalSessions.first)
                let action = MSALNativeAuthMFAAction.approve(number: requiresNumberMatching ? "42" : nil)

                if serviceReportsCompletion {
                    // Act
                    let error = await captureMFAOperationError { try await sut.respond(authSession: original, action: action) }

                    // Assert
                    XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
                } else {
                    // Act
                    let decision = try await sut.respond(authSession: original, action: action)

                    // Assert
                    XCTAssertEqual(decision, requiresNumberMatching ? .denied : .approved)
                }

                // Arrange
                sas.state.withValue { $0.notification = .success(.authentication(guid: reissuedGUID, endpoint: endpoint)) }

                // Act
                let completed = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

                // Assert
                XCTAssertEqual((completed as? MSALNativeAuthMFAError)?.reason, .completedSession)

                // Arrange
                let replacementParameters = try configureReplacementEnrollment(sut, account: account)

                // Act
                _ = try await sut.registerAuthMethod(
                    registrationParameters: replacementParameters
                )
                let reissuedChallenge = try makeChallenge(guid: reissuedGUID, requiresNumberMatching: requiresNumberMatching)
                sas.state.withValue {
                    $0.notification = .success(.authentication(guid: reissuedGUID, endpoint: endpoint))
                    $0.authentications = [.success(reissuedChallenge)]
                    $0.decision = .success(())
                }
                let replacements = try await sut.handlePushNotification(payload: sas.notificationPayload())
                let replacement = try XCTUnwrap(replacements.first)
                let stale = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
                let decision = try await sut.respond(authSession: replacement, action: .deny)

                sas.state.withValue { $0.notification = .success(.authentication(guid: unrelatedGUID, endpoint: endpoint)) }
                let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                let repeated = await captureMFAOperationError { try await sut.respond(authSession: unrelated, action: .deny) }

                // Assert
                XCTAssertFalse(replacement === original)
                XCTAssertEqual(replacement.guid, reissuedGUID)
                XCTAssertEqual((stale as? MSALNativeAuthMFAError)?.reason, .invalidSession)
                XCTAssertEqual(decision, .denied)
                XCTAssertEqual((duplicate as? MSALNativeAuthMFAError)?.reason, .completedSession)
                XCTAssertEqual((repeated as? MSALNativeAuthMFAError)?.reason, .completedSession)
                XCTAssertEqual(sas.state.snapshot.calls.filter {
                    if case .authentication = $0 { return true }
                    return false
                }.count, 3)
            }
        }
    }

    func testRespond_whenRegistrationReplacedDuringTerminalFailure_shouldPreserveReservationAndReplacement() async throws {
        try await assertDecisionPreservesReplacement(serviceReportsCompletion: true)
    }

    func testRespond_whenRegistrationReissuesMixedCaseGUID_shouldPreserveReservationAndWireSpelling() async throws {
        try await assertDecisionPreservesReplacement(serviceReportsCompletion: false, mixedCaseGUID: true)
        try await assertDecisionPreservesReplacement(serviceReportsCompletion: true, mixedCaseGUID: true)
    }

    private func assertDecisionPreservesReplacement(serviceReportsCompletion: Bool, mixedCaseGUID: Bool = false) async throws {
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = mixedCaseGUID ? "abcdefab-cdef-abcd-efab-cdefabcdefab" : self.guid
        let reissuedGUID = mixedCaseGUID ? guid.uppercased() : guid
        for requiresNumberMatching in [false, true] {
            let sut = try makeManager()
            let challenge = try makeChallenge(guid: guid, requiresNumberMatching: requiresNumberMatching)
            let reissuedChallenge = try makeChallenge(guid: reissuedGUID, requiresNumberMatching: requiresNumberMatching)
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(challenge)]
            }
            let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
            let original = try XCTUnwrap(sessions.first)
            let replacementParameters = try configureReplacementEnrollment(sut, account: account)
            let replacement = MSALNativeAuthMFAMockState<MSALNativeAuthMFAAuthSession?>(nil)
            let concurrentError = MSALNativeAuthMFAMockState<Error?>(nil)
            sas.state.withValue {
                $0.decision = serviceReportsCompletion ? .failure(Failure.completedSession) : .success(())
                $0.pin = serviceReportsCompletion ? .failure(Failure.completedSession) : .success(.denied)
                $0.onDecision = {
                    sas.state.withValue { $0.onDecision = nil }
                    _ = try await sut.registerAuthMethod(
                        registrationParameters: replacementParameters
                    )
                    sas.state.withValue {
                        $0.notification = .success(.authentication(guid: reissuedGUID, endpoint: endpoint))
                        $0.authentications = [.success(reissuedChallenge)]
                        $0.decision = .success(())
                        $0.pin = .success(.approved)
                    }
                    let reissued = try await sut.handlePushNotification(payload: sas.notificationPayload())
                    let session = try XCTUnwrap(reissued.first)
                    replacement.withValue { $0 = session }
                    let error = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
                    concurrentError.withValue { $0 = error }
                }
            }

            let action = MSALNativeAuthMFAAction.approve(number: requiresNumberMatching ? "42" : nil)
            if serviceReportsCompletion {
                let error = await captureMFAOperationError { try await sut.respond(authSession: original, action: action) }
                XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            } else {
                let decision = try await sut.respond(authSession: original, action: action)
                XCTAssertEqual(decision, requiresNumberMatching ? .denied : .approved)
            }
            let reissued = try XCTUnwrap(replacement.snapshot)
            XCTAssertFalse(reissued === original)
            XCTAssertEqual(original.guid, guid)
            XCTAssertEqual(reissued.guid, reissuedGUID)
            XCTAssertEqual((concurrentError.snapshot as? MSALNativeAuthMFAError)?.reason, .completedSession)
            XCTAssertEqual(sas.state.snapshot.calls.filter {
                switch $0 {
                case .decision, .pin: return true
                default: return false
                }
            }.count, 1)
            let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
            XCTAssertTrue(duplicate.isEmpty)
            let stale = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
            XCTAssertEqual((stale as? MSALNativeAuthMFAError)?.reason, .invalidSession)
            let decision = try await sut.respond(authSession: reissued, action: .deny)
            XCTAssertEqual(decision, .denied)
            XCTAssertEqual(sas.state.snapshot.calls.filter {
                switch $0 {
                case .decision, .pin: return true
                default: return false
                }
            }, [
                requiresNumberMatching ? .pin(guid, "42", serverContext) : .decision(guid, true, serverContext),
                .decision(reissuedGUID, false, serverContext)
            ])
            let completed = await captureMFAOperationError { try await sut.respond(authSession: reissued, action: .deny) }
            XCTAssertTrue((completed as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            let staleAfterCompletion = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
            XCTAssertEqual((staleAfterCompletion as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        }
    }

    func testRespond_whenMixedCaseDeliveryRepeats_shouldShareContextReservationAndCompletion() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let lower = "abcdefab-cdef-abcd-efab-cdefabcdefab"
        let upper = lower.uppercased()
        let sut = try makeManager()
        let original = try await issueSession(sut, guid: lower)
        sas.state.withValue { $0.notification = .success(.authentication(guid: upper, endpoint: endpoint)) }
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let blockedPush = MSALNativeAuthMFAMockState<Error?>(nil)
        let blockedDecision = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                sas.state.withValue { $0.onDecision = nil }
                let pushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                let decisionError = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
                blockedPush.withValue { $0 = pushError }
                blockedDecision.withValue { $0 = decisionError }
            }
        }

        // Act
        let decision = try await sut.respond(authSession: original, action: .deny)

        // Assert
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertEqual(decision, .denied)
        XCTAssertTrue((blockedPush.snapshot as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertTrue((blockedDecision.snapshot as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        for spelling in [lower, upper] {
            // Arrange
            sas.state.withValue { $0.notification = .success(.authentication(guid: spelling, endpoint: endpoint)) }

            // Act
            let completed = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            // Assert
            XCTAssertTrue((completed as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        }
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .decision = $0 { return true }
            return false
        }, [.decision(lower, false, serverContext)])
        XCTAssertEqual(original.guid, lower)
    }

    func testRespond_whenExpiredContextPruned_shouldRecognizeOnlyOriginalWithoutRetainingIt() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        var challenge = try makeChallenge()
        challenge.expiresAt = Date(timeIntervalSince1970: 100)
        for cleanupViaPolling in [false, true] {
            let clock = MSALNativeAuthMFAMockState(Date(timeIntervalSince1970: 99))
            let sut = try makeManager(now: { clock.snapshot })
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(challenge)]
            }
            var original = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
            weak var retainedOriginal = original
            let reconstructed = MSALNativeAuthMFAAuthSession(
                guid: guid, registrationId: try XCTUnwrap(original).registrationId,
                accountName: try XCTUnwrap(original).accountName, username: try XCTUnwrap(original).username,
                requiresNumberMatching: false
            )
            clock.withValue { $0 = Date(timeIntervalSince1970: 100) }
            sas.state.withValue {
                $0.notification = .success(nil)
                $0.discoveries = [.success(nil)]
            }
            let savesBeforeCleanup = storage.state.snapshot.saveAttempts.count

            // Act
            if cleanupViaPolling {
                _ = try await sut.pullPendingNotifications()
            } else {
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
            let callsBeforeResponse = sas.state.snapshot.calls
            let expired = await captureMFAOperationError { [original] in
                try await sut.respond(authSession: XCTUnwrap(original), action: .deny)
            }
            let foreign = await captureMFAOperationError {
                try await sut.respond(authSession: reconstructed, action: .deny)
            }

            // Assert
            XCTAssertTrue((expired as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            XCTAssertEqual((foreign as? MSALNativeAuthMFAError)?.reason, .invalidSession)
            XCTAssertEqual(sas.state.snapshot.calls, callsBeforeResponse)
            XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeCleanup)
            original = nil
            XCTAssertNil(retainedOriginal)
        }
    }

    func testRespond_whenFirstOperationAfterExpiry_shouldReleaseContextWithoutDiscovery() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        for action in [MSALNativeAuthMFAAction.approve(number: "42"), .deny] {
            let clock = MSALNativeAuthMFAMockState(Date(timeIntervalSince1970: 99))
            var challenge = try makeChallenge(requiresNumberMatching: true)
            challenge.expiresAt = Date(timeIntervalSince1970: 100)
            let sut = try makeManager(now: { clock.snapshot })
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(challenge)]
            }
            var original = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
            weak var retainedOriginal = original
            let callsBeforeExpiry = sas.state.snapshot.calls
            let savesBeforeExpiry = storage.state.snapshot.saveAttempts.count
            clock.withValue { $0 = Date(timeIntervalSince1970: 100) }

            for _ in 0..<2 {
                // Act
                let expired = await captureMFAOperationError { [original] in
                    try await sut.respond(authSession: XCTUnwrap(original), action: action)
                }

                // Assert
                XCTAssertTrue((expired as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            }

            // Assert
            XCTAssertEqual(sas.state.snapshot.calls, callsBeforeExpiry)
            XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeExpiry)
            original = nil
            XCTAssertNil(retainedOriginal)
        }
    }

    func testRespond_whenExpiryCleanupRunsDuringSubmission_shouldRetainTerminalReconciliation() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        var challenge = try makeChallenge()
        challenge.expiresAt = Date(timeIntervalSince1970: 100)
        var refreshed = challenge
        refreshed.expiresAt = Date(timeIntervalSince1970: 200)
        for serviceReportsCompletion in [false, true] {
            let clock = MSALNativeAuthMFAMockState(Date(timeIntervalSince1970: 50))
            let sut = try makeManager(now: { clock.snapshot })
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(challenge)]
            }
            let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
            let original = try XCTUnwrap(sessions.first)
            sas.state.withValue {
                $0.decision = serviceReportsCompletion ? .failure(Failure.completedSession) : .success(())
                $0.onDecision = {
                    sas.state.withValue {
                        $0.onDecision = nil
                        $0.notification = .success(nil)
                        $0.discoveries = [.success(nil)]
                    }
                    clock.withValue { $0 = Date(timeIntervalSince1970: 100) }
                    _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
                    _ = try await sut.pullPendingNotifications()
                }
            }

            if serviceReportsCompletion {
                // Act
                let error = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }

                // Assert
                XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            } else {
                // Act
                let decision = try await sut.respond(authSession: original, action: .deny)

                // Assert
                XCTAssertEqual(decision, .denied)
            }

            // Arrange
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(refreshed)]
            }

            // Act
            let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            // Assert
            XCTAssertTrue((duplicate as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            XCTAssertEqual(sas.state.snapshot.authentications.count, 1)
        }
    }

    func testRespond_whenDenyingNumberMatchingChallenge_shouldSendDenialWithoutPinValidation() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let serverContext = self.serverContext
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        sas.state.withValue { $0.decision = .success(()) }

        // Act
        let decision = try await sut.respond(authSession: session, action: .deny)

        // Assert
        XCTAssertEqual(decision, .denied)
        XCTAssertEqual(sas.state.snapshot.calls.last, .decision(guid, false, serverContext))
        XCTAssertFalse(sas.state.snapshot.calls.contains {
            if case .pin = $0 { return true }
            return false
        })
    }

    func testRespond_whenSessionReconstructed_shouldRejectItWithoutSending() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let original = try XCTUnwrap(issuedSessions.first)
        let reconstructed = MSALNativeAuthMFAAuthSession(
            guid: original.guid, registrationId: original.registrationId,
            accountName: original.accountName, username: original.username, requiresNumberMatching: original.requiresNumberMatching
        )
        let callCount = sas.state.snapshot.calls.count

        // Act
        let error = await captureMFAOperationError { try await sut.respond(authSession: reconstructed, action: .deny) }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(sas.state.snapshot.calls.count, callCount)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)

        // Arrange
        sas.state.withValue { $0.decision = .success(()) }

        // Act
        let result = try await sut.respond(authSession: original, action: .deny)
        let callsAfterCompletion = sas.state.snapshot.calls.count
        let completed = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
        let reconstructedAfterCompletion = await captureMFAOperationError {
            try await sut.respond(authSession: reconstructed, action: .deny)
        }

        // Assert
        XCTAssertEqual(result, .denied)
        XCTAssertTrue((completed as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertEqual((reconstructedAfterCompletion as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(sas.state.snapshot.calls.count, callsAfterCompletion)
    }

    func testRespond_whenCompletedOriginalReleased_shouldKeepDiscoverySuppressionWithoutRetainingObject() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        for requiresNumberMatching in [false, true] {
            let endpoint = try XCTUnwrap(self.endpoint)
            let challenge = try makeChallenge(requiresNumberMatching: requiresNumberMatching)
            let sut = try makeManager()
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(challenge)]
                $0.decision = .success(())
                $0.pin = .success(.denied)
            }
            var original = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
            weak var retainedOriginal = original

            // Act
            let decision = try await sut.respond(
                authSession: XCTUnwrap(original), action: requiresNumberMatching ? .approve(number: "42") : .deny
            )

            // Assert
            XCTAssertEqual(decision, .denied)
            original = nil
            XCTAssertNil(retainedOriginal)
            let callsBeforeDuplicate = sas.state.snapshot.calls.count

            // Act
            let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            // Assert
            XCTAssertTrue((duplicate as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            XCTAssertEqual(sas.state.snapshot.calls.count, callsBeforeDuplicate)
        }
    }

    func testRespond_whenTransportFails_shouldAllowExplicitRetryAndForgetCompletionAfterRestart() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        let savesBeforeDecision = storage.state.snapshot.saveAttempts.count
        sas.state.withValue { $0.decision = .failure(Failure.transportFailure) }

        // Act
        let submission = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        let callsAfterFailure = sas.state.snapshot.calls.count
        sas.state.withValue { $0.decision = .success(()) }
        let retry = try await sut.respond(authSession: session, action: .deny)
        let savesAfterRetry = storage.state.snapshot.saveAttempts.count
        sas.state.withValue { $0.authentications = [.success(challenge)] }
        let restarted = try makeManager()
        let refetched = try await restarted.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertEqual((submission as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(callsAfterFailure, 2)
        XCTAssertEqual(retry, .denied)
        XCTAssertEqual(savesAfterRetry, savesBeforeDecision)
        XCTAssertEqual(refetched.first?.guid, guid)
        XCTAssertFalse(refetched.first === session)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .authentication = $0 { return true }
            return false
        }.count, 2)
    }

    func testRespond_whenStorageCannotSave_shouldSendWithoutWritingDecisionHistory() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let serverContext = self.serverContext
        let challenge = try makeChallenge()
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        let savesBeforeDecision = storage.state.snapshot.saveAttempts.count
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }
        sas.state.withValue { $0.decision = .success(()) }

        // Act
        let decision = try await sut.respond(authSession: session, action: .deny)

        // Assert
        XCTAssertEqual(decision, .denied)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeDecision)
        XCTAssertEqual(sas.state.snapshot.calls.last, .decision(guid, false, serverContext))
    }

    func testDecisionCache_whenSixthSessionArrives_shouldEvictOldestWithoutRefreshingCompletedDuplicates() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let first = try await issueSession(sut, guid: guid)
        sas.state.withValue { $0.decision = .success(()) }
        _ = try await sut.respond(authSession: first, action: .deny)
        for index in 2...5 {
            _ = try await issueSession(sut, guid: String(format: "00000000-0000-0000-0000-%012d", index))
        }
        let duplicate = await captureMFAOperationError { try await self.issueSession(sut, guid: self.guid) }
        XCTAssertEqual((duplicate as? MSALNativeAuthMFAError)?.reason, .completedSession)

        _ = try await issueSession(sut, guid: "00000000-0000-0000-0000-000000000006")
        let refetched = try await issueSession(sut, guid: guid)

        XCTAssertEqual(refetched.guid, first.guid)
        XCTAssertFalse(refetched === first)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .authentication = $0 { return true }
            return false
        }.count, 7)
    }

    func testDecisionCache_whenIncompleteSessionIsRedelivered_shouldRefreshItsEvictionOrder() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let first = try await issueSession(sut, guid: guid)
        for index in 2...5 {
            _ = try await issueSession(sut, guid: String(format: "00000000-0000-0000-0000-%012d", index))
        }
        let endpoint = try XCTUnwrap(self.endpoint)
        sas.state.withValue { $0.notification = .success(.authentication(guid: guid, endpoint: endpoint)) }
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
        XCTAssertTrue(duplicate.isEmpty)
        sas.state.withValue { $0.decision = .success(()) }
        _ = try await sut.respond(authSession: first, action: .deny)
        _ = try await issueSession(sut, guid: "00000000-0000-0000-0000-000000000006")

        let completed = await captureMFAOperationError { try await self.issueSession(sut, guid: self.guid) }

        XCTAssertEqual((completed as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .authentication = $0 { return true }
            return false
        }.count, 6)
    }

    func testDecisionCache_whenInFlightEntryEvicted_shouldKeepSubmissionGuardAndNotReinsertCompletion() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let sut = try makeManager()
        let first = try await issueSession(sut, guid: guid)
        let additional = try (2...6).map { index in
            try makeChallenge(guid: String(format: "00000000-0000-0000-0000-%012d", index))
        }
        let concurrentError = MSALNativeAuthMFAMockState<Error?>(nil)
        let fetchError = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                sas.state.withValue { $0.onDecision = nil }
                for challenge in additional {
                    sas.state.withValue {
                        $0.notification = .success(.authentication(guid: challenge.guid, endpoint: endpoint))
                        $0.authentications = [.success(challenge)]
                    }
                    _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
                }
                let decision = await captureMFAOperationError { try await sut.respond(authSession: first, action: .deny) }
                concurrentError.withValue { $0 = decision }
                sas.state.withValue { $0.notification = .success(.authentication(guid: guid, endpoint: endpoint)) }
                let fetch = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                fetchError.withValue { $0 = fetch }
            }
        }

        // Act
        _ = try await sut.respond(authSession: first, action: .approve(number: nil))
        let refetched = try await issueSession(sut, guid: guid)

        // Assert
        XCTAssertEqual((concurrentError.snapshot as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual((fetchError.snapshot as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertFalse(refetched === first)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .decision = $0 { return true }
            return false
        }.count, 1)
    }

    func testRespond_whenSubmissionCancelled_shouldReleaseGuardWithoutCompletingSession() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let session = try await issueSession(sut, guid: guid)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                withUnsafeCurrentTask { $0?.cancel() }
                throw CancellationError()
            }
        }
        let operation = Task {
            await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        }
        let error = await operation.value
        sas.state.withValue { $0.onDecision = nil }

        let retry = try await sut.respond(authSession: session, action: .deny)

        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(retry, .denied)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .decision = $0 { return true }
            return false
        }.count, 2)
    }

    func testDeleteAuthMethod_when204AcceptedBeforeCancellation_shouldRemoveLocalState() async throws {
        try await verifyAcceptedGraphDeletion(statusCode: 204)
    }

    func testDeleteAuthMethod_when404AcceptedBeforeCancellation_shouldRemoveLocalState() async throws {
        try await verifyAcceptedGraphDeletion(statusCode: 404)
    }

    func testDeleteAuthMethod_whenCancelledBeforeSuccessCallback_shouldRemoveLocalState() async throws {
        for statusCode in [204, 404] {
            let transport = try configureSerializedGraph(statusCode: statusCode, cancellationOrder: .beforeCompletion)
            let storage = try XCTUnwrap(self.storage)
            let provider = try XCTUnwrap(self.provider)
            let registrationId = try XCTUnwrap(self.account).phoneAppDetailId
            let sut = try makeManager()

            let operation = Task {
                await captureMFAOperationError {
                    try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)
                }
            }
            let error = await operation.value

            XCTAssertTrue(operation.isCancelled)
            XCTAssertNil(error)
            XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
            XCTAssertEqual(transport.sendCount.snapshot, 1)
        }
    }

    func testDeleteAuthMethod_whenGraphStatusNotAccepted_shouldRetainLocalState() async throws {
        for statusCode in [200, 202, 400, 500] {
            let transport = try configureSerializedGraph(statusCode: statusCode, cancellationOrder: .none)
            let storage = try XCTUnwrap(self.storage)
            let provider = try XCTUnwrap(self.provider)
            let registrationId = try XCTUnwrap(self.account).phoneAppDetailId
            let sut = try makeManager()
            let requestCount = provider.state.snapshot.requests.count

            let error = await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)
            }

            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .httpFailure(statusCode: statusCode))
            let requests = provider.state.snapshot.requests
            XCTAssertEqual(requests.count, requestCount + 1)
            let tokenRequest = try XCTUnwrap(requests.last)
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.correlationId, tokenRequest.correlationId)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [registrationId])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
            XCTAssertEqual(transport.sendCount.snapshot, 1)
        }
    }

    func testDeleteAuthMethod_whenGraphTransportFails_shouldSanitizeErrorAndRetainRegistration() async throws {
        let cases: [(String, URLError.Code, Failure)] = [
            (NSURLErrorDomain, .timedOut, .transportTimedOut),
            (NSURLErrorDomain, .cannotFindHost, .connectivityFailure),
            (NSURLErrorDomain, .cannotConnectToHost, .connectivityFailure),
            (NSURLErrorDomain, .dnsLookupFailed, .connectivityFailure),
            (NSURLErrorDomain, .networkConnectionLost, .connectivityFailure),
            (NSURLErrorDomain, .notConnectedToInternet, .connectivityFailure),
            (NSURLErrorDomain, .cancelled, .transportFailure),
            (NSURLErrorDomain, .badServerResponse, .transportFailure),
            ("test.unknown-domain", .timedOut, .transportFailure)
        ]
        let sensitiveMarker = "private-transport-marker"
        let storage = try XCTUnwrap(self.storage)
        let provider = try XCTUnwrap(self.provider)
        let registrationId = try XCTUnwrap(self.account).phoneAppDetailId

        for (domain, code, expectedReason) in cases {
            let transportError = NSError(domain: domain, code: code.rawValue, userInfo: [
                NSLocalizedDescriptionKey: sensitiveMarker,
                NSURLErrorFailingURLStringErrorKey: "https://example.invalid/\(sensitiveMarker)",
                NSUnderlyingErrorKey: NSError(domain: sensitiveMarker, code: code.rawValue)
            ])
            for bypassErrorHandler in [false, true] {
                let transport = try configureSerializedGraph(
                    statusCode: 204,
                    cancellationOrder: .none,
                    transportError: transportError,
                    bypassErrorHandler: bypassErrorHandler
                )
                let sut = try makeManager()
                let error = await captureMFAOperationError {
                    try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)
                }

                let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
                XCTAssertEqual(failure.reason, expectedReason)
                XCTAssertTrue(failure.isGeneralError)
                let caughtError = try XCTUnwrap(error)
                let userInfo = (caughtError as NSError).userInfo
                XCTAssertNil(userInfo[NSUnderlyingErrorKey])
                XCTAssertNil(userInfo[NSURLErrorFailingURLStringErrorKey])
                XCTAssertFalse(String(describing: userInfo).contains(sensitiveMarker))
                XCTAssertFalse(failure.localizedDescription.contains(sensitiveMarker))
                XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [registrationId])
                XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
                XCTAssertEqual(transport.sendCount.snapshot, 1)
            }
        }
    }

    func testDeleteAuthMethod_whenAcceptedThenCancelledAndCleanupFails_shouldPermitCleanupOnlyRetry() async throws {
        let transport = try configureSerializedGraph(statusCode: 204, cancellationOrder: .afterCompletion)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let registrationId = try XCTUnwrap(self.account).phoneAppDetailId
        let sut = try makeManager()
        let session = try await issueSession(sut, guid: guid)
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }

        let operation = Task {
            await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)
            }
        }
        let error = await operation.value
        let decisionError = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }

        XCTAssertTrue(operation.isCancelled)
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual((decisionError as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [registrationId])

        storage.state.withValue { $0.saveError = nil }
        try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)

        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        XCTAssertEqual(graph.state.snapshot.accounts.count, 1)
        XCTAssertEqual(transport.sendCount.snapshot, 1)
    }

    func testSASHttpSend_whenCancelledAfterCallback_shouldPreserveXMLAndPreventNextRequest() async throws {
        let transport = MSALNativeAuthMFAHttpCompletionMock(
            statusCode: 200, cancellationOrder: .afterCompletion
        )
        let next = MSALNativeAuthMFAHttpCompletionMock(statusCode: 200, cancellationOrder: .none)
        let operation = Task {
            let response = try await transport.sendSAS()
            XCTAssertEqual(response.name, "response")
            return await captureMFAOperationError { try await next.sendSAS() }
        }
        let error = try await operation.value

        XCTAssertTrue(operation.isCancelled)
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(transport.sendCount.snapshot, 1)
        XCTAssertEqual(next.sendCount.snapshot, 0)
    }

    func testSASHttpSend_whenCancelledBeforeCallback_shouldReturnXML() async throws {
        let transport = MSALNativeAuthMFAHttpCompletionMock(statusCode: 200, cancellationOrder: .beforeCompletion)
        let operation = Task {
            try await transport.sendSAS().name
        }
        let name = try await operation.value

        XCTAssertTrue(operation.isCancelled)
        XCTAssertEqual(name, "response")
        XCTAssertEqual(transport.sendCount.snapshot, 1)
    }

    func testSASHttpSend_whenRejectedResponseWins_shouldPreserveFailureDespiteLaterCancellation() async throws {
        for statusCode in [204, 302, 400, 500] {
            let transport = MSALNativeAuthMFAHttpCompletionMock(statusCode: statusCode, cancellationOrder: .afterCompletion)
            let operation = Task {
                await captureMFAOperationError { try await transport.sendSAS() }
            }
            let error = await operation.value

            XCTAssertTrue(operation.isCancelled)
            XCTAssertEqual(error as? Failure, .httpFailure(statusCode: statusCode))
            XCTAssertEqual(transport.sendCount.snapshot, 1)
        }
    }

    func testMFAHttpSend_whenTransportFails_shouldExposeOnlyBoundedDiagnosticCategories() async throws {
        let cases: [(String, Int, Failure)] = [
            (NSURLErrorDomain, URLError.timedOut.rawValue, .transportTimedOut),
            (NSURLErrorDomain, URLError.cannotFindHost.rawValue, .connectivityFailure),
            (NSURLErrorDomain, URLError.cannotConnectToHost.rawValue, .connectivityFailure),
            (NSURLErrorDomain, URLError.dnsLookupFailed.rawValue, .connectivityFailure),
            (NSURLErrorDomain, URLError.networkConnectionLost.rawValue, .connectivityFailure),
            (NSURLErrorDomain, URLError.notConnectedToInternet.rawValue, .connectivityFailure),
            (NSURLErrorDomain, URLError.cancelled.rawValue, .transportFailure),
            (NSURLErrorDomain, URLError.serverCertificateUntrusted.rawValue, .transportFailure),
            ("unrecognized-domain", URLError.timedOut.rawValue, .transportFailure)
        ]
        for (domain, code, expected) in cases {
            for bypassErrorHandler in [false, true] {
                let transport = MSALNativeAuthMFAHttpCompletionMock(
                    statusCode: 200, cancellationOrder: .none,
                    transportError: NSError(domain: domain, code: code, userInfo: [
                        NSLocalizedDescriptionKey: "sensitive-transport-description",
                        NSURLErrorFailingURLStringErrorKey: "https://example.invalid/sensitive-path",
                        NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: URLError.timedOut.rawValue)
                    ]),
                    bypassErrorHandler: bypassErrorHandler
                )
                let error = await captureMFAOperationError { try await transport.sendSAS() }

                XCTAssertEqual(error as? Failure, expected)
                XCTAssertFalse(String(describing: error).contains("sensitive-"))
                XCTAssertEqual(transport.sendCount.snapshot, 1)
            }
        }
    }

    func testMFAHttpSend_whenCancelledDuringSend_shouldPreserveTimeout() async throws {
        for bypassErrorHandler in [false, true] {
            for order in [MSALNativeAuthMFAHttpCompletionMock.CancellationOrder.beforeCompletion, .afterCompletion] {
                let transport = MSALNativeAuthMFAHttpCompletionMock(
                    statusCode: 200, cancellationOrder: order,
                    transportError: NSError(domain: NSURLErrorDomain, code: URLError.timedOut.rawValue),
                    bypassErrorHandler: bypassErrorHandler
                )
                let operation = Task {
                    await captureMFAOperationError { try await transport.sendSAS() }
                }
                let error = await operation.value

                XCTAssertTrue(operation.isCancelled)
                XCTAssertEqual(error as? Failure, .transportTimedOut)
                XCTAssertEqual(transport.sendCount.snapshot, 1)
            }
        }
    }

    func testTokenStorage_whenLastRegistrationDeleted_shouldClearGlobalsButRetainHostObservation() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let registrationParameters = MSALNativeAuthMFARegistrationParameters(activationCode: "activation", activationURL: endpoint.absoluteString)
        let graphParameters = graph.state.snapshot.parameters
        provider.state.withValue {
            $0.result = .success(MSALTokenProviderResult(
                accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
                scopes: graphParameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
                authorityURL: graphParameters.authorityURL, authenticationScheme: "Bearer"
            ))
        }
        graph.state.withValue { $0.result = .success(()) }
        sas.state.withValue {
            $0.startTokenChange = .failure(Failure.transportFailure)
            $0.activation = .failure(Failure.invalidResponse)
        }
        let sut = try makeManager()
        _ = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }

        // Act
        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)

        // Assert
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertNil(storage.state.snapshot.stored.activatedToken)
        XCTAssertNil(storage.state.snapshot.stored.previousToken)

        // Arrange
        let restarted = try makeManager()

        // Act
        let restartError = await captureMFAOperationError {
            try await restarted.registerAuthMethod(registrationParameters: registrationParameters)
        }
        let sameManagerError = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: registrationParameters)
        }

        // Assert
        XCTAssertEqual((restartError as? MSALNativeAuthMFAError)?.reason, .missingPushRegistration)
        XCTAssertEqual((sameManagerError as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .activate(_, _, let token, _) = call { return token }
            return nil
        }, ["apns2-01"])
    }

    func testDeleteAuthMethod_whenSuccessful_shouldForwardProviderResultAndRemoveOnlySelectedRegistration() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let token = self.token
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue {
            $0.stored.accounts.append(second)
        }
        let sut = try makeManager()

        // Act
        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)

        // Assert
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.accounts.map(\.phoneAppDetailId), [second.phoneAppDetailId])
        XCTAssertEqual(saved.activatedToken, token)
        XCTAssertEqual(graph.state.snapshot.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
        XCTAssertTrue(provider.state.snapshot.requests.first === graph.state.snapshot.parameters)
        XCTAssertEqual(graph.state.snapshot.tokens, [tokenResult.accessToken])
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertEqual(sas.state.snapshot.invalidatedEndpoints, [account.endpoint])
    }

    func testDeleteAuthMethod_whenRegistrationMissing_shouldNotCreateRequestOrAcquireToken() async throws {
        // Arrange
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: "unknown-registration", tokenProvider: provider)
        }

        // Assert
        XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isRegistrationNotFound == true)
        XCTAssertTrue(graph.state.snapshot.accounts.isEmpty)
        XCTAssertTrue(provider.state.snapshot.requests.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenRequestCreationFails_shouldNotAcquireTokenOrRemoveAccount() async throws {
        // Arrange
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        graph.state.withValue { $0.creationError = Failure.unsupportedDeletionCloud }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unsupportedDeletionCloud)
        XCTAssertTrue(provider.state.snapshot.requests.isEmpty)
        XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
    }

    func testDeleteAuthMethod_whenProviderThrows_shouldPropagateSameErrorWithoutSending() async throws {
        // Arrange
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let expected = NSError(domain: "unit-test-provider", code: 123, userInfo: [NSLocalizedDescriptionKey: "Provider failure"])
        provider.state.withValue { $0.result = .failure(expected) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        let received = try XCTUnwrap(error)
        XCTAssertTrue((received as NSError) === expected)
        XCTAssertFalse(received is MSALNativeAuthMFAError)
        XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenTokenInvalid_shouldReturnGeneralErrorWithoutRemovingAccount() async throws {
        // Arrange
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: .distantPast,
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertEqual(failure.reason, .invalidDeletionToken)
        XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(failure.isGeneralError)
        XCTAssertFalse(failure.isUserSignedInWithMismatchedAccount)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenAccountMismatches_shouldReturnMismatchWithoutRemovingAccount() async throws {
        // Arrange
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: "different-object",
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertEqual(failure.reason, .deletionAccountMismatch)
        XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(failure.isUserSignedInWithMismatchedAccount)
        XCTAssertFalse(failure.isGeneralError)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenServerFails_shouldReturnGeneralErrorWithoutRemovingAccount() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .failure(Failure.httpFailure(statusCode: 500)) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertEqual(failure.reason, .httpFailure(statusCode: 500))
        XCTAssertTrue(failure.isGeneralError)
        XCTAssertFalse(failure.isUserSignedInWithMismatchedAccount)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertTrue(sas.state.snapshot.invalidatedEndpoints.isEmpty)
    }

    func testDeleteAuthMethod_whenLocalCleanupFails_shouldInvalidateSessionAndRetryCleanupWithoutGraph() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }

        // Act
        let deletionError = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }
        let decisionError = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        storage.state.withValue { $0.saveError = nil }
        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)

        // Assert
        XCTAssertEqual((deletionError as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual((decisionError as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(sas.state.snapshot.invalidatedEndpoints, [account.endpoint, account.endpoint])
        XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        XCTAssertEqual(graph.state.snapshot.accounts.count, 1)
        XCTAssertEqual(graph.state.snapshot.tokens.count, 1)
    }

    func testDeleteAuthMethod_whenLocalCleanupFails_shouldExcludeDeletedAccountFromPollingAndDiscoverOtherRegistration() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let first = try XCTUnwrap(self.account)
        var second = first
        second.phoneAppDetailId = "registration-two"
        second.username = "second@example.test"
        second.groupKey = "second-group"
        second.objectId = "22222222-aaaa-bbbb-cccc-222222222222"
        storage.state.withValue { $0.stored.accounts = [first, second] }
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: first.tenantId, objectId: first.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        let pending = MSALNativeAuthSASPendingAuthentication(
            guid: guid, registrationId: second.phoneAppDetailId, groupKey: second.groupKey,
            endpoint: second.endpoint, username: second.username, counter: 7
        )
        let challenge = MSALNativeAuthSASAuthenticationResult(
            guid: guid, registrationId: second.phoneAppDetailId, tenantId: second.tenantId,
            objectId: second.objectId, replicationScope: "", routingHint: "", countryCode: "",
            dosPreventer: "", requiresNumberMatching: false, policySupported: true, serverContext: serverContext
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        sas.state.withValue {
            $0.discoveries = [.success(pending)]
            $0.authentications = [.success(challenge)]
        }
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }
        let sut = try makeManager()

        // Act
        let deletionError = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: first.phoneAppDetailId, tokenProvider: provider)
        }
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertEqual((deletionError as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual(sessions.map(\.registrationId), [second.phoneAppDetailId])
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts, [second])
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts, [second])
        XCTAssertEqual(sas.state.snapshot.authenticationAccounts, [second])
        XCTAssertEqual(
            storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId),
            [first.phoneAppDetailId, second.phoneAppDetailId]
        )

        // Local-only deletion retry still succeeds without re-acquiring a token or resending Graph DELETE.
        storage.state.withValue { $0.saveError = nil }
        try await sut.deleteAuthMethod(registrationId: first.phoneAppDetailId, tokenProvider: provider)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [second.phoneAppDetailId])
        XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        XCTAssertEqual(graph.state.snapshot.tokens.count, 1)
    }

    func testDeleteAuthMethod_whenDecisionIsSubmitting_shouldRejectDeletionAfterTokenAcquisition() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        let nestedError = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                let error = await captureMFAOperationError {
                    try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
                }
                nestedError.withValue { $0 = error }
            }
        }

        // Act
        let decision = try await sut.respond(authSession: session, action: .deny)

        // Assert
        XCTAssertEqual(decision, .denied)
        XCTAssertEqual((nestedError.snapshot as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
    }

    func testDeleteAuthMethod_whenDecisionContextReplaced_shouldWaitForReservationToFinish() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let parameters = graph.state.snapshot.parameters
        provider.state.withValue {
            $0.result = .success(MSALTokenProviderResult(
                accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
                scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
                authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
            ))
        }
        graph.state.withValue { $0.result = .success(()) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issued = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let original = try XCTUnwrap(issued.first)
        let replacementParameters = try configureReplacementEnrollment(sut, account: account)
        let replacement = MSALNativeAuthMFAMockState<MSALNativeAuthMFAAuthSession?>(nil)
        let deletionErrors = MSALNativeAuthMFAMockState<[Error?]>([])
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                sas.state.withValue { $0.onDecision = nil }

                // Act
                _ = try await sut.registerAuthMethod(
                    registrationParameters: replacementParameters
                )
                let invalidatedError = await captureMFAOperationError {
                    try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
                }
                deletionErrors.withValue { $0.append(invalidatedError) }
                sas.state.withValue {
                    $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                    $0.authentications = [.success(challenge)]
                }
                let reissued = try await sut.handlePushNotification(payload: sas.notificationPayload())
                replacement.withValue { $0 = reissued.first }
                let reissuedError = await captureMFAOperationError {
                    try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
                }
                deletionErrors.withValue { $0.append(reissuedError) }

                // Assert
                XCTAssertEqual(provider.state.snapshot.requests.count, 2)
                XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
            }
        }

        // Act
        let decision = try await sut.respond(authSession: original, action: .deny)
        let reissued = try XCTUnwrap(replacement.snapshot)
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertEqual(decision, .denied)
        XCTAssertEqual(deletionErrors.snapshot.count, 2)
        for error in deletionErrors.snapshot {
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        }
        XCTAssertFalse(reissued === original)
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.secret, "replacement-secret")

        // Act
        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        let staleError = await captureMFAOperationError { try await sut.respond(authSession: reissued, action: .deny) }

        // Assert
        XCTAssertEqual(provider.state.snapshot.requests.count, 3)
        XCTAssertEqual(graph.state.snapshot.tokens.count, 1)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual((staleError as? MSALNativeAuthMFAError)?.reason, .invalidSession)
    }

    func testHandlePushNotification_whenRegistrationDeletedDuringFetch_shouldRejectStaleResponse() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
            $0.onAuthentication = {
                try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
            }
        }

        // Act
        let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(graph.state.snapshot.tokens.count, 1)
    }

    func testRespond_whenDeletionIsSubmitted_shouldBlockDecisionUntilCleanup() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let token = self.token
        let challenge = try makeChallenge()
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        let nestedError = MSALNativeAuthMFAMockState<Error?>(nil)
        graph.state.withValue {
            $0.onSend = {
                let error = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
                nestedError.withValue { $0 = error }
            }
        }

        // Act
        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)

        // Assert
        XCTAssertEqual((nestedError.snapshot as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .authentication(guid, token, nil, nil, endpoint)
        ])
    }

    func testRegisterAuthMethod_whenValidationIdentityMismatches_shouldNotConfirmOrPersistRegistration() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let enrollmentPush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: "different@example.test", accountName: "Other account", groupKey: "other-group", dosPreventer: "test-dos"
            ))
            $0.notification = .success(enrollmentPush)
        }
        let sut = try makeManager()
        sas.state.withValue {
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        }

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: activation)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertFalse(sas.state.snapshot.calls.contains {
            if case .confirm = $0 { return true }
            return false
        })
    }

    func testRegisterAuthMethod_whenValidationTenantSupplied_shouldRequireActivationTenantEvenWithEmptyUsername() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        let differentTenant = "bbbbbbbb-cccc-dddd-eeee-ffffffffffff"

        for username in [account.username, ""] {
            for tenantId in [differentTenant, account.tenantId, nil] as [String?] {
                storage.state.withValue {
                    $0.stored = MSALNativeAuthMFAStoredState(activatedToken: token)
                    $0.saveAttempts = []
                }
                sas.state.withValue {
                    $0.calls = []
                    $0.activation = .success(MSALNativeAuthSASActivationResult(
                        username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                        tenantId: account.tenantId, objectId: account.objectId
                    ))
                    $0.validation = .success(MSALNativeAuthSASValidationResult(
                        username: username, accountName: account.name,
                        groupKey: account.groupKey, dosPreventer: account.dosPreventer
                    ))
                    $0.confirmation = .success(account.phoneAppDetailId)
                    $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                        guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: tenantId
                    )))
                }
                let sut = try makeManager()
                sas.state.withValue {
                    $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                }

                // Act
                let error = await captureMFAOperationError {
                    try await sut.registerAuthMethod(registrationParameters: activation)
                }

                // Assert
                let validationCalls: [MSALNativeAuthMFASASClientMock.Call] = [
                    .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
                    .validate(guid, token, endpoint)
                ]
                if tenantId == differentTenant {
                    XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
                    XCTAssertEqual(sas.state.snapshot.calls, validationCalls)
                    XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
                    XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
                } else {
                    XCTAssertNil(error)
                    XCTAssertEqual(sas.state.snapshot.calls, validationCalls + [.confirm("unit-test-confirmation", endpoint)])
                    XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
                    XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.tenantId, account.tenantId)
                }
            }
        }
    }

    func testUpdatePushRegistration_whenValidationTenantMismatches_shouldRejectPushWithoutLosingPendingAttempt() async throws {
        let expectedToken = "sb-apns2-01"
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let tokenChangePush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        ))
        let mismatchedPush = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: "different-tenant"
        ))
        let sut = try makeManager()
        let rejectedPush = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                sas.state.withValue {
                    $0.notification = .success(mismatchedPush)
                }
                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                rejectedPush.withValue { $0 = error }
                sas.state.withValue { $0.notification = .success(tokenChangePush) }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual((rejectedPush.snapshot as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenRoutingMismatches_shouldKeepCapturedContextUntilMatchingPush() async throws {
        // Arrange
        let expectedToken = "sb-apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        var account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.microsoft.com/pad"))
        let unrelated = try XCTUnwrap(URL(string: "https://unrelated.microsoft.com/pad"))
        account.replicationScope = "scope"
        account.routingHint = "route"
        account.countryCode = "US"
        storage.state.withValue { $0.stored.accounts = [account] }
        let matching = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: routed, scenario: .tokenChange, counter: 7, tenantId: account.tenantId,
            replicationScope: "scope", routingHint: "route", countryCode: "US"
        )
        let mismatches: [(String?, String?, String?)] = [
            (nil, "route", "US"), ("scope", nil, "US"), ("scope", "route", nil),
            ("other", "route", "US"), ("scope", "other", "US"), ("scope", "route", "GB"),
            ("", "route", "US"), ("scope", "route", "us")
        ]
        let notifications = mismatches.map { scope, hint, country in
            MSALNativeAuthSASValidationNotification(
                guid: matching.guid, endpoint: routed, scenario: .tokenChange, counter: 7, tenantId: matching.tenantId,
                replicationScope: scope, routingHint: hint, countryCode: country
            )
        }
        let rejected = MSALNativeAuthMFAMockState<[Error?]>([])
        let sut = try makeManager()
        sas.state.withValue {
            $0.resolvedEndpoint = .success(routed)
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in
                // Callback checks must not resolve a new destination after Start captured its routing.
                sas.state.withValue { $0.resolvedEndpoint = .success(unrelated) }

                // Act
                for notification in notifications {
                    sas.state.withValue { $0.notification = .success(.validation(notification)) }
                    let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                    rejected.withValue { $0.append(error) }
                }

                let callsBeforeMatch = sas.state.snapshot.calls
                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())

                // Assert
                XCTAssertFalse(callsBeforeMatch.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
            }
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual(rejected.snapshot.count, mismatches.count)
        XCTAssertTrue(rejected.snapshot.allSatisfy { ($0 as? MSALNativeAuthMFAError)?.reason == .unexpectedNotification })
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testUpdatePushRegistration_whenCallbackHostUntrusted_shouldRejectWithoutConsumingAttempt() async throws {
        // Arrange
        let expectedToken = "sb-apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.microsoft.com/pad"))
        let unrelated = try XCTUnwrap(URL(string: "https://unrelated.microsoft.com/pad"))
        let matching = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: routed, scenario: .tokenChange, counter: 7, tenantId: account.tenantId,
            replicationScope: account.replicationScope, routingHint: account.routingHint, countryCode: account.countryCode
        )
        let untrusted = MSALNativeAuthSASValidationNotification(
            guid: matching.guid, endpoint: unrelated, scenario: matching.scenario, counter: matching.counter,
            tenantId: matching.tenantId, replicationScope: matching.replicationScope,
            routingHint: matching.routingHint, countryCode: matching.countryCode
        )
        let sut = try makeManager()
        sas.state.withValue {
            $0.resolvedEndpoint = .success(routed)
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.notification = .success(.validation(untrusted))
            $0.onStartTokenChange = { _ in

                // Arrange
                let beforePush = storage.state.snapshot

                // Act
                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

                // Assert
                XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .untrustedEndpoint)
                XCTAssertFalse(sas.state.snapshot.calls.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
                let afterPush = storage.state.snapshot
                XCTAssertEqual(afterPush.saveAttempts.count, beforePush.saveAttempts.count)
                XCTAssertEqual(afterPush.stored.accounts.first?.activatedToken, account.activatedToken)
                XCTAssertEqual(afterPush.stored.previousToken, beforePush.stored.previousToken)
                XCTAssertEqual(afterPush.stored.activatedToken, beforePush.stored.activatedToken)

                // Arrange
                sas.state.withValue { $0.notification = .success(.validation(matching)) }

                // Act
                let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())

                // Assert
                XCTAssertTrue(sessions.isEmpty)
            }
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        // Assert
        XCTAssertNotEqual(unrelated.host, account.endpoint.host)
        XCTAssertNotEqual(unrelated.host, routed.host)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, account.activatedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, expectedToken, .sandbox, routed),

            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, routed)
        ])
    }

    func testUpdatePushRegistration_whenV2EvidenceMissing_shouldRejectWithoutConsumingAttempt() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let invalid = [
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: nil, counter: 7, tenantId: account.tenantId
            ),
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            ),
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: nil, tenantId: account.tenantId
            ),
            MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: nil
            )
        ]
        let matching = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        )
        let rejected = MSALNativeAuthMFAMockState<[Error?]>([])
        let sut = try makeManager()
        sas.state.withValue {
            $0.startTokenChange = .success(())
            $0.completeTokenChange = .success(())
            $0.onStartTokenChange = { _ in

                // Act
                for notification in invalid {
                    sas.state.withValue { $0.notification = .success(.validation(notification)) }
                    let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                    rejected.withValue { $0.append(error) }
                }

                let callsBeforeMatch = sas.state.snapshot.calls
                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())

                // Assert
                XCTAssertFalse(callsBeforeMatch.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
            }
        }

        // Act
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        // Assert
        XCTAssertEqual(rejected.snapshot.count, invalid.count)
        XCTAssertTrue(rejected.snapshot.allSatisfy { ($0 as? MSALNativeAuthMFAError)?.reason == .unexpectedNotification })
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testValidationRouting_whenOnlySomeStoredFieldsAreEmpty_shouldRequireTheNonemptyFields() throws {
        // Arrange
        var account = try XCTUnwrap(self.account)
        account.replicationScope = ""
        account.routingHint = "route"
        account.countryCode = ""
        let endpoint = try XCTUnwrap(self.endpoint)
        let omitted = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        )
        var partial = omitted
        partial.routingHint = "route"

        // Act
        let missingHint = Result { try omitted.validateTokenChange(for: account) }
        let matchingHint = Result { try partial.validateTokenChange(for: account) }

        // Assert
        XCTAssertThrowsError(try missingHint.get()) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
        XCTAssertNoThrow(try matchingHint.get())
    }

    func testRegisteredAuthMethodsAndPull_whenNoAccounts_shouldReturnEmptyWithoutNetwork() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [] }
        let sut = try makeManager()

        // Act
        let registrations = try await sut.registeredAuthMethods()
        let sessions = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertTrue(registrations.isEmpty)
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testPullPendingNotifications_whenResolvingEndpoints_shouldDelegateEveryQueryWithoutManagerCaching() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        var account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.microsoft.com/pad"))
        let updated = try XCTUnwrap(URL(string: "https://updated.microsoft.com/pad"))
        for scope in ["", "test-scope"] {
            account.replicationScope = scope
            storage.state.withValue { $0.stored.accounts = [account] }
            sas.state.withValue {
                $0.calls = []
                $0.resolvedAccounts = []
                $0.resolvedEndpoint = .success(routed)
                $0.discoveries = [.success(nil), .success(nil)]
            }
            let sut = try makeManager()

            // Act
            let first = try await sut.pullPendingNotifications()
            sas.state.withValue { $0.resolvedEndpoint = .success(updated) }
            let second = try await sut.pullPendingNotifications()

            // Assert
            XCTAssertTrue(first.isEmpty)
            XCTAssertTrue(second.isEmpty)
            XCTAssertEqual(sas.state.snapshot.resolvedAccounts.map(\.replicationScope), [scope, scope])
            XCTAssertEqual(sas.state.snapshot.calls, [
                .discover(account.phoneAppDetailId, nil, routed), .discover(account.phoneAppDetailId, nil, updated)
            ])
        }
    }

    func testPullPendingNotifications_whenResolutionFails_shouldNotFallBackOrSendDiscovery() async throws {
        let sas = try XCTUnwrap(self.sas)
        for failure in [Failure.transportFailure, .untrustedEndpoint, .invalidResponse] {
            sas.state.withValue { $0.resolvedEndpoint = .failure(failure) }
            let sut = try makeManager()
            let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, failure)
            XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        }
    }

    func testRespond_whenClientRoutingChanges_shouldUseIssuedSessionEndpoint() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let challenge = try makeChallenge()
        let updated = try XCTUnwrap(URL(string: "https://updated.microsoft.com/pad"))
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: challenge.guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
            $0.decision = .success(())
        }
        let sut = try makeManager()
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(sessions.first)
        sas.state.withValue {
            $0.resolvedEndpoint = .success(updated)
            $0.discoveries = [.success(nil)]
        }

        // Act
        _ = try await sut.pullPendingNotifications()
        _ = try await sut.respond(authSession: session, action: .deny)

        // Assert
        XCTAssertEqual(sas.state.snapshot.decisionEndpoints, [endpoint])
    }

    func testRegisterAuthMethod_whenDeviceMetadataMissing_shouldFailBeforeSavingOrActivating() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let device = try XCTUnwrap(self.device)
        let endpoint = try XCTUnwrap(self.endpoint)
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        storage.state.withValue { $0.stored.accounts = [] }
        device.withValue { $0.name = nil }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: activation)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertEqual(device.snapshot.calls, 1)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
    }

    func testDeleteAuthMethod_whenTokenAcquisitionSuspends_shouldAllowDecisionBeforeGraphSubmission() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)
        let nestedDecision = MSALNativeAuthMFAMockState<MSALNativeAuthMFADecision?>(nil)
        sas.state.withValue { $0.decision = .success(()) }
        provider.state.withValue {
            $0.onAcquire = {
                let decision = try await sut.respond(authSession: session, action: .deny)
                nestedDecision.withValue { $0 = decision }
            }
        }

        // Act
        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)

        // Assert
        XCTAssertEqual(nestedDecision.snapshot, .denied)
        XCTAssertEqual(graph.state.snapshot.tokens.count, 1)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
    }

    func testDeleteAuthMethod_whenCancelledAfterTokenAcquisition_shouldNotSendGraphRequest() async throws {
        // Arrange
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .success(()) }
        provider.state.withValue {
            $0.onAcquire = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let sut = try makeManager()

        // Act
        let operation = Task {
            await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
            }
        }
        let error = await operation.value

        // Assert
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
    }

    func testLegacyAcceptedResponse_whenCancelledAfterDelivery_shouldPreserveValidatedDecision() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let token = self.token
        for (code, expected) in [("6", MSALNativeAuthMFADecision.approved), ("7", .denied)] {
            let response = legacyPhoneAppResponseFixture(resultElements: "<validationResult>\(code)</validationResult>")
            let session = MSALNativeAuthMFAURLSessionMock()
            session.state.withValue {
                $0.statusCode = 200
                $0.responseBody = response
                $0.cancelAfterCompletion = true
            }
            let client = MSALNativeAuthSASLegacyClient(mockSession: session)
            let operation = Task {
                try await client.submitNumberMatchingResponse(
                    challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
                )
            }
            let decision = try await operation.value
            XCTAssertEqual(decision, expected)
            XCTAssertTrue(operation.isCancelled)
            XCTAssertEqual(session.state.snapshot.requests.count, 1)
        }
    }

    func testLegacyAcceptedResponse_whenCancelledAfterMalformedDelivery_shouldStillValidateBytes() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let token = self.token
        let response = legacyPhoneAppResponseFixture(resultElements: "<validationResult>invalid</validationResult>")
        let session = MSALNativeAuthMFAURLSessionMock()
        session.state.withValue {
            $0.statusCode = 200
            $0.responseBody = response
            $0.cancelAfterCompletion = true
        }
        let client = MSALNativeAuthSASLegacyClient(mockSession: session)
        let operation = Task {
            try await client.submitNumberMatchingResponse(
                challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
            )
        }
        do {
            _ = try await operation.value
            XCTFail("Accepted transport bytes still require valid SAS results")
        } catch {
            XCTAssertTrue(operation.isCancelled)
            XCTAssertEqual(error as? Failure, .invalidResponse)
        }
    }

    func testLegacyAcceptedResponse_whenAlreadyCancelled_shouldNotSendNewRequest() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let token = self.token
        let response = legacyPhoneAppResponseFixture(resultElements: "<validationResult>6</validationResult>")
        let requests = MSALNativeAuthMFAMockState<Int>(0)
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in
            requests.withValue { $0 += 1 }
            return response
        })
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.submitNumberMatchingResponse(
                challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
            )
        }
        do {
            _ = try await operation.value
            XCTFail("Cancellation before send must prevent the request")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(requests.snapshot, 0)
    }

    // RFC 4226 Appendix D uses the ASCII test key "12345678901234567890" and the full SHA-1 digest before truncation.
    private enum ProofFixture {
        static let base32 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        static let counter: UInt64 = 1
        static let digest = "75A48A19D4CBE100644E8AC1397EEA747A2D33AB"
    }

    func testValidationProof_whenUsingKnownCounters_shouldReturnFullUppercaseDigest() throws {
        // Arrange
        let cases: [(String, UInt64, String)] = [
            (ProofFixture.base32, 0, "CC93CF18508D94934C64B65D8BA7667FB7CDE4B0"),
            (ProofFixture.base32.lowercased(), ProofFixture.counter, ProofFixture.digest),
            (" GEZDGNBV\tGY3TQOJQ\r\nGEZDGNBV GY3TQOJQ ", ProofFixture.counter, ProofFixture.digest)
        ]
        for (secret, counter, expected) in cases {
            // Act
            let proof = try MSALNativeAuthSASOath.getValidationCode(secret: secret, counter: counter)

            // Assert
            XCTAssertEqual(proof, expected, "Counter \(counter)")
        }
    }

    func testValidationProof_whenBase32SecretExceedsFormerLimit_shouldAcceptSecret() {
        // Arrange
        let formerLimit = 1024
        let repetitions = formerLimit / ProofFixture.base32.utf8.count + 1
        let secret = String(repeating: ProofFixture.base32, count: repetitions)

        // Act
        let result = Result { try MSALNativeAuthSASOath.getValidationCode(secret: secret, counter: ProofFixture.counter) }

        // Assert
        XCTAssertNoThrow(try result.get())
    }

    func testBase32_whenFinalBlockValid_shouldDecodeWithOrWithoutPadding() throws {
        // RFC 4648 section 10, including each valid final block length.
        let vectors = [("MY======", "f"), ("MZXQ====", "fo"), ("MZXW6===", "foo"), ("MZXW6YQ=", "foob"), ("MZXW6YTB", "fooba")]
        for (padded, plaintext) in vectors {
            let unpadded = padded.prefix { $0 != "=" }
            let expected = Data(plaintext.utf8)

            let decoded = try MSALNativeAuthSASBase32.decode(padded)
            let normalized = try MSALNativeAuthSASBase32.decode(" \t\(unpadded.lowercased())\n")

            XCTAssertEqual(decoded, expected)
            XCTAssertEqual(normalized, expected)
        }
    }

    func testValidationProof_whenSecretMalformed_shouldRejectBeforeSigning() {
        // Arrange
        let cases: [(String, Failure)] = [
            ("", .missingSecretKey),
            (" \t\r\n", .invalidResponse),
            ("====", .invalidResponse),
            ("M0", .invalidResponse),
            ("MY=A", .invalidResponse),
            ("MYA", .invalidResponse),
            ("MYAAAA", .invalidResponse),
            ("MZXW6YTBA", .invalidResponse),
            ("MY=====", .invalidResponse),
            ("MY=======", .invalidResponse),
            ("MZXW6YTB========", .invalidResponse),
            ("MZ", .invalidResponse)
        ]
        for (secret, expected) in cases {
            // Act
            let result = Result { try MSALNativeAuthSASOath.getValidationCode(secret: secret, counter: ProofFixture.counter) }

            // Assert
            XCTAssertThrowsError(try result.get()) { error in
                XCTAssertEqual(error as? Failure, expected)
            }
        }
    }

    func testChallengeLookup_whenTokenOrArgumentsInvalid_shouldRejectBeforeSendingForBothClients() async throws {
        let account = try XCTUnwrap(self.account)
        let transport = MSALNativeAuthMFAURLSessionMock()
        let clients: [(any MSALNativeAuthSASClient, URL)] = [
            (MSALNativeAuthSASLegacyClient(mockSession: transport), account.endpoint),
            (eeidClient(transport), try XCTUnwrap(URL(string: EEIDFixture.mac)))
        ]
        let cases: [(String, String, MSALNativeAuthMFAAccountRecord?, UInt64?, Failure)] = [
            (guid, "invalid-token", nil, nil, .invalidDeviceToken),
            ("not-a-uuid", token, nil, nil, .invalidSession),
            (guid, token, account, nil, .invalidSession),
            (guid, token, account, ProofFixture.counter, .invalidSession),
            ("", token, account, nil, .invalidSession),
            ("", token, nil, ProofFixture.counter, .invalidSession)
        ]

        for (client, endpoint) in clients {
            for (guid, token, registration, counter, expected) in cases {
                let error = await captureMFAOperationError {
                    try await client.resolveAuthenticationChallenge(
                        guid: guid,
                        token: token,
                        account: registration,
                        counter: counter,
                        endpoint: endpoint,
                        pushFields: [:],
                        accounts: [account]
                    )
                }

                XCTAssertEqual(error as? Failure, expected)
                XCTAssertTrue(transport.state.snapshot.requests.isEmpty)
            }
        }
    }

    func testLegacyAuthenticationChallenge_whenPending_shouldSendProofInPhoneAppContext() async throws {
        // Arrange
        var account = try XCTUnwrap(self.account)
        account.secret = ProofFixture.base32
        let session = MSALNativeAuthMFAURLSessionMock()
        session.state.withValue {
            $0.statusCode = 200
            $0.responseBody = legacyChallengeMetadataFixture(account: account, nameElement: "")
        }
        let client = MSALNativeAuthSASLegacyClient(mockSession: session)

        // Act
        _ = try await client.resolveAuthenticationChallenge(
            guid: "", token: token, account: account, counter: ProofFixture.counter, endpoint: account.endpoint
        )

        // Assert
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(session.state.snapshot.requests.first?.httpBody))
        let context = try xml.child("request").child("phoneAppAuthenticationRequest").child("phoneAppContext")
        XCTAssertEqual(try context.value("oathCode"), ProofFixture.digest)
    }

    func testLegacyCompleteDeviceTokenChange_whenAccountAccepted_shouldSendAccountProofAndComplete() async throws {
        // Arrange
        var account = try XCTUnwrap(self.account)
        account.secret = ProofFixture.base32
        let session = MSALNativeAuthMFAURLSessionMock()
        session.state.withValue {
            $0.statusCode = 200
            $0.responseBody = tokenChangeResponse(result: "1", validation: """
            <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><validationResult>Success</validationResult>
            """)
        }
        let client = MSALNativeAuthSASLegacyClient(mockSession: session)

        // Act
        try await client.completeDeviceTokenChange(
            account: account, token: token, counter: ProofFixture.counter, endpoint: account.endpoint
        )

        // Assert
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(session.state.snapshot.requests.first?.httpBody))
        let request = try xml.child("request").child("phoneAppCompleteDeviceTokenChangeV2Request")
        XCTAssertEqual(request.children.map(\.name), ["newDeviceToken", "version", "osVersion", "accounts"])
        let sentAccount = try request.child("accounts").child("account")
        XCTAssertEqual(try sentAccount.value("phoneAppDetailId"), account.phoneAppDetailId)
        XCTAssertEqual(try sentAccount.value("oathCode"), ProofFixture.digest)
    }

    func testLegacyCompleteDeviceTokenChange_whenRejectedOrMalformed_shouldReportSpecificFailure() async throws {
        // Arrange
        var account = try XCTUnwrap(self.account)
        account.secret = ProofFixture.base32
        let operation = "CompleteDeviceTokenChange"
        let rejected = Failure.serviceFailure(operation: operation, code: "AccountRejected")
        let identifier = "<phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId>"
        let success = "<validationResult>Success</validationResult>"
        let cases: [(name: String, result: String, validation: String?, expected: Failure)] = [
            ("service rejection", "2", identifier + success, .serviceFailure(operation: operation, code: "2")),
            ("invalid result", "bad", identifier + success, .invalidResponse),
            ("rejected account", "1", identifier + "<validationResult>Failed</validationResult>", rejected),
            ("other account", "1", "<phoneAppDetailId>other</phoneAppDetailId>" + success, rejected),
            ("missing results", "1", nil, .invalidResponse),
            ("missing identifier", "1", success, .invalidResponse),
            ("missing validation", "1", identifier, .invalidResponse),
            ("duplicate validation", "1", identifier + success + success, .invalidResponse)
        ]
        for (name, result, validation, expected) in cases {
            let response = tokenChangeResponse(result: result, validation: validation)
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })

            // Act
            let error = await captureMFAOperationError { [account, token] in
                try await client.completeDeviceTokenChange(
                    account: account, token: token, counter: ProofFixture.counter, endpoint: account.endpoint
                )
            }

            // Assert
            XCTAssertEqual(error as? Failure, expected, name)
        }
    }

    private func tokenChangeResponse(result: String, validation: String?) -> Data {
        let results = validation.map {
            "<accountValidationResults><accountValidationResult>\($0)</accountValidationResult></accountValidationResults>"
        } ?? ""
        return Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppCompleteDeviceTokenChangeV2Response>
        <deviceTokenChangeResult>\(result)</deviceTokenChangeResult>\(results)
        </phoneAppCompleteDeviceTokenChangeV2Response></response></pfpMessage>
        """.utf8)
    }

    func testLegacyPendingTokenProjection_whenGlobalTokenPresent_shouldUseGlobalPairOnWireWithoutChangingAccount() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let response = legacyPendingFixture(code: "101", account: account)
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
            requests.withValue { $0.append(request) }
            return response
        })
        let query = account.pendingQueryAccount(activatedToken: "global-activated-token")
        let pending = try await client.checkForAuthentication(
            account: query, previousToken: "global-previous-token", endpoint: endpoint
        )
        XCTAssertNil(pending)
        XCTAssertEqual(account.activatedToken, token)
        var expected = account
        expected.activatedToken = "global-activated-token"
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(query), try encoder.encode(expected))
        let request = try XCTUnwrap(requests.snapshot.first)
        XCTAssertEqual(requests.snapshot.count, 1)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let fields = try xml.child("request").child("phoneAppCheckForAuthenticationRequest")
        XCTAssertEqual(try fields.value("deviceToken"), "global-activated-token")
        XCTAssertEqual(try fields.value("previousDeviceToken"), "global-previous-token")
        XCTAssertEqual(try fields.value("dosPreventer"), account.dosPreventer)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-client-tenant-id"), account.tenantId)
    }

    func testLegacyPendingTokenProjection_whenMissingOrEmpty_shouldKeepAccountTokenAndEquivalentWireQueries() throws {
        // Arrange
        let account = try XCTUnwrap(self.account)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let globalTokens: [String?] = [nil, ""]
        var other = account
        other.activatedToken = "other-account-token"
        var differentProof = other
        differentProof.dosPreventer = "distinct-dos"

        // Act
        let projections = globalTokens.map { account.pendingQueryAccount(activatedToken: $0) }
        let first = account.pendingQueryAccount(activatedToken: "global-token")
        let second = other.pendingQueryAccount(activatedToken: "global-token")
        let distinct = differentProof.pendingQueryAccount(activatedToken: "global-token")

        // Assert
        for projected in projections {
            XCTAssertEqual(try encoder.encode(projected), try encoder.encode(account))
        }
        XCTAssertFalse(account.hasSamePendingQueryInputs(as: other))
        XCTAssertTrue(first.hasSamePendingQueryInputs(as: second))
        XCTAssertFalse(first.hasSamePendingQueryInputs(as: distinct))
    }

    func testLegacyChallengeMetadata_whenNamePresentAbsentOrBlank_shouldProjectWithoutChangingIdentity() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let cases: [(String, String?)] = [
            ("<phoneAppAccountName>Updated &amp; display</phoneAppAccountName>", "Updated & display"),
            ("", nil),
            ("<phoneAppAccountName></phoneAppAccountName>", ""),
            ("<phoneAppAccountName>   </phoneAppAccountName>", "   ")
        ]
        for (element, expected) in cases {
            let response = legacyChallengeMetadataFixture(account: account, nameElement: element)
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })
            let challenge = try await client.resolveAuthenticationChallenge(
                guid: guid,
                token: token,
                account: nil,
                counter: nil,
                endpoint: endpoint
            )
            XCTAssertEqual(challenge.accountName, expected)
            XCTAssertEqual(challenge.registrationId, account.phoneAppDetailId)
            XCTAssertEqual(challenge.tenantId, account.tenantId)
            XCTAssertEqual(challenge.objectId, account.objectId)
            XCTAssertEqual(challenge.dosPreventer, "server-dos")
        }
    }

    func testLegacyChallengeMetadata_whenNameUpdated_shouldIgnoreWhitespaceAndPreserveNonblankNamesVerbatim() async throws {
        let account = try XCTUnwrap(self.account)
        let payload = ["type": "auth", "guid": guid, "url": account.endpoint.absoluteString]
        let updatedName = "  Updated account  "
        for (name, expected) in [(" \t\n ", account.name), (updatedName, updatedName)] {
            let response = legacyChallengeMetadataFixture(account: account, nameElement: "<phoneAppAccountName>\(name)</phoneAppAccountName>")
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
            let manager = MSALNativeAuthMFAManager(sasClient: client, storage: storage)

            let sessions = try await manager.handlePushNotification(payload: payload)

            XCTAssertEqual(sessions.first?.accountName, expected)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.name, expected)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.dosPreventer, "server-dos")
        }
    }

    func testLegacyChallengeMetadata_whenNameMalformed_shouldRejectResponse() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        for element in [
            "<phoneAppAccountName>One</phoneAppAccountName><phoneAppAccountName>Two</phoneAppAccountName>",
            "<phoneAppAccountName><nested>Value</nested></phoneAppAccountName>"
        ] {
            let response = legacyChallengeMetadataFixture(account: account, nameElement: element)
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })
            do {
                _ = try await client.resolveAuthenticationChallenge(
                    guid: guid,
                    token: token,
                    account: nil,
                    counter: nil,
                    endpoint: endpoint
                )
                XCTFail("Malformed display metadata must not bypass scalar validation")
            } catch {
                XCTAssertEqual(error as? Failure, .invalidResponse)
            }
        }
    }

    func testLegacyChallengeGuid_whenCaseDiffersOrPolling_shouldAcceptAndPreserveWireSpelling() async throws {
        var account = try XCTUnwrap(self.account)
        account.secret = ProofFixture.base32
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let lower = "abcdef01-2345-6789-abcd-ef0123456789"
        let mixed = "AbCdEf01-2345-6789-aBcD-eF0123456789"
        for (requestGuid, responseGuid) in [(lower, lower.uppercased()), (mixed, lower), ("", mixed)] {
            let response = legacyChallengeMetadataFixture(account: account, nameElement: "", responseGuid: responseGuid)
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                return response
            })
            let challenge = try await client.resolveAuthenticationChallenge(
                guid: requestGuid,
                token: token,
                account: requestGuid.isEmpty ? account : nil,
                counter: requestGuid.isEmpty ? ProofFixture.counter : nil,
                endpoint: endpoint
            )
            XCTAssertEqual(challenge.guid, responseGuid)
            XCTAssertEqual(challenge.registrationId, account.phoneAppDetailId)
            XCTAssertEqual(requests.snapshot.count, 1)
            let request = try XCTUnwrap(requests.snapshot.first)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppAuthentication")
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let context = try xml.child("request").child("phoneAppAuthenticationRequest").child("phoneAppContext")
            XCTAssertEqual(try context.value("guid"), requestGuid)
        }
    }

    func testLegacyChallengeGuid_whenMismatchedOrMalformed_shouldRejectResponse() async throws {
        var account = try XCTUnwrap(self.account)
        account.secret = ProofFixture.base32
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let valid = "abcdef01-2345-6789-abcd-ef0123456789"
        let cases = [
            (valid, "abcdef01-2345-6789-abcd-ef0123456780"),
            (valid, "not-a-uuid"),
            ("", "not-a-uuid"),
            ("", "")
        ]
        for (requestGuid, responseGuid) in cases {
            let response = legacyChallengeMetadataFixture(account: account, nameElement: "", responseGuid: responseGuid)
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })
            do {
                _ = try await client.resolveAuthenticationChallenge(
                    guid: requestGuid,
                    token: token,
                    account: requestGuid.isEmpty ? account : nil,
                    counter: requestGuid.isEmpty ? ProofFixture.counter : nil,
                    endpoint: endpoint
                )
                XCTFail("Only valid, matching UUIDs or the empty polling request may be accepted")
            } catch {
                XCTAssertEqual(error as? Failure, .invalidResponse)
            }
        }
    }

    func testLegacyFetchedChallenge_whenPolicyUnsupported_shouldRejectWithoutSavingOrSendingDecision() async throws {
        let account = try XCTUnwrap(self.account)
        let payload = ["type": "auth", "guid": guid, "url": account.endpoint.absoluteString]
        let unsupportedMode = Data([0x12, 2, 0x10, 3]).base64EncodedString()
        let cases: [(String, Data)] = [
            ("mode", legacyChallengeMetadataFixture(account: account, mode: "nonstandard")),
            ("location", legacyChallengeMetadataFixture(account: account, returnLocationData: "yes")),
            ("silent", legacyChallengeMetadataFixture(account: account, isSilent: "yes")),
            ("malformed app lock", legacyChallengeMetadataFixture(account: account, appLock: "true")),
            ("malformed policy", legacyChallengeMetadataFixture(account: account, policy: "not-base64")),
            ("unsupported policy", legacyChallengeMetadataFixture(account: account, policy: unsupportedMode))
        ]
        for (name, response) in cases {
            let transport = MSALNativeAuthMFAURLSessionMock()
            transport.state.withValue {
                $0.statusCode = 200
                $0.responseBody = response
            }
            let client = MSALNativeAuthSASLegacyClient(mockSession: transport)
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
            let manager = MSALNativeAuthMFAManager(sasClient: client, storage: storage)

            let error = await captureMFAOperationError { try await manager.handlePushNotification(payload: payload) }

            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unsupportedPolicy, name)
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty, name)
            let actions = transport.state.snapshot.requests.map { $0.value(forHTTPHeaderField: "x-ms-mac-action") }
            XCTAssertEqual(actions, ["PhoneAppAuthentication"], name)
        }
    }

    func testLegacyFetchedChallenge_whenPolicyRequiresMatchingWithoutEntropy_shouldRequireNumber() async throws {
        let account = try XCTUnwrap(self.account)
        let storage = try XCTUnwrap(self.storage)
        let policy = Data([0x12, 4, 0x10, 1, 0x28, 2]).base64EncodedString()
        let response = legacyChallengeMetadataFixture(account: account, policy: policy)
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: storage)
        let payload = ["type": "auth", "guid": guid, "url": account.endpoint.absoluteString]

        let sessions = try await manager.handlePushNotification(payload: payload)

        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(try XCTUnwrap(sessions.first).requiresNumberMatching)
    }

    private func legacyChallengeMetadataFixture(
        account: MSALNativeAuthMFAAccountRecord, nameElement: String = "", responseGuid: String? = nil,
        mode: String = "standard", returnLocationData: String = "no", isSilent: String = "no",
        appLock: String? = nil, policy: String? = nil
    ) -> Data {
        let lockElement = appLock.map { "<isAppLockRequired>\($0)</isAppLockRequired>" } ?? ""
        let policyElement = policy.map { "<userCredentialPolicy>\($0)</userCredentialPolicy>" } ?? ""
        return Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppAuthenticationResponse>
        <guid>\(responseGuid ?? guid)</guid><dosPreventer>server-dos</dosPreventer><phoneAppInfo mode="\(mode)">
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><username>different@example.test</username>
        <groupKey>\(account.groupKey)</groupKey>\(nameElement)
        <firstEntropyChallenge></firstEntropyChallenge><returnLocationData>\(returnLocationData)</returnLocationData>
        <isSilent>\(isSilent)</isSilent>\(lockElement)\(policyElement)
        <tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId><replicationScope></replicationScope>
        </phoneAppInfo></phoneAppAuthenticationResponse></response></pfpMessage>
        """.utf8)
    }

    func testLegacyEndpointResolution_whenScoped_shouldCacheByExactURLAndInvalidateOnlyThatKey() async throws {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let response = legacyEndpointsFixture()
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
            requests.withValue { $0.append(request) }
            return response
        })
        let bypass = try await client.resolveEndpoint(for: account)
        XCTAssertEqual(bypass, account.endpoint)
        XCTAssertTrue(requests.snapshot.isEmpty)

        account.replicationScope = "scope"
        let selected = try await client.resolveEndpoint(for: account)
        XCTAssertEqual(selected.absoluteString, "https://routed.microsoft.com/pad")
        let cached = try await client.resolveEndpoint(for: account)
        XCTAssertEqual(cached, selected)
        account.replicationScope = ""
        let cachedDefault = try await client.resolveEndpoint(for: account)
        XCTAssertEqual(cachedDefault.absoluteString, "https://default.microsoft.com/pad")
        XCTAssertEqual(requests.snapshot.count, 1)

        var other = account
        other.replicationScope = "scope"
        other.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/mac/MobileAppCommunicator.svc"))
        let otherRoute = try await client.resolveEndpoint(for: other)
        XCTAssertEqual(otherRoute, selected)
        client.invalidateEndpoints(for: account)
        let stillCached = try await client.resolveEndpoint(for: other)
        XCTAssertEqual(stillCached, selected)
        XCTAssertEqual(requests.snapshot.count, 2)
        account.replicationScope = "scope"
        let reloaded = try await client.resolveEndpoint(for: account)
        XCTAssertEqual(reloaded, selected)
        XCTAssertEqual(requests.snapshot.map(\.url), [account.endpoint, other.endpoint, account.endpoint])
        XCTAssertTrue(requests.snapshot.allSatisfy {
            $0.value(forHTTPHeaderField: "x-ms-mac-action") == "PhoneAppGetEndpoints"
        })
    }

    func testLegacyEndpointResolution_whenInvalidatedDuringDiscovery_shouldNotCacheLateResponse() async throws {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        account.replicationScope = "scope"
        let capturedAccount = account
        let started = expectation(description: "Endpoint discovery started")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let response = legacyEndpointsFixture()
        let count = MSALNativeAuthMFAMockState<Int>(0)
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in
            let requestNumber = count.withValue { value in
                value += 1
                return value
            }
            if requestNumber == 1 {
                started.fulfill()
                var iterator = release.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
            return response
        })
        let discovery = Task { try await client.resolveEndpoint(for: capturedAccount) }
        await fulfillment(of: [started], timeout: 1)
        client.invalidateEndpoints(for: account)
        release.continuation.yield(())
        let first = try await discovery.value
        let second = try await client.resolveEndpoint(for: account)
        let third = try await client.resolveEndpoint(for: account)

        XCTAssertEqual(first, second)
        XCTAssertEqual(second, third)
        XCTAssertEqual(count.snapshot, 2)
    }

    func testLegacyEndpointResolution_whenSelectedEndpointInvalid_shouldNotCacheResponse() async throws {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        account.replicationScope = "scope"
        let invalid = legacyEndpointsFixture(routed: "https://untrusted.example/pad")
        let valid = legacyEndpointsFixture()
        let count = MSALNativeAuthMFAMockState<Int>(0)
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in
            let requestNumber = count.withValue { value in
                value += 1
                return value
            }
            return requestNumber == 1 ? invalid : valid
        })
        do {
            _ = try await client.resolveEndpoint(for: account)
            XCTFail("An untrusted discovered endpoint must fail")
        } catch {
            XCTAssertEqual(error as? Failure, .untrustedEndpoint)
        }
        let endpoint = try await client.resolveEndpoint(for: account)
        XCTAssertEqual(endpoint.absoluteString, "https://routed.microsoft.com/pad")
        XCTAssertEqual(count.snapshot, 2)
    }

    private func legacyEndpointsFixture(routed: String = "https://routed.microsoft.com/pad") -> Data {
        Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppGetEndpointsResponse>
        <version>1</version><defaultUrl>https://default.microsoft.com/pad</defaultUrl><endpoints>
        <endpoint><url>\(routed)</url><replicationScopes>scope</replicationScopes></endpoint>
        </endpoints></phoneAppGetEndpointsResponse></response></pfpMessage>
        """.utf8)
    }

    func testLegacyPendingDiscovery_whenKnownEmptyResults_shouldContinueButOtherCodesThrow() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        for code in ["100", "101", "0", "102", "bad"] {
            let response = legacyPendingFixture(code: code, account: account)
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                return response
            })
            do {
                let pending = try await client.checkForAuthentication(account: account, previousToken: nil, endpoint: endpoint)
                XCTAssertTrue(["100", "101"].contains(code))
                XCTAssertNil(pending)
            } catch {
                XCTAssertFalse(["100", "101"].contains(code), "Known no-pending results must not throw")
                let expected: Failure = code == "bad" ? .invalidResponse : .serviceFailure(operation: "CheckForAuthentication", code: code)
                XCTAssertEqual(error as? Failure, expected)
            }
            XCTAssertEqual(requests.snapshot.count, 1)
            XCTAssertEqual(requests.snapshot.first?.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppCheckForAuthentication")
        }
    }

    func testLegacyPendingDiscovery_whenGrouping_shouldCompareEveryAccountSpecificWireInput() throws {
        // Arrange
        let account = try XCTUnwrap(self.account)
        var equivalent = account
        equivalent.phoneAppDetailId = "other-registration"
        equivalent.objectId = "other-object"

        let fields: [WritableKeyPath<MSALNativeAuthMFAAccountRecord, String>] = [
            \.tenantId, \.replicationScope, \.routingHint, \.countryCode, \.activatedToken, \.dosPreventer
        ]
        let variants = fields.map { field in
            var distinct = account
            distinct[keyPath: field] += "-different"
            return distinct
        }

        // Act
        let sameQuery = account.hasSamePendingQueryInputs(as: equivalent)
        let matches = variants.map { account.hasSamePendingQueryInputs(as: $0) }

        // Assert
        XCTAssertTrue(sameQuery)
        for (field, matchesQuery) in zip(fields, matches) {
            XCTAssertFalse(matchesQuery, "Changed field: \(field)")
        }
    }

    func testLegacySASRequests_whenWithinOperation_shouldShareCorrelationAndFallbackOutsideOperation() async throws {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        account.secret = "JBSWY3DPEHPK3PXP"
        let discovery = legacyPendingFixture(code: "1", account: account)
        let details = legacyExpiredDetailsFixture()
        let actionHeader = "x-ms-mac-action"
        let correlationHeader = "client-request-id"
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { urlRequest in
            requests.withValue { $0.append(urlRequest) }
            return urlRequest.value(forHTTPHeaderField: actionHeader) == "PhoneAppCheckForAuthentication" ? discovery : details
        })
        let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: storage)
        let requestsPerOperation = 2
        var operationIds: [UUID] = []
        for _ in 0..<2 {
            requests.withValue { $0.removeAll() }
            let sessions = try await manager.pullPendingNotifications()
            XCTAssertTrue(sessions.isEmpty)
            let captured = requests.snapshot
            XCTAssertEqual(captured.count, requestsPerOperation)
            let id = try XCTUnwrap(captured.first?.value(forHTTPHeaderField: correlationHeader))
            operationIds.append(try XCTUnwrap(UUID(uuidString: id)))
            XCTAssertTrue(captured.allSatisfy { $0.value(forHTTPHeaderField: correlationHeader) == id })
        }
        XCTAssertNotEqual(operationIds.first, operationIds.last)
        XCTAssertNil(MSALNativeAuthMFAManager.currentOperationCorrelationId)
        requests.withValue { $0.removeAll() }
        _ = try await client.checkForAuthentication(account: account, previousToken: nil, endpoint: account.endpoint)
        let directId = try XCTUnwrap(requests.snapshot.first?.value(forHTTPHeaderField: correlationHeader))
        let directUUID = try XCTUnwrap(UUID(uuidString: directId))
        XCTAssertFalse(operationIds.contains(directUUID))
    }

    func testLegacyPendingDiscovery_whenFirstDetailsExpire_shouldStopWithoutTryingOtherAccounts() async throws {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        account.secret = "JBSWY3DPEHPK3PXP"
        var other = account
        other.phoneAppDetailId = "other-registration"
        other.dosPreventer = "other-dos"
        let discovery = legacyPendingFixture(code: "1", account: account)
        let details = legacyExpiredDetailsFixture()
        let requests = MSALNativeAuthMFAMockState<[String]>([])
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
            let operation = request.value(forHTTPHeaderField: "x-ms-mac-action") ?? ""
            requests.withValue { $0.append(operation) }
            return operation == "PhoneAppCheckForAuthentication" ? discovery : details
        })
        let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account, other], activatedToken: token))
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: storage)

        let sessions = try await manager.pullPendingNotifications()

        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(requests.snapshot, ["PhoneAppCheckForAuthentication", "PhoneAppAuthentication"])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        do {
            _ = try await manager.handlePushNotification(payload: [
                "type": "auth", "guid": guid, "url": account.endpoint.absoluteString
            ])
            XCTFail("Push auth-details expiry must not be suppressed")
        } catch {
            XCTAssertEqual(
                (error as? MSALNativeAuthMFAError)?.reason,
                .expiredAuthenticationChallenge
            )
        }
    }

    func testLegacyPendingDiscovery_whenEquivalentQueriesReturnEmpty_shouldSkipDuplicates() async throws {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        var equivalent = account
        equivalent.phoneAppDetailId = "equivalent-registration"
        equivalent.activatedToken = "equivalent-account-token"
        var distinct = account
        distinct.phoneAppDetailId = "distinct-registration"
        distinct.activatedToken = "different-token"
        distinct.dosPreventer = "distinct-dos"
        let noDos = legacyPendingFixture(code: "100", account: account)
        let noDevice = legacyPendingFixture(code: "101", account: distinct)
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
            let count = requests.withValue { value in
                value.append(request)
                return value.count
            }
            return count == 1 ? noDos : noDevice
        })
        let storage = MSALNativeAuthMFAStorageMock(
            MSALNativeAuthMFAStoredState(
                accounts: [account, equivalent, distinct], activatedToken: token, previousToken: "global-previous"
            )
        )
        let manager = MSALNativeAuthMFAManager(sasClient: client, storage: storage)

        let sessions = try await manager.pullPendingNotifications()

        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(requests.snapshot.count, 2)
        XCTAssertTrue(requests.snapshot.allSatisfy {
            $0.value(forHTTPHeaderField: "x-ms-mac-action") == "PhoneAppCheckForAuthentication"
        })
        for request in requests.snapshot {
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let fields = try xml.child("request").child("phoneAppCheckForAuthenticationRequest")
            XCTAssertEqual(try fields.value("deviceToken"), token)
            XCTAssertEqual(try fields.value("previousDeviceToken"), "global-previous")
        }
        XCTAssertEqual(storage.state.snapshot.stored.accounts, [account, equivalent, distinct])
    }

    private func legacyPendingFixture(code: String, account: MSALNativeAuthMFAAccountRecord) -> Data {
        Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppCheckForAuthenticationResponse>
        <checkForAuthenticationResult>\(code)</checkForAuthenticationResult><padUrl>https://sas.microsoft.com/pad</padUrl>
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><groupKey>\(account.groupKey)</groupKey>
        <username>\(account.username)</username><oathCounter>7</oathCounter>
        </phoneAppCheckForAuthenticationResponse></response></pfpMessage>
        """.utf8)
    }

    private func legacyExpiredDetailsFixture() -> Data {
        Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppAuthenticationResponse>
        <guid>\(guid)</guid><dosPreventer>server-dos</dosPreventer><phoneAppInfo mode="standard">
        <phoneAppDetailId></phoneAppDetailId><username></username><groupKey></groupKey>
        <firstEntropyChallenge></firstEntropyChallenge><returnLocationData>no</returnLocationData><isSilent>no</isSilent>
        <tenantId></tenantId><azureObjectId></azureObjectId><replicationScope></replicationScope>
        </phoneAppInfo></phoneAppAuthenticationResponse></response></pfpMessage>
        """.utf8)
    }

    func testLegacyEnhancedPush_whenComplete_shouldProjectAndRespondWithoutFetchingChallenge() async throws {
        let account = try XCTUnwrap(self.account)
        let storage = try XCTUnwrap(self.storage)
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let response = legacyPhoneAppResponseFixture(resultElements: "<validationResult>6</validationResult>")
        let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
            requests.withValue { $0.append(request) }
            return response
        })
        let payload = try legacyEnhancedPayload()
        let projected = try XCTUnwrap(legacyEnhancedChallenge(client: client, payload: ["data": payload], accounts: [account]))
        XCTAssertEqual(projected.guid, guid)
        XCTAssertEqual(projected.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(projected.tenantId, account.tenantId)
        XCTAssertEqual(projected.objectId, account.objectId)
        XCTAssertEqual(projected.replicationScope, "push-scope")
        XCTAssertEqual(projected.routingHint, "push-route")
        XCTAssertEqual(projected.countryCode, "US")
        XCTAssertEqual(projected.dosPreventer, "push-dos")
        XCTAssertEqual(projected.expiresAt, Date(timeIntervalSince1970: 4_000_000_000))
        XCTAssertTrue(projected.requiresNumberMatching)
        XCTAssertTrue(projected.policySupported)
        XCTAssertNil(projected.serverContext)
        let manager = MSALNativeAuthMFAManager(
            sasClient: client, storage: storage, now: { Date(timeIntervalSince1970: 2_000_000_000) }
        )

        let sessions = try await manager.handlePushNotification(payload: ["data": payload])
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(session.registrationId, account.phoneAppDetailId)
        let repeated = try await manager.handlePushNotification(payload: payload)
        XCTAssertTrue(repeated.isEmpty)
        XCTAssertTrue(requests.snapshot.isEmpty)
        let decision = try await manager.respond(authSession: session, action: .approve(number: "42"))

        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(requests.snapshot.count, 1)
        let request = try XCTUnwrap(requests.snapshot.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppPinValidation")
        XCTAssertEqual(request.url?.absoluteString, "https://sas.microsoft.com/pad")
        let body = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
        let operation = try body.child("request").child("phoneAppPinValidationRequest")
        XCTAssertEqual(try operation.value("authenticate"), "yes")
        XCTAssertEqual(try operation.value("selectedEntropyNumber"), "42")
    }

    func testLegacyEnhancedPush_whenGroupAndHashMatch_shouldUseStoredIdentityAndBlankRoutingFallback() throws {
        var account = try XCTUnwrap(self.account)
        account.replicationScope = "stored-scope"
        account.routingHint = "stored-route"
        account.countryCode = "GB"
        let client = MSALNativeAuthSASLegacyClient()
        var payload = try legacyEnhancedPayload()
        payload.removeValue(forKey: "phoneAppDetailId")
        payload["groupKey"] = account.groupKey.uppercased()
        payload["userObjectId"] = "A83B6AF711EDF339CC1AEF28EE798C11206BABCE931921301DD2BD0F9F721426"
        for key in ["replicationScope", "routingHint", "countryCode", "dosPreventer"] {
            payload[key] = " "
        }

        let projected = try XCTUnwrap(legacyEnhancedChallenge(client: client, payload: payload, accounts: [account]))

        XCTAssertEqual(projected.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(projected.replicationScope, account.replicationScope)
        XCTAssertEqual(projected.routingHint, account.routingHint)
        XCTAssertEqual(projected.countryCode, account.countryCode)
        XCTAssertEqual(projected.dosPreventer, account.dosPreventer)
    }

    func testLegacyEnhancedPush_whenIncompleteOrUnmatched_shouldFetchChallenge() async throws {
        let account = try XCTUnwrap(self.account)
        var incomplete = try legacyEnhancedPayload()
        incomplete.removeValue(forKey: "pinRetries")
        var unmatched = try legacyEnhancedPayload()
        unmatched["phoneAppDetailId"] = "unknown-registration"
        unmatched.removeValue(forKey: "groupKey")
        let response = Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppAuthenticationResponse>
        <guid>\(guid)</guid><dosPreventer>server-dos</dosPreventer>
        <phoneAppInfo mode="standard"><firstEntropyChallenge>1</firstEntropyChallenge>
        <secondEntropyChallenge>2</secondEntropyChallenge><thirdEntropyChallenge>3</thirdEntropyChallenge>
        <returnLocationData>no</returnLocationData><isSilent>no</isSilent>
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><tenantId>\(account.tenantId)</tenantId>
        <azureObjectId>\(account.objectId)</azureObjectId><replicationScope>scope</replicationScope>
        </phoneAppInfo></phoneAppAuthenticationResponse></response></pfpMessage>
        """.utf8)
        for payload in [incomplete, unmatched] {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                return response
            })
            XCTAssertNil(try legacyEnhancedChallenge(client: client, payload: payload, accounts: [account]))
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
            let manager = MSALNativeAuthMFAManager(
                sasClient: client, storage: storage, now: { Date(timeIntervalSince1970: 2_000_000_000) }
            )

            let sessions = try await manager.handlePushNotification(payload: payload)

            XCTAssertEqual(sessions.count, 1)
            XCTAssertEqual(sessions.first?.registrationId, account.phoneAppDetailId)
            XCTAssertEqual(requests.snapshot.count, 1)
            XCTAssertEqual(requests.snapshot.first?.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppAuthentication")
        }
    }

    func testLegacyEnhancedPush_whenExpiredUnsupportedOrMalformed_shouldNotSubmitDecision() async throws {
        let account = try XCTUnwrap(self.account)
        let invalidFields: [(String, String, Failure)] = [
            ("expiration", "1", .completedSession), ("expiration", "invalid", .invalidResponse),
            ("mode", "unsupported", .unsupportedPolicy),
            ("returnLocationData", "true", .unsupportedPolicy), ("isAppLockRequired", "yes", .unsupportedPolicy),
            ("userCredentialPolicy", "not-json", .unsupportedPolicy), ("userObjectId", "not-a-hash", .invalidResponse),
            ("url", "https://untrusted.example/pad", .untrustedEndpoint)
        ]
        for (key, value, expected) in invalidFields {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                throw Failure.transportFailure
            })
            var payload = try legacyEnhancedPayload()
            payload[key] = value
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
            let manager = MSALNativeAuthMFAManager(
                sasClient: client, storage: storage, now: { Date(timeIntervalSince1970: 2_000_000_000) }
            )

            do {
                _ = try await manager.handlePushNotification(payload: payload)
                XCTFail("Expected rejection for \(key)")
            } catch {
                XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, expected)
            }
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
            XCTAssertTrue(requests.snapshot.isEmpty)
        }
    }

    private func legacyEnhancedPayload() throws -> [AnyHashable: Any] {
        let account = try XCTUnwrap(self.account)
        return [
            "type": "auth", "guid": guid, "url": "https://sas.microsoft.com/pad",
            "expiration": "4000000000", "phoneAppDetailId": account.phoneAppDetailId.uppercased(),
            "userObjectId": "a83b6af711edf339cc1aef28ee798c11206babce931921301dd2bd0f9f721426",
            "tenantId": account.tenantId, "groupKey": account.groupKey, "mode": "standard",
            "pinChangeRequired": "false", "userCanChangePin": "false", "pinRetries": "0",
            "fraudAllowed": "false", "fraudBlock": "false", "oathTokenEnabled": "false", "oathCounter": "7",
            "firstEntropyChallenge": "1", "secondEntropyChallenge": "2", "thirdEntropyChallenge": "3",
            "returnLocationData": "false", "isAppLockRequired": "false", "userCredentialPolicy": "",
            "replicationScope": "push-scope", "routingHint": "push-route", "countryCode": "US", "dosPreventer": "push-dos"
        ]
    }

    private func legacyEnhancedChallenge(
        client: MSALNativeAuthSASLegacyClient, payload: [AnyHashable: Any], accounts: [MSALNativeAuthMFAAccountRecord]
    ) throws -> MSALNativeAuthSASAuthenticationResult? {
        let parsed = try XCTUnwrap(MSALNativeAuthSASNotification.parse(payload, client: client))
        guard case .authentication(let guid, let endpoint, let fields) = parsed else {
            throw Failure.unexpectedNotification
        }
        return try client.authenticationChallenge(from: fields, guid: guid, accounts: accounts, endpoint: endpoint)
    }

    func testLegacyAuthenticationResult_whenAcknowledged_shouldSendApprovalOrDenialOnce() async throws {
        let account = try XCTUnwrap(self.account)
        let challenge = try makeChallenge()
        let response = legacyPhoneAppResponseFixture(
            resultElements: "<authenticationResultResult>1</authenticationResultResult>",
            responseName: "phoneAppAuthenticationResultResponse"
        )
        for (approved, expectedResult) in [(true, "1"), (false, "2")] {
            let transport = MSALNativeAuthMFAURLSessionMock()
            transport.state.withValue {
                $0.statusCode = 200
                $0.responseBody = response
            }
            let client = MSALNativeAuthSASLegacyClient(mockSession: transport)

            try await client.authenticationResult(
                challenge: challenge, token: token, account: account, approved: approved, endpoint: account.endpoint
            )

            let requests = transport.state.snapshot.requests
            XCTAssertEqual(requests.count, 1)
            let request = try XCTUnwrap(requests.first)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppAuthenticationResult")
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            XCTAssertEqual(xml.name, "pfpMessage")
            let envelope = try xml.child("request")
            XCTAssertEqual(envelope.children.count, 1)
            let operation = try envelope.child("phoneAppAuthenticationResultRequest")
            XCTAssertEqual(try operation.value("authenticationResult"), expectedResult)
            XCTAssertEqual(try operation.value("isAppLockUsed"), "no")
            XCTAssertEqual(try operation.child("phoneAppContext").value("guid"), challenge.guid)
            XCTAssertEqual(try operation.child("phoneAppContext").value("deviceToken"), token)
        }
    }

    func testLegacyAuthenticationResult_whenAcknowledgmentRejectedOrMalformed_shouldReportSpecificFailure() async throws {
        let account = try XCTUnwrap(self.account)
        let challenge = try makeChallenge()
        let cases: [(String, Failure)] = [
            ("<authenticationResultResult>2</authenticationResultResult>", .serviceFailure(operation: "PhoneAppAuthenticationResult", code: "2")),
            ("", .invalidResponse),
            ("<authenticationResultResult>invalid</authenticationResultResult>", .invalidResponse)
        ]
        for (elements, expected) in cases {
            let response = legacyPhoneAppResponseFixture(resultElements: elements, responseName: "phoneAppAuthenticationResultResponse")
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })

            let error = await captureMFAOperationError { [token] in
                try await client.authenticationResult(
                    challenge: challenge, token: token, account: account, approved: true, endpoint: account.endpoint
                )
            }

            XCTAssertEqual(error as? Failure, expected, elements)
        }
    }

    func testLegacyNumberMatching_whenRecognizedResult_shouldReturnDecisionWithOneRequest() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        for (code, expected) in [("6", MSALNativeAuthMFADecision.approved), ("7", .denied)] {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let response = legacyPhoneAppResponseFixture(resultElements: "<validationResult>\(code)</validationResult>")
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                return response
            })

            let decision = try await client.submitNumberMatchingResponse(
                challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
            )

            XCTAssertEqual(decision, expected)
            XCTAssertEqual(requests.snapshot.count, 1)
            let request = try XCTUnwrap(requests.snapshot.first)
            XCTAssertEqual(request.url, endpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppPinValidation")
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let operation = try xml.child("request").child("phoneAppPinValidationRequest")
            XCTAssertEqual(try xml.child("request").children.count, 1)
            XCTAssertEqual(try operation.value("authenticate"), "yes")
            XCTAssertEqual(try operation.value("selectedEntropyNumber"), "42")
            XCTAssertEqual(try operation.value("isAppLockUsed"), "no")
            XCTAssertEqual(try operation.value("completedInteractively"), "yes")
            XCTAssertEqual(try operation.child("pin").attributes["stored"], "no")
            XCTAssertEqual(try operation.child("phoneAppContext").value("guid"), challenge.guid)
            XCTAssertEqual(try operation.child("phoneAppContext").value("deviceToken"), token)
        }
    }

    func testLegacyNumberMatching_whenInvalidResultOrEnvelope_shouldThrowWithoutFallback() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let fixtures: [(Data, Failure)] = [
            (legacyPhoneAppResponseFixture(resultElements: "<validationResult>5</validationResult>"), .completedSession),
            (legacyPhoneAppResponseFixture(resultElements: "<validationResult>8</validationResult>"),
             .serviceFailure(operation: "PhoneAppPinValidation", code: "8")),
            (legacyPhoneAppResponseFixture(resultElements: "<validationResult>06</validationResult>"),
             .serviceFailure(operation: "PhoneAppPinValidation", code: "06")),
            (legacyPhoneAppResponseFixture(resultElements: "<validationResult>wrong</validationResult>"), .invalidResponse),
            (legacyPhoneAppResponseFixture(resultElements: "<validationResult></validationResult>"), .invalidResponse),
            (legacyPhoneAppResponseFixture(resultElements: "<validationResult>12345678901</validationResult>"), .invalidResponse),
            (legacyPhoneAppResponseFixture(resultElements: ""), .invalidResponse),
            (legacyPhoneAppResponseFixture(
                resultElements: "<validationResult>6</validationResult><validationResult>7</validationResult>"
            ), .invalidResponse),
            (legacyPhoneAppResponseFixture(resultElements: "<validationResult>7</validationResult>", disposition: "failure"),
             .serviceFailure(operation: "PhoneAppPinValidation", code: "Rejected")),
            (legacyPhoneAppResponseFixture(
                resultElements: "<validationResult>7</validationResult>", responseName: "phoneAppAuthenticationResultResponse"
            ), .invalidResponse),
            (Data("<pfpMessage>".utf8), .invalidResponse)
        ]
        for (response, expected) in fixtures {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                return response
            })
            do {
                let decision = try await client.submitNumberMatchingResponse(
                    challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
                )
                XCTFail("Expected an error, received \(decision)")
            } catch {
                XCTAssertEqual(error as? Failure, expected)
            }
            XCTAssertEqual(requests.snapshot.count, 1)
            XCTAssertEqual(requests.snapshot.first?.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppPinValidation")
        }
    }

    func testLegacyNumberMatching_whenURLLoadingFails_shouldMapErrorWithoutFallback() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let failures: [(URLError.Code, Failure)] = [(.timedOut, .transportTimedOut), (.cancelled, .transportFailure)]
        for (code, expectedReason) in failures {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                throw URLError(code)
            })
            do {
                let decision = try await client.submitNumberMatchingResponse(
                    challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
                )
                XCTFail("Expected an error, received \(decision)")
            } catch {
                XCTAssertEqual(error as? Failure, expectedReason)
            }
            XCTAssertEqual(requests.snapshot.count, 1)
            XCTAssertEqual(requests.snapshot.first?.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppPinValidation")
        }
    }

    private func legacyPhoneAppResponseFixture(
        resultElements: String,
        disposition: String = "success",
        responseName: String = "phoneAppPinValidationResponse"
    ) -> Data {
        Data("""
        <pfpMessage><response><status disposition="\(disposition)"/>
        <\(responseName)>\(resultElements)</\(responseName)></response></pfpMessage>
        """.utf8)
    }

    func testLegacyNotification_whenScenarioMissingOrEmpty_shouldRequireV2MarkerForTokenChange() throws {
        // Arrange
        let account = try legacyValidationAccount()
        let scenarios: [String?] = [nil, ""]
        let markers: [String?] = [nil, "", "V1", "unknown", "V2", "v2", "v2 "]
        for scenario in scenarios {
            for marker in markers {
                var payload = try legacyValidationPayload()
                payload["validationScenario"] = scenario
                payload["deviceTokenChangeVersion"] = marker

                // Act
                let notification = try legacyValidation(payload)

                // Assert
                if marker?.lowercased() == "v2" {
                    XCTAssertEqual(notification.scenario, .tokenChange)
                    XCTAssertNoThrow(try notification.validateTokenChange(for: account))
                } else {
                    XCTAssertNil(notification.scenario)
                    XCTAssertThrowsError(try notification.validateTokenChange(for: account)) {
                        XCTAssertEqual($0 as? Failure, .unexpectedNotification)
                    }
                }
            }
        }
    }

    func testLegacyNotification_whenExplicitScenario_shouldIgnoreMarkerAndMatchCaseInsensitively() throws {
        // Arrange
        for (scenario, expected) in [
            ("qRrEgIsTrAtIoN", MSALNativeAuthSASValidationScenario.enrollment),
            ("dEvIcEtOkEnChAnGeV2", .tokenChange)
        ] {
            for marker in ["V1", "V2"] {
                var payload = try legacyValidationPayload()
                payload["validationScenario"] = scenario
                payload["deviceTokenChangeVersion"] = marker

                // Act
                let notification = try legacyValidation(payload)

                // Assert
                XCTAssertEqual(notification.scenario, expected)
            }
        }
    }

    func testLegacyNotification_whenScenarioUnsupported_shouldRejectDespiteV2Marker() throws {
        for scenario in ["DeviceTokenChange", "DeviceTokenChangeV1", "SignIn", "unknown"] {
            // Arrange
            var payload = try legacyValidationPayload()
            payload["validationScenario"] = scenario
            payload["deviceTokenChangeVersion"] = "V2"

            // Act
            let result = Result { try legacyValidation(payload) }

            // Assert
            XCTAssertThrowsError(try result.get()) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
    }

    func testValidationNotification_whenTenantUUIDCasingDiffers_shouldStillRequireSameTenantAndCounter() throws {
        // Arrange
        let account = try legacyValidationAccount()
        var payload = try legacyValidationPayload()
        payload["tenantId"] = account.tenantId.uppercased()
        var invalidCounter = payload
        invalidCounter["oathCounter"] = "invalid"
        var differentTenant = payload
        differentTenant["tenantId"] = "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"

        // Act
        let matching = Result { try legacyValidation(payload).validateTokenChange(for: account) }
        let badCounter = Result { try legacyValidation(invalidCounter).validateTokenChange(for: account) }
        let wrongTenant = Result { try legacyValidation(differentTenant).validateTokenChange(for: account) }

        // Assert
        XCTAssertNoThrow(try matching.get())
        XCTAssertThrowsError(try badCounter.get()) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
        XCTAssertThrowsError(try wrongTenant.get()) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
    }

    func testLegacyNotification_whenRoutingPresent_shouldRequireExactCapturedTuple() throws {
        // Arrange
        var account = try legacyValidationAccount()
        account.replicationScope = "scope"
        account.routingHint = "route"
        account.countryCode = "US"
        var payload = try legacyValidationPayload()
        payload["replicationScope"] = account.replicationScope
        payload["routingHint"] = account.routingHint
        payload["countryCode"] = account.countryCode

        // Act
        let notification = try legacyValidation(["data": payload])

        // Assert
        XCTAssertEqual(notification.replicationScope, account.replicationScope)
        XCTAssertEqual(notification.routingHint, account.routingHint)
        XCTAssertEqual(notification.countryCode, account.countryCode)
        XCTAssertNoThrow(try notification.validateTokenChange(for: account))

        // Arrange
        for key in ["replicationScope", "routingHint", "countryCode"] {
            let exact = try XCTUnwrap(payload[key] as? String)
            let changedCase = key == "countryCode" ? exact.lowercased() : exact.uppercased()
            let values: [String?] = [nil, "", "other", changedCase]
            for value in values {
                var mismatched = payload
                mismatched[key] = value

                // Act
                let rejected = try legacyValidation(mismatched)

                // Assert
                XCTAssertThrowsError(try rejected.validateTokenChange(for: account)) {
                    XCTAssertEqual($0 as? Failure, .unexpectedNotification)
                }
            }
        }
    }

    func testLegacyNotification_whenCapturedRoutingEmpty_shouldAcceptOnlyOmittedOrEmptyRouting() throws {
        // Arrange
        let account = try legacyValidationAccount()
        let payload = try legacyValidationPayload()

        for key in ["replicationScope", "routingHint", "countryCode"] {
            var empty = payload
            empty[key] = ""
            var unexpected = payload
            unexpected[key] = "unexpected"

            // Act
            let omitted = try legacyValidation(payload)
            let blank = try legacyValidation(empty)
            let rejected = try legacyValidation(unexpected)

            // Assert
            XCTAssertNoThrow(try omitted.validateTokenChange(for: account))
            XCTAssertNoThrow(try blank.validateTokenChange(for: account))
            XCTAssertThrowsError(try rejected.validateTokenChange(for: account)) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
    }

    func testLegacyNotification_whenTokenChangeMetadataInvalid_shouldRejectValidation() throws {
        // Arrange
        let account = try legacyValidationAccount()
        let invalidFields: [(String, String?)] = [
            ("tenantId", nil), ("tenantId", "different-tenant"),
            ("oathCounter", nil), ("oathCounter", "invalid"), ("oathCounter", "-1"),
            ("validationScenario", "QrRegistration")
        ]
        for (key, value) in invalidFields {
            var payload = try legacyValidationPayload()
            payload[key] = value

            // Act
            let notification = try legacyValidation(payload)

            // Assert
            XCTAssertThrowsError(try notification.validateTokenChange(for: account)) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
    }

    private func legacyValidationAccount() throws -> MSALNativeAuthMFAAccountRecord {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        return account
    }

    private func legacyValidationPayload() throws -> [AnyHashable: Any] {
        let account = try legacyValidationAccount()
        return [
            "type": "validate", "guid": guid, "url": account.endpoint.absoluteString,
            "validationScenario": "DeviceTokenChangeV2", "oathCounter": "7", "tenantId": account.tenantId
        ]
    }

    private func legacyValidation(_ payload: [AnyHashable: Any]) throws -> MSALNativeAuthSASValidationNotification {
        let parsed = try MSALNativeAuthSASNotification.parse(payload, client: MSALNativeAuthSASLegacyClient())
        guard case .validation(let notification) = try XCTUnwrap(parsed) else {
            throw Failure.unexpectedNotification
        }
        return notification
    }

    func testLegacyValidationXML_whenGroupKeyPresentAbsentOrEmpty_shouldPreserveServerValue() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        for (element, expected) in [("<groupKey>server-group</groupKey>", "server-group"), ("", ""), ("<groupKey/>", "")] {
            let response = legacyValidationXMLFixture(groupElement: element)
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })
            let result = try await client.validateDeviceToken(guid: guid, token: token, endpoint: endpoint)
            XCTAssertEqual(result.groupKey, expected)
            XCTAssertEqual(result.accountName, "Server account")
            XCTAssertEqual(result.username, "")
            XCTAssertEqual(result.dosPreventer, "server-dos")
        }
    }

    func testLegacyValidationXML_whenAccountNameMissingOrEmpty_shouldRejectResponse() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        for nameElement in ["", "<accountName/>"] {
            let response = legacyValidationXMLFixture(groupElement: "", nameElement: nameElement)
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { _ in response })
            do {
                _ = try await client.validateDeviceToken(guid: guid, token: token, endpoint: endpoint)
                XCTFail("Enrollment requires a nonempty server account name")
            } catch {
                XCTAssertEqual(error as? Failure, .invalidResponse)
            }
        }
    }

    func testLegacyActivationXML_whenRoutingAbsentEmptyOrPresent_shouldPreserveOptionalMetadata() throws {
        for routing in ["", "<ReplicationScope/><RoutingHint/><CountryCode/>",
                        "<ReplicationScope>scope</ReplicationScope><RoutingHint>hint</RoutingHint><CountryCode>US</CountryCode>"] {
            // Arrange
            let xml = try MSALNativeAuthMFAXMLParser.parse(Data("""
            <ActivateNewResponse>
            <activationInfo><Username>user@example.test</Username><OathTokenSecretKey>\(ProofFixture.base32)</OathTokenSecretKey>
            <ConfirmationCode>confirmation</ConfirmationCode><TenantId>tenant</TenantId><AzureObjectId>object</AzureObjectId>
            \(routing)</activationInfo>
            </ActivateNewResponse>
            """.utf8))
            let hasRouting = routing.contains(">scope<")

            // Act
            let result = try MSALNativeAuthSASActivationResult(xml: xml)

            // Assert
            XCTAssertEqual(result.username, "user@example.test")
            XCTAssertEqual(result.secret, ProofFixture.base32)
            XCTAssertEqual(result.confirmationCode, "confirmation")
            XCTAssertEqual(result.tenantId, "tenant")
            XCTAssertEqual(result.objectId, "object")
            XCTAssertEqual(result.replicationScope, hasRouting ? "scope" : nil)
            XCTAssertEqual(result.routingHint, hasRouting ? "hint" : nil)
            XCTAssertEqual(result.countryCode, hasRouting ? "US" : nil)
        }
    }

    func testLegacyActivationXML_whenActivationInfoMissingOrDuplicated_shouldRejectResponse() throws {
        // Arrange
        let info = try MSALNativeAuthMFAXMLParser.parse(Data("""
        <activationInfo><Username>user@example.test</Username><OathTokenSecretKey>\(ProofFixture.base32)</OathTokenSecretKey>
        <ConfirmationCode>confirmation</ConfirmationCode><TenantId>tenant</TenantId><AzureObjectId>object</AzureObjectId></activationInfo>
        """.utf8))
        let cases: [[MSALNativeAuthMFAXMLElement]] = [[], [info, info]]
        for children in cases {
            let xml = MSALNativeAuthMFAXMLElement(name: "ActivateNewResponse", children: children)

            // Act
            let result = Result { try MSALNativeAuthSASActivationResult(xml: xml) }

            // Assert
            XCTAssertThrowsError(try result.get()) {
                XCTAssertEqual($0 as? Failure, .invalidResponse)
            }
        }
    }

    func testLegacyActivationXML_whenRequiredFieldMissingOrEmpty_shouldRejectResponse() {
        // Arrange
        let fields = ["Username", "OathTokenSecretKey", "ConfirmationCode", "TenantId", "AzureObjectId"]
        for missing in fields {
            for omit in [false, true] {
                let children = fields.compactMap { field -> MSALNativeAuthMFAXMLElement? in
                    if field == missing && omit { return nil }
                    let value = field == "OathTokenSecretKey" ? ProofFixture.base32 : "value"
                    return MSALNativeAuthMFAXMLElement(name: field, text: field == missing ? "" : value)
                }
                let info = MSALNativeAuthMFAXMLElement(name: "activationInfo", children: children)
                let xml = MSALNativeAuthMFAXMLElement(name: "ActivateNewResponse", children: [info])

                // Act
                let result = Result { try MSALNativeAuthSASActivationResult(xml: xml) }

                // Assert
                XCTAssertThrowsError(try result.get()) {
                    XCTAssertEqual($0 as? Failure, .invalidResponse)
                }
            }
        }
    }

    // swiftlint:disable:next function_body_length
    func testLegacyEnrollment_whenGroupKeyMissingOrEmpty_shouldPersistAndAllowPendingDiscovery() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "test-activation", activationURL: endpoint.absoluteString)
        let activationXML = try MSALNativeAuthMFAXMLParser.parse(Data("""
        <ActivateNewResponse>
        <activationInfo><Username>\(account.username)</Username><OathTokenSecretKey>\(ProofFixture.base32)</OathTokenSecretKey>
        <ConfirmationCode>confirmation</ConfirmationCode><TenantId>\(account.tenantId)</TenantId>
        <AzureObjectId>\(account.objectId)</AzureObjectId></activationInfo>
        </ActivateNewResponse>
        """.utf8))
        let activationResult = try MSALNativeAuthSASActivationResult(xml: activationXML)
        let notification = MSALNativeAuthSASNotification.validation(MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
        ))
        for groupElement in ["", "<groupKey/>"] {
            let validationXML = legacyValidationXMLFixture(groupElement: groupElement)
            let pendingXML = Data("""
            <pfpMessage><response><status disposition="success"/><phoneAppCheckForAuthenticationResponse>
            <checkForAuthenticationResult>1</checkForAuthenticationResult><padUrl>https://sas.microsoft.com/pad</padUrl>
            <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId>
            <username>\(account.username)</username><oathCounter>7</oathCounter>
            </phoneAppCheckForAuthenticationResponse></response></pfpMessage>
            """.utf8)
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                requests.withValue { $0.append(request) }
                switch request.value(forHTTPHeaderField: "x-ms-mac-action") {
                case "PhoneAppValidateDeviceToken": return validationXML
                case "PhoneAppCheckForAuthentication": return pendingXML
                default: throw Failure.invalidResponse
                }
            })
            let validation = try await client.validateDeviceToken(guid: guid, token: token, endpoint: endpoint)
            storage.state.withValue { $0.stored.accounts = [] }
            let sut = try makeManager()
            sas.state.withValue {
                $0.activation = .success(activationResult)
                $0.validation = .success(validation)
                $0.confirmation = .success(account.phoneAppDetailId)
                $0.notification = .success(notification)
                $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            }

            // Act
            _ = try await sut.registerAuthMethod(registrationParameters: activation)
            let stored = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
            let pending = try await client.checkForAuthentication(account: stored, previousToken: nil, endpoint: endpoint)

            // Assert
            XCTAssertEqual(stored.groupKey, "")
            XCTAssertEqual(stored.replicationScope, "")
            XCTAssertEqual(stored.routingHint, "")
            XCTAssertEqual(stored.countryCode, "")
            XCTAssertEqual(stored.username, account.username)
            XCTAssertEqual(stored.name, "Server account")
            XCTAssertEqual(stored.dosPreventer, "server-dos")
            XCTAssertEqual(pending?.groupKey, stored.groupKey)
            XCTAssertEqual(pending?.registrationId, stored.phoneAppDetailId)
            XCTAssertEqual(pending?.username, stored.username)
            XCTAssertEqual(requests.snapshot.map { $0.value(forHTTPHeaderField: "x-ms-mac-action") },
                           ["PhoneAppValidateDeviceToken", "PhoneAppCheckForAuthentication"])
            let request = try XCTUnwrap(requests.snapshot.last)
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
            let fields = try xml.child("request").child("phoneAppCheckForAuthenticationRequest")
            XCTAssertEqual(try fields.value("dosPreventer"), stored.dosPreventer)
            XCTAssertEqual(try fields.value("deviceToken"), stored.activatedToken)
        }
    }

    private func legacyValidationXMLFixture(
        groupElement: String, nameElement: String = "<accountName>Server account</accountName>"
    ) -> Data {
        Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppValidateDeviceTokenResponse>
        <username/>\(nameElement)\(groupElement)<dosPreventer>server-dos</dosPreventer>
        </phoneAppValidateDeviceTokenResponse></response></pfpMessage>
        """.utf8)
    }

    private func enhancedPushFields() -> [String: String] {
        [
            "type": "auth", "guid": guid, "url": "https://sas.microsoft.com/pad",
            "expiration": "4000000000", "userObjectId": "a83b6af711edf339cc1aef28ee798c11206babce931921301dd2bd0f9f721426",
            "phoneAppDetailId": "registration-one", "groupKey": "unit-test-group",
            "tenantId": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "mode": "standard", "pinChangeRequired": "false", "userCanChangePin": "false", "pinRetries": "0",
            "fraudAllowed": "false", "fraudBlock": "false", "oathTokenEnabled": "true", "oathCounter": "7",
            "firstEntropyChallenge": "", "secondEntropyChallenge": "", "thirdEntropyChallenge": "",
            "sasSessionId": "test-sas-session", "userCredentialPolicy": "", "returnLocationData": "false",
            "isAppLockRequired": "false", "isSilent": "false", "authDetails": "{}", "endpointMapVersion": "1",
            "replicationScope": "", "routingHint": "", "countryCode": "", "dosPreventer": ""
        ]
    }

    private func configureSerializedGraph(
        statusCode: Int,
        cancellationOrder: MSALNativeAuthMFAHttpCompletionMock.CancellationOrder,
        transportError: NSError? = nil,
        bypassErrorHandler: Bool = false
    ) throws -> MSALNativeAuthMFAHttpCompletionMock {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        self.account = account
        self.endpoint = account.endpoint
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [account] }

        let transport = MSALNativeAuthMFAHttpCompletionMock(
            statusCode: statusCode,
            cancellationOrder: cancellationOrder,
            transportError: transportError,
            bypassErrorHandler: bypassErrorHandler
        )
        let graph = try XCTUnwrap(self.graph)
        graph.state.withValue { $0.httpCompletion = transport }

        let provider = try XCTUnwrap(self.provider)
        let authority = try XCTUnwrap(URL(string: "https://login.microsoftonline.com/" + account.tenantId))
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: ["https://graph.microsoft.com/UserAuthenticationMethod.ReadWrite"],
            tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: authority, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        return transport
    }

    private func verifyAcceptedGraphDeletion(statusCode: Int) async throws {
        let transport = try configureSerializedGraph(statusCode: statusCode, cancellationOrder: .afterCompletion)
        let storage = try XCTUnwrap(self.storage)
        let provider = try XCTUnwrap(self.provider)
        let registrationId = try XCTUnwrap(self.account).phoneAppDetailId
        let sut = try makeManager()
        let session = try await issueSession(sut, guid: guid)

        let operation = Task {
            await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)
            }
        }
        let error = await operation.value
        let decisionError = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }

        XCTAssertTrue(operation.isCancelled)
        XCTAssertNil(error)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual((decisionError as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(transport.sendCount.snapshot, 1)
    }

    func testDeleteAuthMethod_whenCancelledDuringGraphSend_shouldCompleteCleanupAndInvalidateSession() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let challenge = try makeChallenge()
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        storage.state.withValue { $0.stored.previousToken = "previous-apns-token" }
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue {
            $0.result = .success(())
            $0.onSend = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let issuedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(issuedSessions.first)

        // Act
        let operation = Task {
            await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
            }
        }
        let deletionError = await operation.value
        let decisionError = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }

        // Assert
        XCTAssertNil(deletionError)
        XCTAssertEqual((decisionError as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(graph.state.snapshot.tokens.count, 1)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertNil(storage.state.snapshot.stored.activatedToken)
        XCTAssertNil(storage.state.snapshot.stored.previousToken)
        XCTAssertEqual(sas.state.snapshot.invalidatedEndpoints, [account.endpoint])
    }

    func testDeleteAuthMethod_whenReenrolledDuringTokenAcquisition_shouldRejectWithoutDeletingReplacement() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let parameters = graph.state.snapshot.parameters
        let tokenResult = MSALTokenProviderResult(
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        let sut = try makeManager()
        let replacementParameters = try configureReplacementEnrollment(sut, account: account)
        provider.state.withValue {
            $0.result = .success(tokenResult)
            $0.onAcquire = {
                _ = try await sut.registerAuthMethod(
                    registrationParameters: replacementParameters
                )
            }
        }
        graph.state.withValue { $0.result = .success(()) }

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
        XCTAssertEqual(provider.state.snapshot.requests.count, 1)
        XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId])
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.secret, "replacement-secret")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertTrue(sas.state.snapshot.invalidatedEndpoints.isEmpty)
    }

    func testEnhancedPush_whenComplete_shouldSuppressDuplicateAndRespondWithoutFetchingDetails() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        var challenge = try makeChallenge(requiresNumberMatching: true)
        challenge.expiresAt = Date(timeIntervalSince1970: 200)
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
            $0.enhancedChallenge = .success(challenge)
            $0.pin = .success(.approved)
        }
        let sut = try makeManager(now: { Date(timeIntervalSince1970: 100) })

        // Act
        let first = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(first.first)
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let decision = try await sut.respond(authSession: session, action: .approve(number: "42"))

        // Assert
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .enhancedAuthentication(guid, token, endpoint), .pin(guid, "42", serverContext)
        ])
    }

    func testEnhancedPush_whenIncomplete_shouldFetchDetails() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
            $0.enhancedChallenge = .success(nil)
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        // Act
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .enhancedAuthentication(guid, token, endpoint), .authentication(guid, token, nil, nil, endpoint)
        ])
    }

    func testEnhancedPush_whenExpiredAtOrBeforeNow_shouldNotFetchOrPersist() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        for expiration in [99.0, 100.0] {
            var challenge = try makeChallenge()
            challenge.expiresAt = Date(timeIntervalSince1970: expiration)
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "100"]))
                $0.enhancedChallenge = .success(challenge)
            }
            let sut = try makeManager(now: { Date(timeIntervalSince1970: 100) })

            // Act
            let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            // Assert
            XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            XCTAssertEqual(sas.state.snapshot.calls, [.enhancedAuthentication(guid, token, endpoint)])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        }
    }

    func testEnhancedPush_whenCachedSessionExpires_shouldRejectReuseAndDecisionWithoutSending() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let clock = MSALNativeAuthMFAMockState(Date(timeIntervalSince1970: 99))
        var challenge = try makeChallenge()
        challenge.expiresAt = Date(timeIntervalSince1970: 100)
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "100"]))
            $0.enhancedChallenge = .success(challenge)
        }
        let sut = try makeManager(now: { clock.snapshot })
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(sessions.first)
        clock.withValue { $0 = Date(timeIntervalSince1970: 100) }

        // Act
        let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let decision = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }

        // Assert
        XCTAssertTrue((duplicate as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertTrue((decision as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertEqual(sas.state.snapshot.calls, [.enhancedAuthentication(guid, token, endpoint)])
    }

    func testEnhancedPush_whenPolicyOrIdentityRejected_shouldNotDowngradeToFetch() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let endpoint = try XCTUnwrap(self.endpoint)
        let cases: [(Result<MSALNativeAuthSASAuthenticationResult?, Error>, Failure)] = [
            (.failure(Failure.unsupportedPolicy), .unsupportedPolicy),
            (.success(try makeChallenge(policySupported: false)), .unsupportedPolicy),
            (.success(try makeChallenge(tenantId: "wrong-tenant")), .unknownAccount)
        ]
        for (projection, expected) in cases {
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
                $0.enhancedChallenge = projection
            }
            let sut = try makeManager()

            // Act
            let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            // Assert
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, expected)
            XCTAssertEqual(sas.state.snapshot.calls, [.enhancedAuthentication(guid, token, endpoint)])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        }
    }

    func testEnhancedPush_whenFetchRacesPush_shouldRejectConflictingPolicyAndPreserveIssuedContext() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let fetched = try makeChallenge(requiresNumberMatching: true)
        let enhanced = try makeChallenge()
        let nestedSession = MSALNativeAuthMFAMockState<MSALNativeAuthMFAAuthSession?>(nil)
        let sut = try makeManager()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(fetched)]
            $0.enhancedChallenge = .success(enhanced)
            $0.onAuthentication = {
                sas.state.withValue {
                    $0.onAuthentication = nil
                    $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
                }
                let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
                nestedSession.withValue { $0 = sessions.first }
            }
        }

        // Act
        let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertTrue(duplicate.isEmpty)
        XCTAssertFalse(try XCTUnwrap(nestedSession.snapshot).requiresNumberMatching)
    }

    func testEnhancedPush_whenManagerRecreated_shouldReprojectRatherThanReuseOldObject() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
            $0.enhancedChallenge = .success(challenge)
        }
        let firstManager = try makeManager()
        let first = try await firstManager.handlePushNotification(payload: sas.notificationPayload())
        let oldSession = try XCTUnwrap(first.first)
        let secondManager = try makeManager()

        // Act
        let second = try await secondManager.handlePushNotification(payload: sas.notificationPayload())

        let error = await captureMFAOperationError { try await secondManager.respond(authSession: oldSession, action: .deny) }

        // Assert
        XCTAssertFalse(second.first === oldSession)
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .enhancedAuthentication = $0 { return true }
            return false
        }.count, 2)
    }

    func testEnhancedPush_whenRegistrationReplaced_shouldDiscardPreviouslyIssuedSession() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let parameters = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        let guid = self.guid
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
            $0.enhancedChallenge = .success(challenge)
        }
        let sut = try makeManager()
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let oldSession = try XCTUnwrap(sessions.first)
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: "replacement-secret", confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name, groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            )))
            $0.onActivate = { _ = try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        }

        // Act
        _ = try await sut.registerAuthMethod(registrationParameters: parameters)

        let error = await captureMFAOperationError { try await sut.respond(authSession: oldSession, action: .deny) }
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
        }
        let replacement = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let currentSession = try XCTUnwrap(replacement.first)
        let oldIsActive = await sut.isActiveSession(oldSession)
        let currentIsActive = await sut.isActiveSession(currentSession)

        // Assert
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(currentSession.guid, oldSession.guid)
        XCTAssertFalse(oldIsActive)
        XCTAssertTrue(currentIsActive)
        XCTAssertFalse(sas.state.snapshot.calls.contains { if case .decision = $0 { return true }; return false })
    }

    private struct AppLockVerifier: MSALNativeAuthMFAAppLockVerifying {
        let verify: @Sendable (MSALNativeAuthMFAAuthSession) async throws -> Void

        func verifyAppLock(for session: MSALNativeAuthMFAAuthSession) async throws {
            try await verify(session)
        }
    }

    func testAppLock_whenRequiredByPushOrFetch_shouldVerifyBeforeSendingLegacyApproval() async throws {
        let account = try XCTUnwrap(self.account)
        for enhanced in [false, true] {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let details = legacyChallengeMetadataFixture(account: account, appLock: "yes")
            let approval = enhanced
                ? legacyPhoneAppResponseFixture(resultElements: "<validationResult>6</validationResult>")
                : legacyPhoneAppResponseFixture(
                    resultElements: "<authenticationResultResult>1</authenticationResultResult>",
                    responseName: "phoneAppAuthenticationResultResponse"
                )
            let client = MSALNativeAuthSASLegacyClient(respondToRequest: { request in
                if request.value(forHTTPHeaderField: "x-ms-mac-action") == "PhoneAppAuthentication" { return details }
                requests.withValue { $0.append(request) }
                return approval
            })
            let manager = MSALNativeAuthMFAManager(sasClient: client, storage: try XCTUnwrap(storage))
            var payload = try legacyEnhancedPayload()
            if enhanced {
                payload["isAppLockRequired"] = "true"
            } else {
                payload["expiration"] = nil
                payload["isAppLockRequired"] = nil
            }
            let sessions = try await manager.handlePushNotification(payload: payload)
            let session = try XCTUnwrap(sessions.first)
            XCTAssertTrue(session.requiresAppLock)
            let action = MSALNativeAuthMFAAction.approve(number: enhanced ? "42" : nil)
            let missing = await captureMFAOperationError { try await manager.respond(authSession: session, action: action) }
            XCTAssertEqual((missing as? MSALNativeAuthMFAError)?.reason, .appLockVerificationRequired)
            XCTAssertTrue(requests.snapshot.isEmpty)
            let verificationCount = MSALNativeAuthMFAMockState(0)
            let verifier = AppLockVerifier { issued in
                verificationCount.withValue { $0 += 1 }
                XCTAssertTrue(issued === session)
                XCTAssertTrue(requests.snapshot.isEmpty)
            }

            let result = try await manager.respond(authSession: session, action: action, appLock: .init(verifier: verifier))

            XCTAssertEqual(verificationCount.snapshot, 1)
            XCTAssertEqual(result, .approved)
            XCTAssertEqual(requests.snapshot.count, 1)
            let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(requests.snapshot.first?.httpBody))
            let operation = try xml.child("request").child(enhanced ? "phoneAppPinValidationRequest" : "phoneAppAuthenticationResultRequest")
            XCTAssertEqual(try operation.value("isAppLockUsed"), "yes")
            if enhanced { XCTAssertEqual(try operation.value("authenticate"), "yes") }
        }
    }

    func testHandlePushNotification_whenAlreadyPolled_shouldSuppressPushButAllowRediscovery() async throws {
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let manager = try makeManager()
        let challenge = try makeChallenge()
        let pending = try makePendingAuthentication()
        sas.state.withValue {
            $0.discoveries = [.success(pending), .success(pending)]
            $0.authentications = [.success(challenge)]
            $0.decision = .success(())
        }
        let polled = try await manager.pullPendingNotifications()
        let original = try XCTUnwrap(polled.first)
        XCTAssertFalse(original.requiresAppLock)
        sas.state.withValue { $0.calls = [] }

        let sessions = try await manager.handlePushNotification(payload: [
            "type": "auth", "url": account.endpoint.absoluteString, "guid": guid
        ])

        XCTAssertTrue(sessions.isEmpty)
        let rediscovered = try await manager.pullPendingNotifications()
        XCTAssertTrue(rediscovered.first === original)
        XCTAssertEqual(sas.state.snapshot.calls, [.discover(account.phoneAppDetailId, nil, account.endpoint)])
        let result = try await manager.respond(authSession: original, action: .approve(number: nil))
        XCTAssertEqual(result, .approved)
        XCTAssertEqual(sas.state.snapshot.appLockEvidence, [.notUsed])
    }

    func testAppLock_whenLocalVerifierReentersThenFails_shouldAllowExplicitDenialOnlyAfterRelease() async throws {
        let sas = try XCTUnwrap(self.sas)
        let manager = try makeManager()
        let session = try await issueSession(manager, guid: guid)
        sas.state.withValue { $0.decision = .success(()) }
        let verifier = AppLockVerifier { issued in
            let nested = await captureMFAOperationError { try await manager.respond(authSession: issued, action: .deny) }
            XCTAssertEqual((nested as? MSALNativeAuthMFAError)?.reason, .completedSession)
            throw NSError(domain: "private-verifier-data", code: 1)
        }
        let config = MSALNativeAuthMFAAppLockConfiguration(requiresAppLock: true, verifier: verifier)

        let error = await captureMFAOperationError {
            try await manager.respond(authSession: session, action: .approve(number: nil), appLock: config)
        }

        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertEqual(failure.reason, .appLockVerificationFailed)
        XCTAssertFalse(failure.errorDescription?.contains("private-verifier-data") == true)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
        let denied = try await manager.respond(authSession: session, action: .deny, appLock: config)
        XCTAssertEqual(denied, .denied)
        XCTAssertEqual(sas.state.snapshot.appLockEvidence, [.notUsed])
    }

    func testAppLock_whenVerificationSucceedsAtExpiration_shouldRejectApprovalWithoutSending() async throws {
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let expiration = 100
        let deadline = Date(timeIntervalSince1970: TimeInterval(expiration))
        let clock = MSALNativeAuthMFAMockState(deadline.addingTimeInterval(-1))
        var challenge = try makeChallenge()
        challenge.expiresAt = deadline
        challenge.requiresAppLock = true
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": String(expiration)]))
            $0.enhancedChallenge = .success(challenge)
        }
        let manager = try makeManager(now: { clock.snapshot })
        let sessions = try await manager.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(sessions.first)
        let verifier = AppLockVerifier { _ in clock.withValue { $0 = deadline } }

        let error = await captureMFAOperationError {
            try await manager.respond(authSession: session, action: .approve(number: nil), appLock: .init(verifier: verifier))
        }

        XCTAssertEqual(clock.snapshot, deadline)
        XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertEqual(sas.state.snapshot.calls, [.enhancedAuthentication(guid, token, endpoint)])
    }

    func testAppLock_whenCancelledDuringVerification_shouldNotSubmitOrCompleteSession() async throws {
        let sas = try XCTUnwrap(self.sas)
        let manager = try makeManager()
        let session = try await issueSession(manager, guid: guid)
        sas.state.withValue { $0.decision = .success(()) }
        let verifier = AppLockVerifier { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task {
            try await manager.respond(
                authSession: session, action: .approve(number: nil), appLock: .init(requiresAppLock: true, verifier: verifier)
            )
        }

        let error = await captureMFAOperationError { try await task.value }

        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
        let result = try await manager.respond(authSession: session, action: .deny)
        XCTAssertEqual(result, .denied)
    }

    func testAppLock_whenReenrolledDuringVerification_shouldRejectStaleApproval() async throws {
        let manager = try makeManager()
        let session = try await issueSession(manager, guid: guid)
        let parameters = try configureReplacementEnrollment(manager, account: XCTUnwrap(account))
        let verifier = AppLockVerifier { _ in
            _ = try await manager.registerAuthMethod(registrationParameters: parameters)
        }

        let error = await captureMFAOperationError {
            try await manager.respond(
                authSession: session, action: .approve(number: nil), appLock: .init(requiresAppLock: true, verifier: verifier)
            )
        }

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertTrue(try XCTUnwrap(sas).state.snapshot.appLockEvidence.isEmpty)
    }

    func testEEIDAppLock_whenRequired_shouldRejectMissingEvidenceBeforeSendingVerifiedApproval() async throws {
        let transport = MSALNativeAuthMFAURLSessionMock()
        let client = eeidClient(transport)
        transport.state.withValue {
            $0.respondToRequest = { request in
                try EEIDFixture.response(request, fields: "<validationResult>6</validationResult>")
            }
        }
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: EEIDFixture.mac))
        var payload = eeidEnhancedPush()
        payload["isAppLockRequired"] = "true"

        let challenge = try XCTUnwrap(client.authenticationChallenge(from: payload, guid: guid, accounts: [account], endpoint: endpoint))
        let token = self.token
        let error = await captureMFAOperationError {
            try await client.submitNumberMatchingResponse(
                challenge: challenge,
                token: token,
                account: account,
                number: "11",
                endpoint: endpoint
            )
        }
        XCTAssertEqual(error as? Failure, .appLockVerificationRequired)
        XCTAssertTrue(transport.state.snapshot.requests.isEmpty)

        let verified = MSALNativeAuthMFAAppLockEvidence.verified(guid: guid, registrationId: challenge.registrationId)
        let decision = try await client.submitNumberMatchingResponse(
            challenge: challenge,
            token: token,
            account: account,
            number: "11",
            endpoint: endpoint,
            appLockEvidence: verified
        )

        XCTAssertEqual(decision, .approved)
        let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(transport.state.snapshot.requests.first?.httpBody))
        let fields = try xml.child("request").child("phoneAppPinValidationRequest")
        XCTAssertEqual(try fields.value("isAppLockUsed"), "yes")
    }

    func testAppLock_whenEvidenceMissingOrUnbound_shouldFailClosed() throws {
        var challenge = try makeChallenge()
        challenge.requiresAppLock = true
        let verified = MSALNativeAuthMFAAppLockEvidence.verified(guid: guid, registrationId: challenge.registrationId)
        XCTAssertThrowsError(try verified.validatedUsage(for: challenge, approving: false))
        XCTAssertThrowsError(try verified.validatedUsage(for: makeChallenge(guid: UUID().uuidString), approving: true))
        XCTAssertThrowsError(try MSALNativeAuthMFAAppLockEvidence.notUsed.validatedUsage(for: challenge, approving: true))
    }

    private func issueSession(
        _ manager: MSALNativeAuthMFAManager,
        guid: String
    ) async throws -> MSALNativeAuthMFAAuthSession {
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let challenge = try makeChallenge(guid: guid)
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let sessions = try await manager.handlePushNotification(payload: sas.notificationPayload())
        return try XCTUnwrap(sessions.first)
    }


    func testPullPendingNotifications_whenMatchedAccountEnrolledDuringDiscovery_shouldRejectStaleResult() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        let matchedAccount = second
        let pending = MSALNativeAuthSASPendingAuthentication(
            guid: guid, registrationId: matchedAccount.phoneAppDetailId, groupKey: matchedAccount.groupKey,
            endpoint: matchedAccount.endpoint, username: matchedAccount.username, counter: 7
        )
        let challenge = MSALNativeAuthSASAuthenticationResult(
            guid: guid, registrationId: matchedAccount.phoneAppDetailId, tenantId: matchedAccount.tenantId,
            objectId: matchedAccount.objectId, replicationScope: "", routingHint: "", countryCode: "",
            dosPreventer: "", requiresNumberMatching: false, policySupported: true, serverContext: serverContext
        )
        defer { sas.state.withValue { $0.onCheckForAuthentication = nil } }

        for alreadyRegistered in [true, false] {
            storage.state.withValue { $0.stored.accounts = alreadyRegistered ? [account, matchedAccount] : [account] }
            let sut = try makeManager()
            let replacementParameters = try configureReplacementEnrollment(sut, account: matchedAccount)
            sas.state.withValue {
                $0.pendingQueryAccounts = []
                $0.authenticationAccounts = []
                $0.discoveries = [.success(pending)]
                $0.authentications = [.success(challenge)]
                $0.onCheckForAuthentication = {
                    _ = try await sut.registerAuthMethod(
                        registrationParameters: replacementParameters
                    )
                }
            }

            // Act
            let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }

            // Assert
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
            XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts, [account])
            XCTAssertTrue(sas.state.snapshot.discoveries.isEmpty)
            XCTAssertEqual(sas.state.snapshot.authentications.count, 1)
            XCTAssertTrue(sas.state.snapshot.authenticationAccounts.isEmpty)
            XCTAssertEqual(
                storage.state.snapshot.stored.accounts.first { $0.phoneAppDetailId == matchedAccount.phoneAppDetailId }?.secret,
                "replacement-secret"
            )
        }
    }

    func testPullPendingNotifications_whenCrossAccountResultHasNoGeneration_shouldRequireStoredAccount() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        let pending = MSALNativeAuthSASPendingAuthentication(
            guid: guid, registrationId: second.phoneAppDetailId, groupKey: second.groupKey,
            endpoint: second.endpoint, username: second.username, counter: 7
        )
        let challenge = MSALNativeAuthSASAuthenticationResult(
            guid: guid, registrationId: second.phoneAppDetailId, tenantId: second.tenantId,
            objectId: second.objectId, replicationScope: "", routingHint: "", countryCode: "",
            dosPreventer: "", requiresNumberMatching: false, policySupported: true, serverContext: serverContext
        )

        for alreadyRegistered in [true, false] {
            storage.state.withValue { $0.stored.accounts = alreadyRegistered ? [account, second] : [account] }
            let sut = try makeManager()
            sas.state.withValue {
                $0.pendingQueryAccounts = []
                $0.authenticationAccounts = []
                $0.discoveries = [.success(pending)]
                $0.authentications = [.success(challenge)]
            }

            if alreadyRegistered {
                let sessions = try await sut.pullPendingNotifications()
                XCTAssertEqual(sessions.map(\.registrationId), [second.phoneAppDetailId])
                XCTAssertEqual(sas.state.snapshot.authenticationAccounts, [second])
                XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)
            } else {
                let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }
                XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
                XCTAssertTrue(sas.state.snapshot.authenticationAccounts.isEmpty)
                XCTAssertEqual(sas.state.snapshot.authentications.count, 1)
            }
            XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts, [account])
            XCTAssertTrue(sas.state.snapshot.discoveries.isEmpty)
        }
    }

    func testPullPendingNotifications_whenLaterAccountReplacedDuringEarlierResolution_shouldRejectStaleSnapshot() async throws {
        try await assertPollingRejectsReplacement(duringFirstResolution: true)
    }

    func testPullPendingNotifications_whenAccountReplacedDuringItsResolution_shouldRejectBeforeGroupingOrDiscovery() async throws {
        try await assertPollingRejectsReplacement(duringFirstResolution: false)
    }

    func testSessionProcessing_whenKnownDeadlinesElapse_shouldReleaseContextsButRetainUnknownExpiry() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let pastId = "22222222-2222-3333-4444-555555555555"
        let boundaryId = "33333333-2222-3333-4444-555555555555"
        let futureId = "55555555-2222-3333-4444-555555555555"
        var past = try makeChallenge(guid: pastId)
        past.expiresAt = Date(timeIntervalSince1970: 99)
        var boundary = try makeChallenge(guid: boundaryId)
        boundary.expiresAt = Date(timeIntervalSince1970: 100)
        var future = try makeChallenge(guid: futureId)
        future.expiresAt = Date(timeIntervalSince1970: 101)
        let unknown = try makeChallenge()

        for cleanupViaPolling in [false, true] {
            let clock = MSALNativeAuthMFAMockState(Date(timeIntervalSince1970: 50))
            let sut = try makeManager(now: { clock.snapshot })
            sas.state.withValue {
                $0.authentications = [.success(past), .success(boundary), .success(future), .success(unknown)]
                $0.notification = .success(.authentication(guid: pastId, endpoint: endpoint))
            }

            // Act
            var pastSession = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
            weak var retainedPast = pastSession
            pastSession = nil
            sas.state.withValue { $0.notification = .success(.authentication(guid: boundaryId, endpoint: endpoint)) }
            var boundarySession = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
            weak var retainedBoundary = boundarySession
            boundarySession = nil
            sas.state.withValue { $0.notification = .success(.authentication(guid: futureId, endpoint: endpoint)) }
            var futureSession = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
            weak var retainedFuture = futureSession
            futureSession = nil
            sas.state.withValue { $0.notification = .success(.authentication(guid: guid, endpoint: endpoint)) }
            var unknownSession = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
            weak var retainedUnknown = unknownSession
            unknownSession = nil

            // Assert
            XCTAssertNotNil(retainedPast)
            XCTAssertNotNil(retainedBoundary)
            XCTAssertNotNil(retainedFuture)
            XCTAssertNotNil(retainedUnknown)

            // Arrange
            let savesBeforeCleanup = storage.state.snapshot.saveAttempts.count

            clock.withValue { $0 = Date(timeIntervalSince1970: 100) }
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(nil)
                $0.discoveries = [.success(nil)]
            }

            // Act
            let result: [MSALNativeAuthMFAAuthSession]
            if cleanupViaPolling {
                result = try await sut.pullPendingNotifications()
            } else {
                result = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }

            // Assert
            if cleanupViaPolling {
                XCTAssertEqual(sas.state.snapshot.calls, [.discover(account.phoneAppDetailId, nil, endpoint)])
            } else {
                XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
            }
            XCTAssertTrue(result.isEmpty)
            XCTAssertNil(retainedPast)
            XCTAssertNil(retainedBoundary)
            XCTAssertNotNil(retainedFuture)
            XCTAssertNotNil(retainedUnknown)
            XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeCleanup)

            // Arrange
            sas.state.withValue { $0.notification = .success(.authentication(guid: guid, endpoint: endpoint)) }

            // Act
            let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())

            // Assert
            XCTAssertTrue(duplicate.isEmpty)
            XCTAssertNotNil(retainedUnknown)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)

            // Arrange
            var refreshed = past
            refreshed.expiresAt = Date(timeIntervalSince1970: 200)
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: pastId, endpoint: endpoint))
                $0.authentications = [.success(refreshed)]
            }

            // Act
            let fetchedAgain = try await sut.handlePushNotification(payload: sas.notificationPayload())

            // Assert
            XCTAssertEqual(fetchedAgain.first?.guid, pastId)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)
        }
    }

    func testRegisterAuthMethod_whenReplacementSaveFails_shouldInvalidateIssuedSessionAndRejectOldAccountLookups() async throws {
        // Arrange
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let sut = try makeManager()
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }

        // Act
        var issued = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
        weak var retainedSession = issued
        issued = nil

        // Assert
        XCTAssertNotNil(retainedSession)

        // Arrange
        let originalAccount = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
        let replacementParameters = try configureReplacementEnrollment(sut, account: account)
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }

        // Act
        let enrollmentError = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: replacementParameters)
        }

        // Assert
        XCTAssertEqual((enrollmentError as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertNil(retainedSession)
        XCTAssertEqual(storage.state.snapshot.stored.accounts, [originalAccount])
        XCTAssertEqual(storage.state.snapshot.saveAttempts.last?.accounts.first?.secret, "replacement-secret")

        // Act
        let registrations = try await sut.registeredAuthMethods()

        // Assert
        XCTAssertTrue(registrations.isEmpty)

        for lookupId in [guid, "44444444-2222-3333-4444-555555555555"] {
            // Arrange
            let staleChallenge = try makeChallenge(guid: lookupId)
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: lookupId, endpoint: endpoint))
                $0.authentications = [.success(staleChallenge)]
            }

            // Act
            let lookupError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            // Assert
            XCTAssertEqual((lookupError as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)
        }

        // Arrange
        sas.state.withValue { $0.calls = [] }

        // Act
        let pending = try await sut.pullPendingNotifications()

        // Assert
        XCTAssertTrue(pending.isEmpty)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)

        // Arrange
        storage.state.withValue { $0.saveError = nil }
        let retryParameters = try configureReplacementEnrollment(sut, account: account)

        // Act
        let replacement = try await sut.registerAuthMethod(
            registrationParameters: retryParameters
        )

        // Assert
        XCTAssertEqual(replacement.registrationId, account.phoneAppDetailId)

        // Arrange
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }

        // Act
        let recovered = try await sut.handlePushNotification(payload: sas.notificationPayload())

        // Assert
        XCTAssertEqual(recovered.first?.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.secret, "replacement-secret")
    }

    private func assertPollingRejectsReplacement(duringFirstResolution: Bool) async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        let suspendedId = duringFirstResolution ? account.phoneAppDetailId : second.phoneAppDetailId
        defer {
            sas.state.withValue {
                $0.onResolveEndpoint = nil
                $0.onActivate = nil
            }
        }

        for shareQueries in [false, true] {
            second.dosPreventer = shareQueries ? account.dosPreventer : "different-proof"
            let replacedAccount = second
            storage.state.withValue { $0.stored.accounts = [account, replacedAccount] }
            let sut = try makeManager()
            let replacementParameters = try configureReplacementEnrollment(sut, account: replacedAccount)
            sas.state.withValue {
                $0.calls = []
                $0.resolvedAccounts = []
                $0.pendingQueryAccounts = []
                $0.discoveries = [.success(nil), .success(nil)]
                $0.onResolveEndpoint = { resolvingAccount in
                    if resolvingAccount.phoneAppDetailId == suspendedId {
                        _ = try await sut.registerAuthMethod(
                            registrationParameters: replacementParameters
                        )
                    }
                }
            }

            let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }

            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
            let expectedResolved = duringFirstResolution ? [account] : [account, replacedAccount]
            XCTAssertEqual(sas.state.snapshot.resolvedAccounts, expectedResolved)
            XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts, [account])
            XCTAssertEqual(sas.state.snapshot.discoveries.count, 1)
            XCTAssertEqual(
                storage.state.snapshot.stored.accounts.first { $0.phoneAppDetailId == replacedAccount.phoneAppDetailId }?.secret,
                "replacement-secret"
            )
        }
    }

    private func configureReplacementEnrollment(
        _ manager: MSALNativeAuthMFAManager,
        account: MSALNativeAuthMFAAccountRecord
    ) throws -> MSALNativeAuthMFARegistrationParameters {
        let sas = try XCTUnwrap(self.sas)
        sas.state.withValue {
            $0.activation = .success(MSALNativeAuthSASActivationResult(
                username: account.username, secret: "replacement-secret", confirmationCode: "replacement-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
            ))
            $0.validation = .success(MSALNativeAuthSASValidationResult(
                username: account.username, accountName: account.name,
                groupKey: account.groupKey, dosPreventer: account.dosPreventer
            ))
            $0.confirmation = .success(account.phoneAppDetailId)
            $0.notification = .success(.validation(MSALNativeAuthSASValidationNotification(
                guid: guid, endpoint: account.endpoint, scenario: .enrollment, counter: 7, tenantId: account.tenantId
            )))
            $0.onActivate = { _ = try await manager.handlePushNotification(payload: sas.notificationPayload()) }
        }
        return MSALNativeAuthMFARegistrationParameters(activationCode: "replacement", activationURL: account.endpoint.absoluteString)
    }


    private func makeManager(
        waitForEnrollmentValidationGracePeriod: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(1))
        },
        onValidationWaitStarted: (@Sendable () -> Void)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws -> MSALNativeAuthMFAManager {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let device = try XCTUnwrap(self.device)
        return MSALNativeAuthMFAManager(
            sasClient: sas, storage: storage,
            deviceNameProvider: {
                device.withValue { value in
                    value.calls += 1
                    return value.name
                }
            },
            waitForEnrollmentValidationGracePeriod: waitForEnrollmentValidationGracePeriod,
            onValidationWaitStarted: onValidationWaitStarted,
            deletionOperationFactory: { try graph.operation(account: $0, correlationId: $1) },
            now: now
        )
    }

    private func makeChallenge(
        guid: String? = nil,
        tenantId: String? = nil,
        requiresNumberMatching: Bool = false,
        policySupported: Bool = true
    ) throws -> MSALNativeAuthSASAuthenticationResult {
        let account = try XCTUnwrap(self.account)
        return MSALNativeAuthSASAuthenticationResult(
            guid: guid ?? self.guid, registrationId: account.phoneAppDetailId, tenantId: tenantId ?? account.tenantId,
            objectId: account.objectId, replicationScope: "test-scope", routingHint: "test-route", countryCode: "US",
            dosPreventer: "updated-test-dos", requiresNumberMatching: requiresNumberMatching,
            policySupported: policySupported, serverContext: serverContext
        )
    }
}

// MARK: - Manual Entra enrollment through the legacy SAS transport

extension MSALNativeAuthMFAManagerTests {
    private enum ManualEnrollment {
        static let activationURL = "https://sas.microsoft.com/PfPaWs.asmx"
        static let activationCode = "test-activation"
        static let activate = "http://www.phonefactor.com/PfPaWs/ActivateNew"
        static let confirm = "http://www.phonefactor.com/PfPaWs/ConfirmActivation"
        static let validate = "PhoneAppValidateDeviceToken"
        static let confirmationCode = "test-confirmation"
        static let incorrectCodeError = "15"
    }

    private func stubSuccessfulManualEnrollment(
        session: MSALNativeAuthMFAURLSessionMock,
        sut: MSALNativeAuthMFAManager,
        storage: MSALNativeAuthMFAStorageMock,
        account: MSALNativeAuthMFAAccountRecord
    ) {
        let validationResponse = legacyValidationXMLFixture(groupElement: "<groupKey>\(account.groupKey)</groupKey>")
        session.state.withValue {
            $0.statusCode = 200
            $0.respondToRequest = { [guid, token] request in
                let xml = try MSALNativeAuthMFAXMLParser.parse(XCTUnwrap(request.httpBody))
                switch request.value(forHTTPHeaderField: "SOAPAction") {
                case ManualEnrollment.activate:
                    let params = try xml.child("Body").child("ActivateNew").child("activationParams")
                    XCTAssertEqual(try params.value("ActivationCode"), ManualEnrollment.activationCode)
                    XCTAssertEqual(try params.value("DeviceToken"), token)

                    // Hold the activation response until the push and its HTTP round trip have completed.
                    _ = try await sut.handlePushNotification(payload: [
                        "type": "validate", "guid": guid, "url": account.endpoint.absoluteString,
                        "validationScenario": "QrRegistration", "tenantId": account.tenantId, "userObjectId": account.objectId
                    ])
                    return Data("""
                    <Envelope><Body><ActivateNewResponse><ActivateNewResult>true</ActivateNewResult>
                    <activationInfo><Username>\(account.username)</Username><TenantId>\(account.tenantId)</TenantId>
                    <AzureObjectId>\(account.objectId)</AzureObjectId><OathTokenSecretKey>\(ProofFixture.base32)</OathTokenSecretKey>
                    <ConfirmationCode>\(ManualEnrollment.confirmationCode)</ConfirmationCode></activationInfo>
                    <error><Code>0</Code></error></ActivateNewResponse></Body></Envelope>
                    """.utf8)
                case nil:
                    XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), ManualEnrollment.validate)
                    XCTAssertEqual(request.url, account.endpoint)
                    let validation = try xml.child("request").child("phoneAppValidateDeviceTokenRequest")
                    let context = try validation.child("phoneAppContext")
                    XCTAssertEqual(try context.value("guid"), guid)
                    XCTAssertEqual(try context.value("deviceToken"), token)
                    XCTAssertEqual(try validation.value("validationResult"), "yes")
                    return validationResponse
                case ManualEnrollment.confirm:
                    XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
                    let confirmation = try xml.child("Body").child("ConfirmActivation")
                    XCTAssertEqual(try confirmation.value("confirmationCode"), ManualEnrollment.confirmationCode)
                    return Data("""
                    <Envelope><Body><ConfirmActivationResponse><ConfirmActivationResult>true</ConfirmActivationResult>
                    <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><error><Code>0</Code></error>
                    </ConfirmActivationResponse></Body></Envelope>
                    """.utf8)
                default:
                    throw Failure.invalidResponse
                }
            }
        }
    }

    func testManualEnrollment_whenValidationCompletesDuringActivateNew_shouldConfirmThenPersist() async throws {
        let account = try legacyValidationAccount()
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [] }
        let session = MSALNativeAuthMFAURLSessionMock()
        let sut = MSALNativeAuthMFAManager(
            sasClient: MSALNativeAuthSASLegacyClient(mockSession: session), storage: storage, deviceNameProvider: { "Test Device" }
        )
        stubSuccessfulManualEnrollment(session: session, sut: sut, storage: storage, account: account)
        defer { session.state.withValue { $0.respondToRequest = nil } }

        let result = try await sut.registerAuthMethod(
            registrationParameters: .init(activationCode: ManualEnrollment.activationCode, activationURL: ManualEnrollment.activationURL)
        )

        let actions = session.state.snapshot.requests.map {
            $0.value(forHTTPHeaderField: "SOAPAction") ?? $0.value(forHTTPHeaderField: "x-ms-mac-action")
        }
        XCTAssertEqual(actions, [ManualEnrollment.activate, ManualEnrollment.validate, ManualEnrollment.confirm])
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        let state = storage.state.snapshot
        XCTAssertEqual(state.saveAttempts.count, 1)
        XCTAssertEqual(state.stored.accounts.count, 1)
        let saved = try XCTUnwrap(state.stored.accounts.first)
        XCTAssertEqual(saved.phoneAppDetailId, result.registrationId)
        XCTAssertEqual(saved.username, account.username)
        XCTAssertEqual(saved.secret, ProofFixture.base32)
        XCTAssertEqual(saved.groupKey, account.groupKey)
        XCTAssertEqual(saved.activatedToken, token)
        XCTAssertEqual(saved.endpoint, account.endpoint)
    }

    func testManualEnrollment_whenHTTP200RejectsIncorrectCode_shouldNotRetryConfirmOrPersist() async throws {
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [] }
        let session = MSALNativeAuthMFAURLSessionMock()
        session.state.withValue {
            $0.statusCode = 200
            $0.responseBody = Data("""
            <Envelope><Body><ActivateNewResponse><ActivateNewResult>false</ActivateNewResult>
            <error><Code>\(ManualEnrollment.incorrectCodeError)</Code></error></ActivateNewResponse></Body></Envelope>
            """.utf8)
        }
        let sut = MSALNativeAuthMFAManager(
            sasClient: MSALNativeAuthSASLegacyClient(mockSession: session), storage: storage, deviceNameProvider: { "Test Device" }
        )

        let error = await captureMFAOperationError {
            try await sut.registerAuthMethod(
                registrationParameters: .init(activationCode: "incorrect-code", activationURL: ManualEnrollment.activationURL)
            )
        }

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .enrollmentRejected(code: ManualEnrollment.incorrectCodeError))
        XCTAssertEqual(session.state.snapshot.requests.map { $0.value(forHTTPHeaderField: "SOAPAction") }, [ManualEnrollment.activate])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
    }
}
