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
@testable import MSAL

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

private final class MSALNativeAuthMFAEEIDResponseFixture: MSIDTestURLResponse {
    var expectedBody = ""
    var responseBody = ""
    var correlationPlaceholder = ""

    override func matchesBody(_ body: Data!) -> Bool {
        guard let body else { return false }
        do {
            let xml = try MSALNativeAuthMFAXml.parse(body)
            let request = try xml.child("request")
            guard let correlationId = request.attributes["request-id"],
                  UUID(uuidString: correlationId) != nil else { return false }
            let placeholder = "request-id=\"\(correlationPlaceholder)\""
            let correlation = "request-id=\"\(correlationId)\""
            let expected = expectedBody.replacingOccurrences(of: placeholder, with: correlation)
            guard body == Data(expected.utf8) else { return false }
            setResponseData(Data(responseBody.replacingOccurrences(
                of: placeholder, with: correlation
            ).utf8))
            return true
        } catch {
            XCTFail("Invalid EEID request fixture: \(error)")
            return false
        }
    }
}

private final class MSALNativeAuthMFAEEIDSOAPFixture: MSIDTestURLResponse {
    var onBody: ((Data) -> Bool)?

    override func matchesBody(_ body: Data!) -> Bool {
        guard let body else { return false }
        return onBody?(body) ?? true
    }
}

private actor MSALNativeAuthMFAEEIDAppLockVerifier: MSALNativeAuthMFAAppLockVerifying {
    private(set) var calls = 0
    let succeeds: Bool

    init(succeeds: Bool = true) {
        self.succeeds = succeeds
    }

    func verifyAppLock(for _: MSALNativeAuthMFAAuthSession) async throws {
        calls += 1
        if !succeeds { throw MSALNativeAuthMFAError.Reason.invalidResponse }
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
        let endpoint = try XCTUnwrap(URL(string: "https://sas.example.test/validation"))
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

    func testNotificationFields_whenOptionalMetadataPresent_shouldPreserveValuesWithoutInterpretingScenario() throws {
        let payload: [String: String] = [
            "type": "validate", "guid": guid,
            "url": "https://sas.example.test/validation", "oathCounter": "7",
            "tenantId": "test-tenant", "deviceToken": token,
            "validationScenario": "dEvIcEtOkEnChAnGe", "deviceTokenChangeVersion": "V2",
            "replicationScope": "scope", "routingHint": "hint", "countryCode": "US"
        ]

        XCTAssertEqual(try MSALNativeAuthMFANotification.fields(payload), payload)
        XCTAssertEqual(try MSALNativeAuthMFANotification.fields(["data": payload]), payload)
    }

    func testNotificationFields_whenScenarioAndRoutingMissingOrEmpty_shouldNotInferScenario() throws {
        let absent = try MSALNativeAuthMFANotification.fields(["type": "validate", "deviceTokenChangeVersion": "V2"])
        XCTAssertEqual(absent, ["type": "validate", "deviceTokenChangeVersion": "V2"])

        let empty: [String: String] = [
            "type": "validate", "validationScenario": "", "replicationScope": "",
            "routingHint": "", "countryCode": "", "deviceTokenChangeVersion": ""
        ]
        XCTAssertEqual(try MSALNativeAuthMFANotification.fields(empty), empty)
    }

    func testNotificationFields_whenOptionalMetadataInvalid_shouldRejectNonStringsAndOversizedValues() throws {
        let keys = ["validationScenario", "replicationScope", "routingHint", "countryCode", "deviceTokenChangeVersion"]
        let limit = String(repeating: "a", count: 4096)
        let invalidValues: [Any] = [7, true, NSNull(), ["nested": "value"], limit + "a",
                                    String(repeating: "\u{00E9}", count: 2049)]

        for key in keys {
            XCTAssertEqual(
                try MSALNativeAuthMFANotification.fields(["type": "validate", key: limit])[key],
                limit
            )
            for value in invalidValues {
                XCTAssertThrowsError(try MSALNativeAuthMFANotification.fields(["type": "validate", key: value])) {
                    XCTAssertEqual($0 as? Failure, .unexpectedNotification)
                }
            }
        }
    }

    func testNotificationFields_whenRequiredFieldEmptyOrInvalid_shouldStillReject() {
        let invalidValues: [Any] = ["", 7, NSNull(), String(repeating: "a", count: 4097)]
        for key in ["guid", "url", "oathCounter", "tenantId", "deviceToken"] {
            for value in invalidValues {
                XCTAssertThrowsError(try MSALNativeAuthMFANotification.fields(["type": "validate", key: value])) {
                    XCTAssertEqual($0 as? Failure, .unexpectedNotification)
                }
            }
        }
    }

    func testNotificationFields_whenEnhanced_shouldRetainContextAndIgnoreEnhancedFieldsOnValidation() throws {
        let payload = enhancedPushFields()
        XCTAssertEqual(try MSALNativeAuthMFANotification.fields(payload), payload)
        XCTAssertEqual(try MSALNativeAuthMFANotification.fields(["data": payload]), payload)
        let invalidValues: [Any] = [NSNull(), 7, String(repeating: "a", count: 4097)]
        for key in ["userObjectId", "expiration", "mode", "firstEntropyChallenge", "sasSessionId", "userCredentialPolicy"] {
            for invalid in invalidValues {
                let auth: [AnyHashable: Any] = ["type": "auth", key: invalid]
                XCTAssertThrowsError(try MSALNativeAuthMFANotification.fields(auth))
                let validation: [AnyHashable: Any] = ["type": "validate", key: invalid]
                XCTAssertEqual(try MSALNativeAuthMFANotification.fields(validation), ["type": "validate"])
            }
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
                             ("isSilent", "true"), ("isAppLockRequired", "true"),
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

    func testAccountRecord_whenDecodingExistingStorage_shouldPreserveIDKeyOnRoundTrip() throws {
        let legacyRecord: [String: String] = [
            "id": "registration-one", "name": "Test account", "username": "user@example.test",
            "secret": "unit-test-secret", "groupKey": "unit-test-group",
            "tenantId": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "objectId": "11111111-aaaa-bbbb-cccc-222222222222",
            "endpoint": "https://sas.example.test/validation",
            "replicationScope": "", "routingHint": "", "countryCode": "",
            "activatedToken": "unit-test-apns-token", "dosPreventer": "unit-test-dos"
        ]
        let data = try JSONSerialization.data(withJSONObject: legacyRecord)

        let decoded = try JSONDecoder().decode(MSALNativeAuthMFAAccountRecord.self, from: data)
        let encoded = try JSONEncoder().encode(decoded)
        let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: String])

        XCTAssertEqual(decoded.phoneAppDetailId, "registration-one")
        XCTAssertNil(decoded.bundleId)
        XCTAssertEqual(roundTrip, legacyRecord)
        XCTAssertNil(roundTrip["phoneAppDetailId"])
    }

    func testAccountRecord_whenDecodingEEIDStorage_shouldPreserveBundleAndRoutingMetadata() throws {
        let eeidRecord: [String: String] = [
            "id": "registration-one", "name": "Test account", "username": "user@example.test",
            "secret": "unit-test-secret", "groupKey": "unit-test-group",
            "tenantId": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "objectId": "11111111-aaaa-bbbb-cccc-222222222222",
            "endpoint": "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc",
            "replicationScope": "test-scope", "routingHint": "test-route", "countryCode": "US",
            "activatedToken": "unit-test-apns-token", "dosPreventer": "unit-test-dos",
            "bundleId": "com.example.mfa-tests"
        ]
        let data = try JSONSerialization.data(withJSONObject: eeidRecord)

        let decoded = try JSONDecoder().decode(MSALNativeAuthMFAAccountRecord.self, from: data)
        let encoded = try JSONEncoder().encode(decoded)
        let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: String])

        XCTAssertEqual(decoded.phoneAppDetailId, "registration-one")
        XCTAssertEqual(decoded.bundleId, "com.example.mfa-tests")
        XCTAssertEqual(decoded.replicationScope, "test-scope")
        XCTAssertEqual(decoded.routingHint, "test-route")
        XCTAssertEqual(decoded.countryCode, "US")
        XCTAssertEqual(roundTrip, eeidRecord)
        XCTAssertNil(roundTrip["phoneAppDetailId"])
    }

    func testEncodedDeviceTokenValidation() {
        let maximumHex = String(repeating: "aF", count: 4096)
        XCTAssertNoThrow(try MSALNativeAuthMFADeviceToken.validateEncoded("apns2-" + maximumHex))
        XCTAssertNoThrow(try MSALNativeAuthMFADeviceToken.validateEncoded("sb-apns2-09AF"))
        for token in ["apns2-", "apns2-a", "apns2-0g", "other-01", "apns2-" + maximumHex + "00"] {
            XCTAssertThrowsError(try MSALNativeAuthMFADeviceToken.validateEncoded(token)) {
                XCTAssertEqual($0 as? Failure, .invalidDeviceToken)
            }
        }
    }

    func testEEIDTokenChangeNotification_whenRoutingOmitted_shouldMatchOnlyEmptyStoredRouting() throws {
        let client: any MSALNativeAuthSASClient = MSALNativeAuthSASEEIDClient()
        var account = try eeidNotificationAccount()
        var payload = eeidTokenChangePayload()
        for field in ["replicationScope", "routingHint", "countryCode"] {
            payload.removeValue(forKey: field)
        }
        let notification = try eeidValidationNotification(payload, client: client)

        XCTAssertEqual(notification.guid, payload["guid"] as? String)
        XCTAssertEqual(notification.tenantId, payload["tenantId"] as? String)
        XCTAssertEqual(notification.counter, 7)
        XCTAssertNil(notification.replicationScope)
        XCTAssertNil(notification.routingHint)
        XCTAssertNil(notification.countryCode)
        XCTAssertThrowsError(try notification.validateTokenChange(for: account)) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
        account.replicationScope = ""
        account.routingHint = ""
        account.countryCode = ""
        XCTAssertNoThrow(try notification.validateTokenChange(for: account))
    }

    func testEEIDTokenChangeNotification_whenAccountHasRouting_shouldRequireEveryFieldToMatch() throws {
        let client: any MSALNativeAuthSASClient = MSALNativeAuthSASEEIDClient()
        let account = try eeidNotificationAccount()
        let payload = eeidTokenChangePayload()
        let matching = try eeidValidationNotification(payload, client: client)

        XCTAssertEqual(matching.replicationScope, account.replicationScope)
        XCTAssertEqual(matching.routingHint, account.routingHint)
        XCTAssertEqual(matching.countryCode, account.countryCode)
        XCTAssertNoThrow(try matching.validateTokenChange(for: account))

        for field in ["replicationScope", "routingHint", "countryCode"] {
            for value: String? in ["mismatch", "", nil] {
                var mismatching = payload
                if let value {
                    mismatching[field] = value
                } else {
                    mismatching.removeValue(forKey: field)
                }
                let notification = try eeidValidationNotification(mismatching, client: client)
                XCTAssertThrowsError(try notification.validateTokenChange(for: account)) {
                    XCTAssertEqual($0 as? Failure, .unexpectedNotification)
                }
            }
        }
    }

    func testEEIDTokenChangeNotification_whenScenarioTenantOrCounterMissing_shouldReject() throws {
        let client: any MSALNativeAuthSASClient = MSALNativeAuthSASEEIDClient()
        let account = try eeidNotificationAccount()
        for field in ["validationScenario", "tenantId", "oathCounter"] {
            var payload = eeidTokenChangePayload()
            payload.removeValue(forKey: field)
            XCTAssertThrowsError(
                try eeidValidationNotification(payload, client: client).validateTokenChange(for: account)
            ) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
        var payload = eeidTokenChangePayload()
        payload["tenantId"] = "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"
        let notification = try eeidValidationNotification(payload, client: client)
        XCTAssertThrowsError(try notification.validateTokenChange(for: account)) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
    }

    func testEEIDTokenChangeNotification_whenExplicitScenarioUnsupported_shouldRejectDespiteMarker() throws {
        let client = MSALNativeAuthSASEEIDClient()
        for scenario in ["DeviceTokenChangeV1", "unknown"] {
            var payload = eeidTokenChangePayload()
            payload["validationScenario"] = scenario
            payload["deviceTokenChangeVersion"] = "V2"
            XCTAssertThrowsError(try MSALNativeAuthMFANotification.parse(payload, validateEndpoint: client.notificationEndpoint)) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
    }

    func testEEIDTokenChangeNotification_shouldUseSharedScenarioAndMarkerRules() throws {
        let client = MSALNativeAuthSASEEIDClient()
        let account = try eeidNotificationAccount()
        let scenarios: [String?] = [nil, "", "dEvIcEtOkEnChAnGeV2", "qRrEgIsTrAtIoN"]
        for scenario in scenarios {
            var payload = eeidTokenChangePayload()
            payload["validationScenario"] = scenario
            payload["deviceTokenChangeVersion"] = "v2"
            let notification = try eeidValidationNotification(payload, client: client)
            if scenario == "qRrEgIsTrAtIoN" {
                XCTAssertEqual(notification.scenario, .enrollment)
                XCTAssertThrowsError(try notification.validateTokenChange(for: account))
            } else {
                XCTAssertEqual(notification.scenario, .tokenChange)
                XCTAssertNoThrow(try notification.validateTokenChange(for: account))
            }
        }
    }

    func testSharedNotificationParser_shouldRejectLegacyDestinationOnEEIDRoute() throws {
        let payload = try legacyValidationPayload()
        XCTAssertNoThrow(try legacyValidation(payload))
        XCTAssertThrowsError(try eeidValidationNotification(payload, client: MSALNativeAuthSASEEIDClient())) {
            XCTAssertEqual($0 as? Failure, .untrustedEndpoint)
        }
    }

    func testEEIDEnhancedPushParser_shouldPreserveWireGuidUntilChallengeProjection() throws {
        let client = MSALNativeAuthSASEEIDClient()
        let account = try eeidEnhancedAccount()
        var payload = eeidEnhancedPayload(account)
        payload["guid"] = "ABCDEFAB-2222-3333-4444-555555555555"

        let parsed = try MSALNativeAuthMFANotification.parse(payload, validateEndpoint: client.notificationEndpoint)
        guard case .authentication(let parsedGuid, let endpoint, let fields)? = parsed else {
            return XCTFail("Expected an authentication notification")
        }

        XCTAssertEqual(parsedGuid, payload["guid"])
        XCTAssertEqual(endpoint.absoluteString, payload["url"])
        XCTAssertEqual(fields["guid"], parsedGuid)
        for (key, value) in payload where key != "guid" {
            XCTAssertEqual(fields[key], value)
        }
        let challenge = try XCTUnwrap(client.authenticationChallenge(
            from: fields, guid: parsedGuid, token: account.activatedToken, accounts: [account], endpoint: endpoint
        ))
        XCTAssertEqual(challenge.guid, parsedGuid.lowercased())
    }

    func testEEIDEnhancedPush_whenIncomplete_shouldRequestFetchFallback() throws {
        let client = MSALNativeAuthSASEEIDClient()
        let endpoint = try XCTUnwrap(URL(
            string: "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc"
        ))

        XCTAssertNil(try client.authenticationChallenge(
            from: [:], guid: guid, token: "apns2-0102", accounts: [], endpoint: endpoint
        ))
    }

    func testEEIDEnhancedPush_whenComplete_shouldProjectBoundContextExpiryAndRouting() throws {
        let account = try eeidEnhancedAccount()
        var payload = eeidEnhancedPayload(account)
        payload["routingHint"] = "push-route"
        let result = try XCTUnwrap(MSALNativeAuthSASEEIDClient().authenticationChallenge(
            from: payload, guid: guid, token: account.activatedToken, accounts: [account], endpoint: account.endpoint
        ))
        let context = try XCTUnwrap(JSONSerialization.jsonObject(
            with: XCTUnwrap(result.serverContext)
        ) as? [String: Any])

        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(result.tenantId, account.tenantId)
        XCTAssertEqual(result.objectId, account.objectId)
        XCTAssertEqual(result.expiresAt, Date(timeIntervalSince1970: 4_000_000_000))
        XCTAssertEqual(result.replicationScope, account.replicationScope)
        XCTAssertEqual(result.routingHint, "push-route")
        XCTAssertEqual(result.countryCode, account.countryCode)
        XCTAssertEqual(result.dosPreventer, account.dosPreventer)
        XCTAssertTrue(result.requiresNumberMatching)
        XCTAssertEqual(context["guid"] as? String, guid)
        XCTAssertEqual(context["sasSessionId"] as? String, "unit-test-session")
        XCTAssertEqual(context["counter"] as? Int, 42)
        XCTAssertEqual(context["endpoint"] as? String, account.endpoint.absoluteString)
        XCTAssertEqual(context["tokenDigest"] as? String, "49bf49e9b033068bfa5aad3e5d7c9d1325900d17b2f32faa067ec7708b31f04e")
    }

    func testEEIDEnhancedPush_whenSessionBindingIncompleteOrAccountUnmatched_shouldFallBack() throws {
        let account = try eeidEnhancedAccount()
        let client = MSALNativeAuthSASEEIDClient()
        let sessionIds: [String?] = [nil, "", "  "]
        for sessionId in sessionIds {
            var payload = eeidEnhancedPayload(account)
            payload["sasSessionId"] = sessionId
            XCTAssertNil(try client.authenticationChallenge(
                from: payload, guid: guid, token: account.activatedToken, accounts: [account], endpoint: account.endpoint
            ))
        }
        XCTAssertNil(try client.authenticationChallenge(
            from: eeidEnhancedPayload(account), guid: guid, token: account.activatedToken, accounts: [], endpoint: account.endpoint
        ))
    }

    func testEEIDEnhancedPush_whenPolicyUnsupported_shouldNotCreateContext() throws {
        let account = try eeidEnhancedAccount()
        for field in ["userCredentialPolicy", "returnLocationData"] {
            var payload = eeidEnhancedPayload(account)
            payload[field] = field == "userCredentialPolicy" ? "not-base64" : "true"
            XCTAssertThrowsError(try MSALNativeAuthSASEEIDClient().authenticationChallenge(
                from: payload, guid: guid, token: account.activatedToken, accounts: [account], endpoint: account.endpoint
            ))
        }
        var payload = eeidEnhancedPayload(account)
        for field in ["firstEntropyChallenge", "secondEntropyChallenge", "thirdEntropyChallenge"] {
            payload.removeValue(forKey: field)
        }
        XCTAssertThrowsError(try MSALNativeAuthSASEEIDClient().authenticationChallenge(
            from: payload, guid: guid, token: account.activatedToken, accounts: [account], endpoint: account.endpoint
        )) {
            XCTAssertEqual($0 as? Failure, .unsupportedPolicy)
        }
    }

    func testEEIDEnhancedPush_whenExpired_shouldNotIssueSessionOrFetch() async throws {
        MSIDTestURLSession.clearResponses()
        defer { MSIDTestURLSession.clearResponses() }
        let account = try eeidEnhancedAccount()
        let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(
            accounts: [account], activatedToken: account.activatedToken
        ))
        let manager = MSALNativeAuthMFAManager(sasClient: MSALNativeAuthSASEEIDClient(), storage: storage)
        var payload = eeidEnhancedPayload(account)
        payload["expiration"] = "1"

        do {
            _ = try await manager.handlePushNotification(payload: payload)
            XCTFail("Expected an expired push to fail")
        } catch {
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .completedSession)
        }
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
    }

    func testEEIDEnhancedPush_whenComplete_shouldIssueAndDecideWithoutFetchingAuthentication() async throws {
        for (code, expected) in [("6", MSALNativeAuthMFADecision.approved), ("7", .denied)] {
            let decision = try await submitEEIDNumberMatchingFixture(code: code, enhancedPush: true)
            XCTAssertEqual(decision, expected)
        }
        let denied = try await submitEEIDNumberMatchingFixture(code: "1", enhancedPush: true, deny: true)
        XCTAssertEqual(denied, .denied)
    }

    func testEEIDEnhancedPush_whenContextIncomplete_shouldFetchAuthentication() async throws {
        typealias XML = MSALNativeAuthMFAXml
        for missingField in ["sasSessionId", "expiration"] {
            MSIDTestURLSession.clearResponses()
            defer { MSIDTestURLSession.clearResponses() }
            let account = try eeidEnhancedAccount()
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(
                accounts: [account], activatedToken: account.activatedToken
            ))
            let manager = MSALNativeAuthMFAManager(sasClient: MSALNativeAuthSASEEIDClient(), storage: storage)
            var payload = eeidEnhancedPayload(account)
            payload.removeValue(forKey: missingField)
            let fixture = MSALNativeAuthMFAEEIDResponseFixture()
            fixture.setRequestURL(account.endpoint)
            fixture.setResponseURL(account.endpoint.absoluteString, code: 200, headerFields: ["Content-Type": "text/xml"])
            fixture.correlationPlaceholder = guid
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            fixture.expectedBody = XML(name: "pfpMessage", attributes: ["version": "1.6"], children: [
                XML(name: "header"),
                XML(name: "request", attributes: [
                    "request-id": guid, "language": "en_us", "async": "no", "response-url": "", "synthetic": "no"
                ], children: [
                    XML(name: "phoneAppAuthenticationRequest", children: [
                        XML(name: "phoneAppContext", children: [
                            XML(name: "guid", text: guid), XML(name: "oathCode"),
                            XML(name: "needDosPreventer", text: "yes"),
                            XML(name: "deviceToken", text: account.activatedToken),
                            XML(name: "version", text: version ?? "0"),
                            XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
                        ])
                    ])
                ])
            ]).encoded
            fixture.responseBody = XML(name: "pfpMessage", attributes: ["version": "1.6"], children: [
                XML(name: "response", attributes: ["request-id": guid], children: [
                    XML(name: "status", attributes: ["disposition": "success"], children: [XML(name: "error-id", text: "0")]),
                    XML(name: "phoneAppAuthenticationResponse", children: [
                        XML(name: "guid", text: guid), XML(name: "oathCounter", text: "42"),
                        XML(name: "dosPreventer", text: account.dosPreventer),
                        XML(name: "phoneAppInfo", children: [
                            XML(name: "tenantId", text: account.tenantId), XML(name: "azureObjectId", text: account.objectId),
                            XML(name: "phoneAppDetailId", text: account.phoneAppDetailId),
                            XML(name: "sasSessionId", text: "fetched-session"),
                            XML(name: "isAppLockRequired", text: "no"),
                            XML(name: "userCredentialPolicy", text: "EgIoAg==")
                        ])
                    ])
                ])
            ]).encoded
            var headers: [String: Any] = [
                "Content-Type": "text/xml; charset=utf-8", "client-request-id": MSIDTestRequireValueSentinel.sentinel(),
                "AppName": try XCTUnwrap(account.bundleId), "x-ms-mac-action": "PhoneAppAuthentication"
            ]
            headers["AppVersion"] = version
            fixture.setRequestHeaders(headers)
            MSIDTestURLSession.add(fixture)

            let sessions = try await manager.handlePushNotification(payload: payload)

            XCTAssertEqual(sessions.count, 1)
            XCTAssertEqual(sessions.first?.guid, guid)
            let savedAccount = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
            XCTAssertEqual(savedAccount.replicationScope, account.replicationScope)
            XCTAssertEqual(savedAccount.routingHint, account.routingHint)
            XCTAssertEqual(savedAccount.countryCode, account.countryCode)
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
        }
    }

    func testEEIDEnhancedPushDecision_whenResponseIdentityWrong_shouldStillThrow() async throws {
        for deny in [false, true] {
            do {
                _ = try await submitEEIDNumberMatchingFixture(
                    code: deny ? "1" : "7", identityField: "tenantId",
                    identityReplacement: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
                    enhancedPush: true, deny: deny
                )
                XCTFail("Expected response identity validation")
            } catch {
                XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
            }
        }
    }

    func testEEIDPendingQueries_shouldCompareWireInputsAndKeepInvalidBindingsUnshared() throws {
        let client = MSALNativeAuthSASEEIDClient()
        let account = try eeidEnhancedAccount()
        var other = account
        other.phoneAppDetailId = "other-registration"
        other.objectId = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        other.username = "other-user"
        XCTAssertTrue(client.canSharePendingAuthenticationQuery(account, with: other))
        for field in [
            \MSALNativeAuthMFAAccountRecord.tenantId, \.replicationScope, \.routingHint, \.countryCode,
            \.activatedToken, \.dosPreventer
        ] {
            var changed = account
            changed[keyPath: field] += "changed"
            XCTAssertFalse(client.canSharePendingAuthenticationQuery(account, with: changed))
        }
        other.bundleId = nil
        XCTAssertFalse(client.canSharePendingAuthenticationQuery(account, with: other))
    }

    func testEEIDPendingDiscovery_shouldHandleNoSessionCodesAndGuidlessPositiveResponse() async throws {
        typealias XML = MSALNativeAuthMFAXml
        let client = MSALNativeAuthSASEEIDClient()
        let account = try eeidEnhancedAccount()
        for code in ["100", "101", "1", "2", "invalid"] {
            MSIDTestURLSession.clearResponses()
            defer { MSIDTestURLSession.clearResponses() }
            addEEIDPendingFixture(
                operation: "PhoneAppCheckForAuthentication", account: account,
                requestFields: [
                    XML(name: "dosPreventer", text: account.dosPreventer),
                    XML(name: "deviceToken", text: account.activatedToken, attributes: ["notificationType": "apns"]),
                    XML(name: "previousDeviceToken", text: "", attributes: ["notificationType": "apns"]),
                    XML(name: "version", text: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                    XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
                ],
                responseFields: [
                    XML(name: "checkForAuthenticationResult", text: code),
                    XML(name: "username", text: account.username), XML(name: "phoneAppDetailId", text: account.phoneAppDetailId),
                    XML(name: "groupKey", text: account.groupKey), XML(name: "padUrl", text: account.endpoint.absoluteString),
                    XML(name: "oathCounter", text: "42")
                ]
            )
            do {
                let pending = try await client.checkForAuthentication(account: account, previousToken: nil, endpoint: account.endpoint)
                if code == "1" {
                    XCTAssertEqual(pending?.guid, "")
                    XCTAssertEqual(pending?.registrationId, account.phoneAppDetailId)
                    XCTAssertEqual(pending?.counter, 42)
                } else {
                    XCTAssertTrue(["100", "101"].contains(code))
                    XCTAssertNil(pending)
                }
            } catch {
                XCTAssertTrue(["2", "invalid"].contains(code))
                XCTAssertEqual(error as? Failure, code == "2"
                    ? .serviceFailure(operation: "CheckForAuthentication", code: "2") : .invalidResponse)
            }
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
        }
    }

    func testEEIDPendingDetails_shouldBindServerGuidAndRejectMismatchedOrMissingIdentity() async throws {
        for mutation in [nil, "tenantId", "azureObjectId", "phoneAppDetailId", "guid"] as [String?] {
            do {
                let result = try await fetchEEIDPendingDetailsFixture(mutation: mutation)
                XCTAssertNil(mutation)
                XCTAssertEqual(result.guid, guid)
                let context = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(result.serverContext)) as? [String: Any])
                XCTAssertEqual(context["guid"] as? String, guid)
                XCTAssertEqual(context["sasSessionId"] as? String, "pending-session")
                XCTAssertEqual(context["counter"] as? Int, 42)
            } catch {
                XCTAssertNotNil(mutation)
                XCTAssertEqual(error as? Failure, .invalidResponse)
            }
        }
    }

    func testEEIDPendingDetails_shouldSuppressOnlyExplicitExpiredIdentity() async throws {
        let client = MSALNativeAuthSASEEIDClient()
        let expiredCases = ["expired", "expiredEmptyGuid", "expiredBlankIdentity"]
        for mutation in expiredCases + [
            "expiredMalformedGuid", "expiredMissingGuid", "expiredMissingIdentity", "expiredMalformedTenant", "expiredMismatchedTenant"
        ] {
            do {
                _ = try await fetchEEIDPendingDetailsFixture(mutation: mutation)
                XCTFail("Expected explicit empty identity or malformed response to throw")
            } catch {
                XCTAssertEqual(client.shouldSuppressPendingAuthenticationError(error), expiredCases.contains(mutation))
            }
        }
        for error in [
            Failure.invalidResponse, .untrustedEndpoint, .invalidSession,
            .serviceFailure(operation: "PFPEnvelope", code: "1"),
            .serviceFailure(operation: "PhoneAppAuthentication", code: "Other"),
            .serviceFailure(operation: "Other", code: "Expired"),
            .serviceFailure(operation: "EEIDRegistrationBinding", code: "InvalidBinding")
        ] {
            XCTAssertFalse(client.shouldSuppressPendingAuthenticationError(error))
        }
        XCTAssertFalse(client.shouldSuppressPendingAuthenticationError(CancellationError()))
        XCTAssertFalse(client.shouldSuppressPendingAuthenticationError(URLError(.timedOut)))
    }

    func testEEIDPendingDetails_whenEmptyGuidHasNoDiscoveryBinding_shouldRejectWithoutRequest() async throws {
        let account = try eeidEnhancedAccount()
        let counters: [UInt64?] = [nil, 42]
        for counter in counters {
            do {
                _ = try await MSALNativeAuthSASEEIDClient().fetchAuthenticationChallenge(
                    guid: "", token: account.activatedToken, account: nil, counter: counter, endpoint: account.endpoint
                )
                XCTFail("Expected an account-bound discovery lookup")
            } catch {
                XCTAssertEqual(error as? Failure, .invalidSession)
            }
        }
    }

    private func fetchEEIDPendingDetailsFixture(
        mutation: String?, appLockRequirement: String = "no", appLockEnabled: Bool = true
    ) async throws -> MSALNativeAuthSASAuthenticationResult {
        typealias XML = MSALNativeAuthMFAXml
        let account = try eeidEnhancedAccount()
        MSIDTestURLSession.clearResponses()
        defer {
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
            MSIDTestURLSession.clearResponses()
        }
        let identity = [
            "tenantId": account.tenantId, "azureObjectId": account.objectId, "phoneAppDetailId": account.phoneAppDetailId,
            "sasSessionId": "pending-session", "groupKey": account.groupKey, "username": account.username,
            "isAppLockRequired": appLockRequirement, "userCredentialPolicy": "EgIoAg=="
        ]
        let info = identity.sorted { $0.key < $1.key }.filter {
            mutation != "expiredMissingIdentity" || $0.key != "username"
        }.map { key, value in
            var text = value
            if mutation == key || mutation == "expiredMismatchedTenant" && key == "tenantId" {
                text = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
            } else if mutation == "expiredMalformedTenant" && key == "tenantId" {
                text = "invalid"
            } else if mutation?.hasPrefix("expired") == true && ["groupKey", "username"].contains(key)
                        || mutation == "expiredBlankIdentity" && ["tenantId", "azureObjectId", "phoneAppDetailId"].contains(key) {
                text = ""
            }
            return XML(name: key, text: text)
        }
        let responseGuid = ["guid", "expiredEmptyGuid", "expiredBlankIdentity"].contains(mutation ?? "") ? ""
            : mutation == "expiredMalformedGuid" ? "invalid" : guid.uppercased()
        addEEIDPendingFixture(
            operation: "PhoneAppAuthentication", account: account,
            requestFields: [
                XML(name: "phoneAppContext", children: [
                    XML(name: "guid"), XML(name: "oathCode", text: try MSALNativeAuthSASProof.validation(secret: account.secret, counter: 42)),
                    XML(name: "needDosPreventer", text: "yes"), XML(name: "deviceToken", text: account.activatedToken),
                    XML(name: "version", text: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                    XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
                ])
            ],
            responseFields: [
                XML(name: "guid", text: responseGuid),
                XML(name: "oathCounter", text: "42"), XML(name: "dosPreventer", text: account.dosPreventer),
                XML(name: "phoneAppInfo", children: info)
            ].filter { mutation != "expiredMissingGuid" || $0.name != "guid" }
        )
        return try await MSALNativeAuthSASEEIDClient(appLockEnabled: appLockEnabled).fetchAuthenticationChallenge(
            guid: "", token: account.activatedToken, account: account, counter: 42, endpoint: account.endpoint
        )
    }

    private func addEEIDPendingFixture(
        operation: String, account: MSALNativeAuthMFAAccountRecord,
        requestFields: [MSALNativeAuthMFAXml], responseFields: [MSALNativeAuthMFAXml],
        includeRoutingHeaders: Bool = true
    ) {
        typealias XML = MSALNativeAuthMFAXml
        let tag = operation.prefix(1).lowercased() + operation.dropFirst()
        let requestTag = tag.hasSuffix("Request") ? tag : tag + "Request"
        let responseTag = tag.hasSuffix("Request") ? String(tag.dropLast(7)) + "Response" : tag + "Response"
        let fixture = MSALNativeAuthMFAEEIDResponseFixture()
        fixture.correlationPlaceholder = guid
        fixture.expectedBody = XML(name: "pfpMessage", attributes: ["version": "1.6"], children: [
            XML(name: "header"), XML(name: "request", attributes: [
                "request-id": guid, "language": "en_us", "async": "no", "response-url": "", "synthetic": "no"
            ], children: [XML(name: requestTag, children: requestFields)])
        ]).encoded
        fixture.responseBody = XML(name: "pfpMessage", attributes: ["version": "1.6"], children: [
            XML(name: "response", attributes: ["request-id": guid], children: [
                XML(name: "status", attributes: ["disposition": "success"], children: [XML(name: "error-id", text: "0")]),
                XML(name: responseTag, children: responseFields)
            ])
        ]).encoded
        fixture.setRequestURL(account.endpoint)
        fixture.setResponseURL(account.endpoint.absoluteString, code: 200, headerFields: ["Content-Type": "text/xml"])
        var headers: [String: Any] = [
            "Content-Type": "text/xml; charset=utf-8", "client-request-id": MSIDTestRequireValueSentinel.sentinel(),
            "AppName": account.bundleId ?? "", "x-ms-mac-action": operation
        ]
        if includeRoutingHeaders {
            headers["x-ms-client-tenant-id"] = account.tenantId
            headers["x-ms-client-replication-scope"] = account.replicationScope
            headers["x-ms-routing-hint"] = account.routingHint
            headers["x-ms-client-tenant-country-code"] = account.countryCode
        }
        headers["AppVersion"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        fixture.setRequestHeaders(headers)
        MSIDTestURLSession.add(fixture)
    }

    func testEEIDEndpointOwnership_shouldPreserveGatewayQueryWithoutDiscoveryOrCaching() async throws {
        MSIDTestURLSession.clearResponses()
        defer { MSIDTestURLSession.clearResponses() }
        let client = MSALNativeAuthSASEEIDClient()
        var account = try eeidEnhancedAccount()
        for query in ["?su=first&ts=true", "?su=second&ts=false"] {
            account.endpoint = try XCTUnwrap(URL(
                string: "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc" + query
            ))
            let resolved = try await client.resolveEndpoint(for: account)
            XCTAssertEqual(resolved, account.endpoint)
            client.invalidateEndpoints(for: account)
            let afterInvalidation = try await client.resolveEndpoint(for: account)
            XCTAssertEqual(afterInvalidation, account.endpoint)
        }
        XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
    }

    func testEEIDEndpointOwnership_shouldRejectUntrustedGatewayWithoutFallback() async throws {
        MSIDTestURLSession.clearResponses()
        defer { MSIDTestURLSession.clearResponses() }
        let client = MSALNativeAuthSASEEIDClient()
        var account = try eeidEnhancedAccount()
        for endpoint in [
            "http://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc",
            "https://example.com/eeid/mac/MobileAppCommunicator.svc",
            "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc?unexpected=value"
        ] {
            account.endpoint = try XCTUnwrap(URL(string: endpoint))
            do {
                _ = try await client.resolveEndpoint(for: account)
                XCTFail("Expected gateway validation")
            } catch {
                XCTAssertEqual(error as? Failure, .untrustedEndpoint)
            }
        }
        XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
    }

    private func eeidEnhancedAccount() throws -> MSALNativeAuthMFAAccountRecord {
        var account = try eeidNotificationAccount()
        account.activatedToken = "apns2-0102"
        account.bundleId = try XCTUnwrap(Bundle.main.bundleIdentifier)
        return account
    }

    private func eeidEnhancedPayload(_ account: MSALNativeAuthMFAAccountRecord) -> [String: String] {
        [
            "type": "auth", "guid": guid, "url": account.endpoint.absoluteString, "expiration": "4000000000",
            "userObjectId": "a83b6af711edf339cc1aef28ee798c11206babce931921301dd2bd0f9f721426",
            "phoneAppDetailId": account.phoneAppDetailId, "tenantId": account.tenantId, "mode": "standard",
            "pinChangeRequired": "false", "userCanChangePin": "false", "pinRetries": "0",
            "fraudAllowed": "false", "fraudBlock": "false", "oathTokenEnabled": "true", "oathCounter": "42",
            "userCredentialPolicy": "", "firstEntropyChallenge": "10", "secondEntropyChallenge": "20",
            "thirdEntropyChallenge": "30", "sasSessionId": "unit-test-session"
        ]
    }

    func testEEIDNumberMatching_whenResultIsSixOrSeven_shouldReturnDecisionWithoutFallback() async throws {
        for (code, expected) in [("6", MSALNativeAuthMFADecision.approved), ("7", .denied)] {
            let decision = try await submitEEIDNumberMatchingFixture(code: code)
            XCTAssertEqual(decision, expected)
        }
    }

    func testEEIDNumberMatching_whenResultIsCompletedOtherOrMalformed_shouldThrow() async throws {
        let cases: [(String?, Failure)] = [
            ("5", .completedSession),
            ("8", .serviceFailure(operation: "PhoneAppPinValidation", code: "8")),
            ("invalid", .invalidResponse),
            (nil, .invalidResponse)
        ]
        for (code, expected) in cases {
            do {
                _ = try await submitEEIDNumberMatchingFixture(code: code)
                XCTFail("Expected the EEID result to throw")
            } catch {
                XCTAssertEqual(error as? Failure, expected)
            }
        }
    }

    func testEEIDNumberMatching_whenDecisionIdentityOmittedOrWrong_shouldAcceptOmittedAndRejectWrong() async throws {
        for (code, expected) in [("6", MSALNativeAuthMFADecision.approved), ("7", .denied)] {
            for field in ["azureObjectId", "tenantId", "username"] {
                let decision = try await submitEEIDNumberMatchingFixture(
                    code: code, identityField: field, identityReplacement: nil
                )
                XCTAssertEqual(decision, expected)
                do {
                    _ = try await submitEEIDNumberMatchingFixture(
                        code: code, identityField: field,
                        identityReplacement: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
                    )
                    XCTFail("Expected mismatched echoed identity to throw")
                } catch {
                    XCTAssertEqual(error as? Failure, .invalidResponse)
                }
            }
        }
    }

    func testEEIDNumberMatching_whenEnvelopeOrTransportFails_shouldNotReturnDenial() async throws {
        do {
            _ = try await submitEEIDNumberMatchingFixture(code: "7", envelopeSuccess: false)
            XCTFail("Expected envelope failure")
        } catch {
            XCTAssertEqual(error as? Failure, .serviceFailure(operation: "PFPEnvelope", code: "1"))
        }
        do {
            _ = try await submitEEIDNumberMatchingFixture(code: "7", transportError: URLError(.notConnectedToInternet))
            XCTFail("Expected transport failure")
        } catch {
            XCTAssertEqual(error as? Failure, .connectivityFailure)
        }
    }

    func testEEIDAppLock_shouldProjectFetchedAndEnhancedRequirementAndFailClosedWhenDisabled() async throws {
        let fetched = try await fetchEEIDPendingDetailsFixture(mutation: nil, appLockRequirement: "yes")
        XCTAssertTrue(fetched.requiresAppLock)
        for requirement in ["yes", "true", "invalid"] {
            do {
                _ = try await fetchEEIDPendingDetailsFixture(
                    mutation: nil, appLockRequirement: requirement, appLockEnabled: requirement != "yes"
                )
                XCTFail("Expected disabled or malformed App Lock requirement to fail")
            } catch {
                XCTAssertEqual(error as? Failure, .unsupportedPolicy)
            }
        }
        let account = try eeidEnhancedAccount()
        var payload = eeidEnhancedPayload(account)
        payload["isAppLockRequired"] = "true"
        let enhanced = try XCTUnwrap(MSALNativeAuthSASEEIDClient().authenticationChallenge(
            from: payload, guid: guid, token: account.activatedToken, accounts: [account], endpoint: account.endpoint
        ))
        XCTAssertTrue(enhanced.requiresAppLock)
        XCTAssertThrowsError(try MSALNativeAuthSASEEIDClient(appLockEnabled: false).authenticationChallenge(
            from: payload, guid: guid, token: account.activatedToken, accounts: [account], endpoint: account.endpoint
        ))
    }

    func testEEIDAppLock_whenVerified_shouldPreserveNumberMatchingWireAndResponseIdentity() async throws {
        let account = try eeidEnhancedAccount()
        let evidence = MSALNativeAuthMFAAppLockEvidence.verified(guid: guid, registrationId: account.phoneAppDetailId)
        for code in ["6", "7"] {
            let decision = try await submitEEIDNumberMatchingFixture(
                code: code, requiresAppLock: true, appLockEvidence: evidence, expectedAppLockUsed: true
            )
            XCTAssertEqual(decision, code == "6" ? .approved : .denied)
        }
        do {
            _ = try await submitEEIDNumberMatchingFixture(
                code: "7", identityField: "tenantId", identityReplacement: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
                requiresAppLock: true, appLockEvidence: evidence, expectedAppLockUsed: true
            )
            XCTFail("Verified App Lock must not bypass response identity")
        } catch {
            XCTAssertEqual(error as? Failure, .invalidResponse)
        }
    }

    func testEEIDAppLock_whenEvidenceMissingOrMismatched_shouldNotSubmitApproval() async throws {
        let account = try eeidEnhancedAccount()
        let evidence: [MSALNativeAuthMFAAppLockEvidence] = [
            .notUsed,
            .verified(guid: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", registrationId: account.phoneAppDetailId),
            .verified(guid: guid, registrationId: "other-registration")
        ]
        for value in evidence {
            do {
                _ = try await submitEEIDNumberMatchingFixture(
                    code: "6", requiresAppLock: true, appLockEvidence: value, expectsRequest: false
                )
                XCTFail("Unbound or absent verification must not submit")
            } catch {
                XCTAssertNotNil(error as? Failure)
            }
        }
        do {
            _ = try await submitEEIDNumberMatchingFixture(
                code: "1", deny: true, requiresAppLock: true,
                appLockEvidence: .verified(guid: guid, registrationId: account.phoneAppDetailId), expectsRequest: false
            )
            XCTFail("Denial must not carry approval verification evidence")
        } catch {
            XCTAssertEqual(error as? Failure, .invalidSession)
        }
    }

    func testEEIDAppLock_whenRequired_shouldInvokeHostVerifierAndSkipItForDenial() async throws {
        let verifier = MSALNativeAuthMFAEEIDAppLockVerifier()
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: verifier)
        let approved = try await submitEEIDNumberMatchingFixture(
            code: "6", enhancedPush: true, requiresAppLock: true,
            expectedAppLockUsed: true, appLock: configuration
        )
        XCTAssertEqual(approved, .approved)
        let denied = try await submitEEIDNumberMatchingFixture(
            code: "1", enhancedPush: true, deny: true, requiresAppLock: true, appLock: configuration
        )
        XCTAssertEqual(denied, .denied)
        let calls = await verifier.calls
        XCTAssertEqual(calls, 1)
    }

    func testEEIDAppLock_whenLocalRequirementOrFailedVerifier_shouldNotFabricateEvidence() async throws {
        let verifier = MSALNativeAuthMFAEEIDAppLockVerifier()
        let approved = try await submitEEIDNumberMatchingFixture(
            code: "6", enhancedPush: true, expectedAppLockUsed: true,
            appLock: MSALNativeAuthMFAAppLockConfiguration(requiresAppLock: true, verifier: verifier)
        )
        XCTAssertEqual(approved, .approved)
        let failingVerifier = MSALNativeAuthMFAEEIDAppLockVerifier(succeeds: false)
        do {
            _ = try await submitEEIDNumberMatchingFixture(
                code: "6", enhancedPush: true, requiresAppLock: true, expectsRequest: false,
                appLock: MSALNativeAuthMFAAppLockConfiguration(verifier: failingVerifier)
            )
            XCTFail("Failed verification must not submit approval")
        } catch {
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .appLockVerificationFailed)
        }
        let calls = await failingVerifier.calls
        XCTAssertEqual(calls, 1)
    }

    func testEEIDValidateDeviceToken_whenGroupKeyPresentAbsentOrEmpty_andAccountNameValidation() async throws {
        typealias XML = MSALNativeAuthMFAXml
        let client = MSALNativeAuthSASEEIDClient()
        let account = try eeidEnhancedAccount()
        let expectedRequest: [XML] = [
            XML(name: "accounts"),
            XML(name: "phoneAppContext", children: [
                XML(name: "guid", text: guid), XML(name: "oathCode"),
                XML(name: "needDosPreventer", text: "yes"), XML(name: "deviceToken", text: account.activatedToken),
                XML(name: "version", text: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
            ]),
            XML(name: "validationResult", text: "yes")
        ]
        for (groupField, includeAccountResults, expectedGroup) in [
            (XML(name: "groupKey", text: "server-group"), true, "server-group"),
            (nil, false, ""),
            (XML(name: "groupKey", text: ""), false, "")
        ] as [(XML?, Bool, String)] {
            MSIDTestURLSession.clearResponses()
            defer { MSIDTestURLSession.clearResponses() }
            var responseFields = [
                XML(name: "accountName", text: "EEID Account"), XML(name: "dosPreventer", text: "eeid-dos"),
                XML(name: "username", text: account.username)
            ]
            if let groupField { responseFields.append(groupField) }
            if includeAccountResults { responseFields.append(XML(name: "accountValidationResults")) }
            addEEIDPendingFixture(
                operation: "PhoneAppValidateDeviceToken", account: account,
                requestFields: expectedRequest, responseFields: responseFields, includeRoutingHeaders: false
            )
            let parsed = try await client.validateDeviceToken(
                guid: guid, token: account.activatedToken, endpoint: account.endpoint
            )
            XCTAssertEqual(parsed.accountName, "EEID Account")
            XCTAssertEqual(parsed.groupKey, expectedGroup)
            XCTAssertEqual(parsed.dosPreventer, "eeid-dos")
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
        }
        for accountNameField in [nil, XML(name: "accountName", text: ""), XML(name: "accountName", text: "   ")] as [XML?] {
            MSIDTestURLSession.clearResponses()
            defer { MSIDTestURLSession.clearResponses() }
            var responseFields = [XML(name: "dosPreventer", text: "eeid-dos")]
            if let accountNameField { responseFields.append(accountNameField) }
            addEEIDPendingFixture(
                operation: "PhoneAppValidateDeviceToken", account: account,
                requestFields: expectedRequest, responseFields: responseFields, includeRoutingHeaders: false
            )
            do {
                _ = try await client.validateDeviceToken(
                    guid: guid, token: account.activatedToken, endpoint: account.endpoint
                )
                XCTFail("Expected missing or empty accountName to throw")
            } catch {
                XCTAssertEqual(error as? Failure, .invalidResponse)
            }
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
        }
    }

    func testEEIDActivation_whenRoutingMetadataAbsent_shouldLeaveRoutingNilAndSendNativeBundleId() async throws {
        typealias XML = MSALNativeAuthMFAXml
        MSIDTestURLSession.clearResponses()
        defer {
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
            MSIDTestURLSession.clearResponses()
        }
        let client = MSALNativeAuthSASEEIDClient()
        let endpoint = try XCTUnwrap(URL(string: "https://activate.auth.microsoft.com/eeid/activate/Activation.svc"))
        let expectedBundleId = try XCTUnwrap(Bundle.main.bundleIdentifier)
        let fixture = MSALNativeAuthMFAEEIDSOAPFixture()
        fixture.setRequestURL(endpoint)
        fixture.setResponseURL(endpoint.absoluteString, code: 200, headerFields: ["Content-Type": "text/xml"])
        fixture.onBody = { data in
            guard let xml = try? XML.parse(data),
                  let body = try? xml.child("Body"),
                  let op = try? body.child("ActivateNew"),
                  let params = try? op.child("activationParams"),
                  let bundleId = try? params.value("BundleId") else { return false }
            return bundleId == expectedBundleId
        }
        let soapResponse = XML(
            name: "soap:Envelope", attributes: ["xmlns:soap": "http://schemas.xmlsoap.org/soap/envelope/"],
            children: [XML(name: "soap:Body", children: [XML(name: "ActivateNewResponse", children: [
                XML(name: "ActivateNewResult", text: "true"),
                XML(name: "error", children: [XML(name: "Code", text: "0")]),
                XML(name: "activationInfo", children: [
                    XML(name: "Username", text: "eeid@example.test"),
                    XML(name: "OathTokenSecretKey", text: "JBSWY3DPEHPK3PXP"),
                    XML(name: "ConfirmationCode", text: "confirm-123"),
                    XML(name: "TenantId", text: "11111111-1111-1111-1111-111111111111"),
                    XML(name: "AzureObjectId", text: "22222222-2222-2222-2222-222222222222"),
                    XML(name: "RoutingHint", text: "")
                ])
            ])])]
        )
        fixture.setResponseData(Data(soapResponse.encoded.utf8))
        MSIDTestURLSession.add(fixture)
        let result = try await client.activate(
            code: "123456789", endpoint: endpoint,
            token: "apns2-0102", deviceName: "Test iPhone"
        )
        XCTAssertEqual(result.bundleId, expectedBundleId)
        XCTAssertNil(result.replicationScope)
        XCTAssertNil(result.routingHint)
        XCTAssertNil(result.countryCode)
    }

    func testEEIDEnrollmentWithoutGroupKey_followedByTokenChangeDiscoveryChallengeAndDecision() async throws {
        typealias XML = MSALNativeAuthMFAXml
        let client = MSALNativeAuthSASEEIDClient()
        var account = try eeidEnhancedAccount()
        account.groupKey = ""
        MSIDTestURLSession.clearResponses()
        defer {
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
            MSIDTestURLSession.clearResponses()
        }

        // 1. CompleteDeviceTokenChangeV2: omits groupKey & username in request, accepts omission in response.
        let newToken = "apns2-0304"
        addEEIDPendingFixture(
            operation: "PhoneAppCompleteDeviceTokenChangeV2Request", account: account,
            requestFields: [
                XML(name: "accounts", children: [XML(name: "account", children: [
                    XML(name: "azureObjectId", text: account.objectId), XML(name: "azureTenantId", text: account.tenantId),
                    XML(name: "oathCode", text: try MSALNativeAuthSASProof.validation(secret: account.secret, counter: 42)),
                    XML(name: "phoneAppDetailId", text: account.phoneAppDetailId)
                ])]),
                XML(name: "newDeviceToken", text: newToken),
                XML(name: "version", text: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
            ],
            responseFields: [
                XML(name: "deviceTokenChangeResult", text: "1"),
                XML(name: "accountValidationResults", children: [XML(name: "accountValidationResult", children: [
                    XML(name: "phoneAppDetailId", text: account.phoneAppDetailId),
                    XML(name: "azureTenantId", text: account.tenantId),
                    XML(name: "azureObjectId", text: account.objectId),
                    XML(name: "validationResult", text: "Success")
                ])])
            ]
        )
        try await client.completeDeviceTokenChange(account: account, token: newToken, counter: 42, endpoint: account.endpoint)

        // 2. CheckForAuthentication: sends previousDeviceToken, accepts omitted groupKey, returns nil on empty padUrl.
        addEEIDPendingFixture(
            operation: "PhoneAppCheckForAuthentication", account: account,
            requestFields: [
                XML(name: "dosPreventer", text: account.dosPreventer),
                XML(name: "deviceToken", text: account.activatedToken, attributes: ["notificationType": "apns"]),
                XML(name: "previousDeviceToken", text: "apns2-prev", attributes: ["notificationType": "apns"]),
                XML(name: "version", text: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
            ],
            responseFields: [
                XML(name: "checkForAuthenticationResult", text: "1"),
                XML(name: "username", text: account.username), XML(name: "phoneAppDetailId", text: account.phoneAppDetailId),
                XML(name: "padUrl", text: account.endpoint.absoluteString), XML(name: "oathCounter", text: "42")
            ]
        )
        let pending = try await client.checkForAuthentication(
            account: account, previousToken: "apns2-prev", endpoint: account.endpoint
        )
        XCTAssertEqual(pending?.groupKey, "")
        XCTAssertEqual(pending?.registrationId, account.phoneAppDetailId)

        // 3. PhoneAppAuthentication: omitted isAppLockRequired defaults to false; accountName populated.
        addEEIDPendingFixture(
            operation: "PhoneAppAuthentication", account: account,
            requestFields: [
                XML(name: "phoneAppContext", children: [
                    XML(name: "guid"), XML(name: "oathCode", text: try MSALNativeAuthSASProof.validation(secret: account.secret, counter: 42)),
                    XML(name: "needDosPreventer", text: "yes"), XML(name: "deviceToken", text: account.activatedToken),
                    XML(name: "version", text: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                    XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
                ])
            ],
            responseFields: [
                XML(name: "guid", text: guid), XML(name: "oathCounter", text: "42"),
                XML(name: "dosPreventer", text: account.dosPreventer),
                XML(name: "phoneAppInfo", children: [
                    XML(name: "tenantId", text: account.tenantId), XML(name: "azureObjectId", text: account.objectId),
                    XML(name: "phoneAppDetailId", text: account.phoneAppDetailId), XML(name: "sasSessionId", text: "eeid-session"),
                    XML(name: "phoneAppAccountName", text: "EEID Account"), XML(name: "userCredentialPolicy", text: "EgIoAg==")
                ])
            ]
        )
        let challenge = try await client.fetchAuthenticationChallenge(
            guid: "", token: account.activatedToken, account: account, counter: 42, endpoint: account.endpoint
        )
        XCTAssertFalse(challenge.requiresAppLock)
        XCTAssertEqual(challenge.accountName, "EEID Account")
        XCTAssertTrue(challenge.requiresNumberMatching)

        // 4. EEID override: authenticationResult(approved: true) is always rejected.
        do {
            try await client.authenticationResult(
                challenge: challenge, token: account.activatedToken, account: account,
                approved: true, endpoint: account.endpoint, appLockEvidence: .notUsed
            )
            XCTFail("EEID must reject non-number-matching approval")
        } catch {
            XCTAssertEqual(error as? Failure, .unsupportedPolicy)
        }
    }

    private func submitEEIDNumberMatchingFixture(
        code: String?,
        identityField: String? = nil,
        identityReplacement: String? = nil,
        envelopeSuccess: Bool = true,
        transportError: Error? = nil,
        enhancedPush: Bool = false,
        deny: Bool = false,
        requiresAppLock: Bool = false,
        appLockEvidence: MSALNativeAuthMFAAppLockEvidence = .notUsed,
        expectedAppLockUsed: Bool = false,
        expectsRequest: Bool = true,
        appLock: MSALNativeAuthMFAAppLockConfiguration = .init()
    ) async throws -> MSALNativeAuthMFADecision {
        typealias XML = MSALNativeAuthMFAXml
        MSIDTestURLSession.clearResponses()
        defer {
            XCTAssertTrue(MSIDTestURLSession.noResponsesLeft())
            MSIDTestURLSession.clearResponses()
        }
        let correlationId = try XCTUnwrap(UUID(uuidString: guid))
        let endpoint = try XCTUnwrap(URL(
            string: "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc"
        ))
        let deviceToken = "apns2-0102"
        var account = try eeidNotificationAccount()
        account.endpoint = endpoint
        account.activatedToken = deviceToken
        account.bundleId = try XCTUnwrap(Bundle.main.bundleIdentifier)
        let context: [String: Any] = [
            "guid": guid, "registrationId": account.phoneAppDetailId, "tenantId": account.tenantId,
            "objectId": account.objectId, "sasSessionId": "unit-test-session", "counter": 42,
            "endpoint": endpoint.absoluteString,
            "tokenDigest": "49bf49e9b033068bfa5aad3e5d7c9d1325900d17b2f32faa067ec7708b31f04e"
        ]
        let challenge = MSALNativeAuthSASAuthenticationResult(
            guid: guid, registrationId: account.phoneAppDetailId, tenantId: account.tenantId, objectId: account.objectId,
            replicationScope: account.replicationScope, routingHint: account.routingHint, countryCode: account.countryCode,
            dosPreventer: account.dosPreventer, requiresNumberMatching: true, policySupported: true,
            serverContext: try JSONSerialization.data(withJSONObject: context), requiresAppLock: requiresAppLock
        )
        var identity = [
            "azureObjectId": account.objectId, "tenantId": account.tenantId, "username": account.username
        ]
        if let identityField {
            identity[identityField] = identityReplacement
        }
        var responseFields = identity.sorted { $0.key < $1.key }.map { XML(name: $0.key, text: $0.value) }
        if let code {
            responseFields.append(XML(name: deny ? "authenticationResultResult" : "validationResult", text: code))
        }
        let response = XML(name: "pfpMessage", attributes: ["version": "1.6"], children: [
            XML(name: "response", attributes: ["request-id": correlationId.uuidString.lowercased()], children: [
                XML(name: "status", attributes: ["disposition": envelopeSuccess ? "success" : "fail"], children: [
                    XML(name: "error-id", text: envelopeSuccess ? "0" : "1")
                ]),
                XML(name: deny ? "phoneAppAuthenticationResultResponse" : "phoneAppPinValidationResponse", children: responseFields)
            ])
        ])
        let httpResponse = try XCTUnwrap(HTTPURLResponse(
            url: endpoint, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/xml"]
        ))
        let fixture: MSIDTestURLResponse
        if enhancedPush {
            let dynamicFixture = MSALNativeAuthMFAEEIDResponseFixture()
            dynamicFixture.setRequestURL(endpoint)
            dynamicFixture.setResponseURL(endpoint.absoluteString, code: 200, headerFields: ["Content-Type": "text/xml"])
            dynamicFixture.correlationPlaceholder = correlationId.uuidString.lowercased()
            dynamicFixture.responseBody = response.encoded
            fixture = dynamicFixture
        } else {
            fixture = try XCTUnwrap(MSIDTestURLResponse.request(endpoint, reponse: httpResponse))
        }
        fixture.setResponseData(Data(response.encoded.utf8))
        if let transportError {
            fixture.setError(transportError)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let decisionFields = deny
            ? [XML(name: "authenticationResult", text: "2")]
            : [XML(name: "authenticate", text: "no"), XML(name: "selectedEntropyNumber", text: "12")]
        let request = XML(name: "pfpMessage", attributes: ["version": "1.6"], children: [
            XML(name: "header"),
            XML(name: "request", attributes: [
                "request-id": correlationId.uuidString.lowercased(), "language": "en_us",
                "async": "no", "response-url": "", "synthetic": "no"
            ], children: [
                XML(name: deny ? "phoneAppAuthenticationResultRequest" : "phoneAppPinValidationRequest", children: [
                    XML(name: "phoneAppContext", children: [
                        XML(name: "guid", text: guid), XML(name: "oathCode"),
                        XML(name: "needDosPreventer", text: "no"), XML(name: "deviceToken", text: deviceToken),
                        XML(name: "version", text: version ?? "0"),
                        XML(name: "osVersion", text: ProcessInfo.processInfo.operatingSystemVersionString)
                    ]),
                    XML(name: "oathCounter", text: "42"), XML(name: "completedInteractively", text: "yes"),
                    XML(name: "isAppLockUsed", text: expectedAppLockUsed ? "yes" : "no")
                ] + decisionFields)
            ])
        ])
        if let dynamicFixture = fixture as? MSALNativeAuthMFAEEIDResponseFixture {
            dynamicFixture.expectedBody = request.encoded
        } else {
            fixture.setRequestBody(Data(request.encoded.utf8))
        }
        var expectedHeaders: [String: Any] = [
            "Content-Type": "text/xml; charset=utf-8", "client-request-id": correlationId.uuidString,
            "AppName": try XCTUnwrap(account.bundleId),
            "x-ms-mac-action": deny ? "PhoneAppAuthenticationResult" : "PhoneAppPinValidation",
            "x-ms-client-tenant-id": account.tenantId, "x-ms-client-replication-scope": account.replicationScope,
            "x-ms-routing-hint": account.routingHint, "x-ms-client-tenant-country-code": account.countryCode
        ]
        if enhancedPush {
            expectedHeaders["client-request-id"] = MSIDTestRequireValueSentinel.sentinel()
        }
        expectedHeaders["AppVersion"] = version
        fixture.setRequestHeaders(expectedHeaders)
        if expectsRequest { MSIDTestURLSession.add(fixture) }
        if enhancedPush {
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(
                accounts: [account], activatedToken: deviceToken
            ))
            let manager = MSALNativeAuthMFAManager(sasClient: MSALNativeAuthSASEEIDClient(), storage: storage)
            var payload = eeidEnhancedPayload(account)
            payload["isAppLockRequired"] = requiresAppLock ? "true" : "false"
            let sessions = try await manager.handlePushNotification(payload: payload)
            XCTAssertEqual(sessions.count, 1)
            let session = try XCTUnwrap(sessions.first)
            return try await manager.respond(authSession: session, action: deny ? .deny : .approve(number: "12"), appLock: appLock)
        }
        return try await MSALNativeAuthMFARequestContext.$correlationId.withValue(correlationId) {
            if deny {
                try await MSALNativeAuthSASEEIDClient().authenticationResult(
                    challenge: challenge, token: deviceToken, account: account, approved: false, endpoint: endpoint,
                    appLockEvidence: appLockEvidence
                )
                return .denied
            }
            return try await MSALNativeAuthSASEEIDClient().submitNumberMatchingResponse(
                challenge: challenge, token: deviceToken, account: account, number: "12", endpoint: endpoint,
                appLockEvidence: appLockEvidence
            )
        }
    }

    private func eeidNotificationAccount() throws -> MSALNativeAuthMFAAccountRecord {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(
            string: "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc"
        ))
        account.replicationScope = "test-scope"
        account.routingHint = "test-route"
        account.countryCode = "US"
        return account
    }

    private func eeidTokenChangePayload() -> [AnyHashable: Any] {
        [
            "type": "validate", "guid": "ABCDEFAB-2222-3333-4444-555555555555",
            "url": "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc",
            "validationScenario": "DeviceTokenChangeV2", "oathCounter": "7",
            "tenantId": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
            "replicationScope": "test-scope", "routingHint": "test-route", "countryCode": "US"
        ]
    }

    private func eeidValidationNotification(
        _ payload: [AnyHashable: Any],
        client: any MSALNativeAuthSASClient
    ) throws -> MSALNativeAuthSASValidationNotification {
        let parsed = try MSALNativeAuthMFANotification.parse(payload, validateEndpoint: client.notificationEndpoint)
        guard case .validation(let notification)? = parsed else {
            throw Failure.unexpectedNotification
        }
        return notification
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
            XCTAssertTrue(decoded.activatedToken.isEmpty)
            storage.state.withValue {
                $0.stored = MSALNativeAuthMFAStoredState(accounts: [decoded], activatedToken: token, previousToken: "previous")
            }
            let sut = try makeManager()
            try await sut.updatePushRegistration(deviceToken: Data([0]), apnsEnvironment: .production)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, token)
            XCTAssertEqual(storage.state.snapshot.stored.previousToken, "previous")
        }
        XCTAssertFalse(sas.state.snapshot.calls.contains {
            if case .startTokenChange = $0 { return true }
            return false
        })
    }

    func testUpdatePushRegistration_whenEmptyAccountStartFails_shouldRetryV2AfterRestart() async throws {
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
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, "previous")
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)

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
        try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, expectedToken, .production, endpoint),
            .startTokenChange(account.phoneAppDetailId, expectedToken, .production, endpoint),
            .notificationEndpoint,
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, endpoint)
        ])
    }

    func testTokenStorage_whenMissingTokenMigrationSaveFails_shouldReportStorageFailure() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue {
            $0.stored.accounts[0].activatedToken = ""
            $0.saveError = Failure.storageFailure(status: -1)
        }
        let sut = try makeManager()
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([0]), apnsEnvironment: .production)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
    }

    func testTokenStorage_whenNoAccounts_shouldRotateGlobalPairAndRetainEnvironmentIdentity() async throws {
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored = MSALNativeAuthMFAStoredState() }
        let sut = try makeManager()
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)
        XCTAssertNil(storage.state.snapshot.stored.previousToken)
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        let saved = storage.state.snapshot.stored
        XCTAssertEqual(saved.activatedToken, "apns2-01")
        XCTAssertEqual(saved.previousToken, "sb-apns2-01")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 2)
        let decoded = try JSONDecoder().decode(MSALNativeAuthMFAStoredState.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded.activatedToken, "apns2-01")
        XCTAssertEqual(decoded.previousToken, "sb-apns2-01")
    }

    func testTokenStorage_whenGlobalWriteFails_shouldKeepObservationOnlyUntilRestart() async throws {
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
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        storage.state.withValue { $0.saveError = nil }
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let restarted = try makeManager()
        _ = try await restarted.handlePushNotification(payload: sas.notificationPayload())
        let fetchedTokens = sas.state.snapshot.calls.compactMap { call -> String? in
            if case .authentication(_, let token, _, _, _) = call { return token }
            return nil
        }
        XCTAssertEqual(fetchedTokens, ["apns2-01", token])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, token)
    }

    func testTokenStorage_whenGlobalChanges_shouldUpdateAllAccountsAndUseGlobalPredecessor() async throws {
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
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [expectedToken, expectedToken])
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testTokenStorage_whenAccountSaveFailsAndGlobalAlreadyMatches_shouldKeepConfirmedTokenInMemory() async throws {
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
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        _ = try await sut.pullPendingNotifications()
        let restarted = try makeManager()
        _ = try await restarted.pullPendingNotifications()
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), [expectedToken, token])
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, token)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
    }

    func testTokenStorage_whenEnrolling_shouldInitializeOnlyMissingGlobalToken() async throws {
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
            XCTAssertEqual((saveError as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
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
            _ = try await sut.registerAuthMethod(registrationParameters: parameters)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
            XCTAssertEqual(storage.state.snapshot.stored.activatedToken, global ?? expectedToken)
            XCTAssertEqual(storage.state.snapshot.stored.previousToken, previous)
        }
    }

    func testPendingTokenProjection_shouldPrecedeGroupingAndPreserveAccountIdentity() async throws {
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
            $0.projectGlobalToken = true
            $0.groupPendingByToken = true
            $0.discoveries = [.success(nil)]
        }
        let sut = try makeManager()
        let sessions = try await sut.pullPendingNotifications()
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), ["global-token"])
        XCTAssertEqual(sas.state.snapshot.calls, [.discover(account.phoneAppDetailId, "global-previous", endpoint)])
        XCTAssertEqual(storage.state.snapshot.stored.accounts, [account, second])
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)

        let pending = try makePendingAuthentication()
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.discoveries = [.success(pending)]
            $0.authentications = [.success(challenge)]
        }
        let discovered = try await sut.pullPendingNotifications()
        XCTAssertEqual(discovered.count, 1)
        XCTAssertEqual(sas.state.snapshot.authenticationAccounts, [account])
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), ["global-token", "global-token"])
    }

    func testPendingTokenProjection_whenClientDoesNotOptIn_shouldPreservePerAccountToken() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.activatedToken = "global-token" }
        sas.state.withValue { $0.discoveries = [.success(nil)] }
        let sut = try makeManager()
        _ = try await sut.pullPendingNotifications()
        XCTAssertEqual(sas.state.snapshot.pendingQueryAccounts.map(\.activatedToken), [token])
    }

    func testTokenStorage_whenEnrollingAfterEmptyAccountValidationFails_shouldRequireV2AfterRestart() async throws {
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
        let error = await captureMFAOperationError {
            try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        XCTAssertNil(storage.state.snapshot.stored.activatedToken)
        XCTAssertEqual(storage.state.snapshot.stored.accounts[0].activatedToken, "")
        XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, replacementToken, .production, endpoint)
        ])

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
        let registration = try await sut.registerAuthMethod(
            registrationParameters: parameters
        )
        XCTAssertEqual(registration.registrationId, newRegistrationId)
        let enrolledState = storage.state.snapshot
        XCTAssertEqual(enrolledState.stored.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId, newRegistrationId])
        XCTAssertEqual(enrolledState.stored.accounts.map(\.activatedToken), ["", replacementToken])
        XCTAssertNil(enrolledState.stored.activatedToken)
        XCTAssertNil(enrolledState.stored.previousToken)
        XCTAssertEqual(enrolledState.saveAttempts.count, 1)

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
        try await restarted.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)

        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, replacementToken, .production, endpoint),
            .notificationEndpoint,
            .completeTokenChange(account.phoneAppDetailId, replacementToken, 7, endpoint),
            .startTokenChange(newRegistrationId, replacementToken, .production, endpoint),
            .notificationEndpoint,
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
            .notificationEndpoint,
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, endpoint),
            .startTokenChange(second.phoneAppDetailId, expectedToken, .production, endpoint),
            .notificationEndpoint,
            .completeTokenChange(second.phoneAppDetailId, expectedToken, 7, endpoint)
        ])
    }

    func testUpdatePushRegistration_whenStartFails_shouldContinueAndRetryOnSameManager() async throws {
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
            let error = await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .production)
            }
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .transportFailure)
        }

        XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.activatedToken), [token, token])
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, "apns2-01")
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, token)
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .startTokenChange(let id, _, _, _) = call { return id }
            return nil
        }, [account.phoneAppDetailId, second.phoneAppDetailId, account.phoneAppDetailId, second.phoneAppDetailId])
    }

    func testUpdatePushRegistration_whenConfirmedSaveFails_shouldRetainSuccessAndContinue() async throws {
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
            .notificationEndpoint,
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
            .notificationEndpoint,
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, endpoint),
            .startTokenChange(second.phoneAppDetailId, expectedToken, .production, endpoint),
            .notificationEndpoint,
            .completeTokenChange(second.phoneAppDetailId, expectedToken, 7, endpoint)
        ])

        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge), .success(challenge)]
        }
        _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let restarted = try makeManager()
        _ = try await restarted.handlePushNotification(payload: sas.notificationPayload())
        XCTAssertEqual(sas.state.snapshot.calls.compactMap { call -> String? in
            if case .authentication(_, let token, _, _, _) = call { return token }
            return nil
        }, ["apns2-02", expectedToken])
    }

    func testRegistrationParameters_whenManualOrQR_shouldExposeSameCodeAndURL() throws {
        let url = "https://mobileappcommunicator.auth.microsoft.com/eeid/mac/MobileAppCommunicator.svc/123456789/Test/PfPaWs.asmx"
        let manual = MSALNativeAuthMFARegistrationParameters(activationCode: " A+B ", activationURL: " \(url) ")
        XCTAssertEqual(manual.activationCode, "A+B")
        XCTAssertEqual(manual.activationURL?.absoluteString, url)
        let links = [
            "custom://activate_account?code=A%2BB&url=\(url)",
            "https://login.microsoftonline.com/authenticatorApp/activateAccount?accountType=mfa&code=A%2BB&url=\(url)"
        ]
        for link in links {
            let qr = MSALNativeAuthMFARegistrationParameters(qrCode: link)
            XCTAssertEqual(qr.activationCode, manual.activationCode)
            XCTAssertEqual(qr.activationURL, manual.activationURL)
        }
        let endpoint = try XCTUnwrap(manual.activationURL)
        XCTAssertEqual(try MSALNativeAuthSASEEIDClient().activationEndpoint(endpoint), endpoint)
    }

    func testRegistrationParameters_whenMalformed_shouldFailBeforeStorageOrSAS() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let manager = try makeManager()
        let url = "https://sas.microsoft.com/activation"
        for parameters in [
            MSALNativeAuthMFARegistrationParameters(qrCode: "custom://activate_account?code=a&code=b&url=\(url)"),
            MSALNativeAuthMFARegistrationParameters(qrCode: "https://example.test/activateAccount?code=a&url=\(url)"),
            MSALNativeAuthMFARegistrationParameters(activationCode: "  ", activationURL: url),
            MSALNativeAuthMFARegistrationParameters(activationCode: "a", activationURL: "relative")
        ] {
            XCTAssertNil(parameters.activationCode)
            XCTAssertNil(parameters.activationURL)
            let error = await captureMFAOperationError { try await manager.registerAuthMethod(registrationParameters: parameters) }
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
        XCTAssertEqual(sas.state.snapshot.calls, [.activationEndpoint])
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
                username: account.username, secret: account.secret, confirmationCode: "unit-test-confirmation",
                tenantId: account.tenantId, objectId: account.objectId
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
        XCTAssertEqual(saved.stored.accounts.first?.activatedToken, token)
        XCTAssertEqual(saved.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"), .notificationEndpoint,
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
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"), .notificationEndpoint,
            .validate(guid, token, endpoint), .notificationEndpoint, .confirm("unit-test-confirmation", endpoint)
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
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"), .notificationEndpoint,
            .notificationEndpoint, .notificationEndpoint, .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .notificationEndpoint, .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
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
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"), .notificationEndpoint,
            .validate(guid, token, endpoint), .notificationEndpoint, .activationEndpoint
        ])
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(sas.state.snapshot.calls, callsBeforeRetry + [
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .notificationEndpoint, .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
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
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"), .notificationEndpoint, .notificationEndpoint,
            .activationEndpoint, .activate("fresh-activation", endpoint, token, "Unit Test Device")
        ])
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
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device")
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

        let error = await captureMFAOperationError { try await sut.registerAuthMethod(registrationParameters: activation) }
        let afterFailure = storage.state.snapshot
        storage.state.withValue { $0.saveError = nil }
        let freshActivation = MSALNativeAuthMFARegistrationParameters(activationCode: "fresh-activation", activationURL: endpoint.absoluteString)
        let result = try await sut.registerAuthMethod(
            registrationParameters: freshActivation
        )

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertTrue(afterFailure.stored.accounts.isEmpty)
        XCTAssertEqual(afterFailure.saveAttempts.count, 1)
        XCTAssertEqual(afterFailure.saveAttempts.first?.accounts.first?.phoneAppDetailId, account.phoneAppDetailId)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .notificationEndpoint, .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint),
            .activationEndpoint, .activate("fresh-activation", endpoint, token, "Unit Test Device"),
            .notificationEndpoint, .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenCancelledDuringConfirmation_shouldPersistSuccessWithoutAllowingOverlap() async throws {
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

        let registration = Task { try await sut.registerAuthMethod(registrationParameters: activation) }
        let result = try await registration.value

        XCTAssertEqual((overlap.snapshot as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertEqual(writesAtConfirmation.snapshot, 0)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.secret, account.secret)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .notificationEndpoint, .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint), .activationEndpoint
        ])
    }

    func testRegisterAuthMethod_whenAddingRegistration_shouldPreserveExistingAccountAndGlobalHistory() async throws {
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

        let orphanedPush = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let result = try await sut.registerAuthMethod(
            registrationParameters: activation
        )

        let saved = storage.state.snapshot.stored
        XCTAssertEqual((orphanedPush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(result.registrationId, "new-registration")
        XCTAssertEqual(saved.accounts.map(\.phoneAppDetailId), [account.phoneAppDetailId, "new-registration"])
        XCTAssertEqual(saved.accounts.first?.secret, account.secret)
        XCTAssertEqual(saved.activatedToken, token)
        XCTAssertEqual(saved.previousToken, "previous-token")
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .notificationEndpoint, .activationEndpoint, .activate("fresh-activation", endpoint, token, "Unit Test Device"),
            .notificationEndpoint, .validate(guid, token, endpoint), .confirm("fresh-confirmation", endpoint)
        ])
    }

    func testRegisterAuthMethod_whenCancelledDuringGrace_shouldDiscardPendingStateAndAllowFreshEnrollment() async throws {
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

        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(afterCancellation.saveAttempts.isEmpty)
        XCTAssertTrue(afterCancellation.stored.accounts.isEmpty)
        XCTAssertEqual((latePush as? MSALNativeAuthMFAError)?.reason, .unexpectedNotification)
        XCTAssertEqual(result.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"), .notificationEndpoint,
            .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"),
            .notificationEndpoint, .validate(guid, token, endpoint), .confirm("unit-test-confirmation", endpoint)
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

    func testHandlePushNotification_whenChallengeValid_shouldPersistRoutingAndReuseSession() async throws {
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
        XCTAssertTrue(session === second.first)
        XCTAssertEqual(session.registrationId, account.phoneAppDetailId)
        let saved = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
        XCTAssertEqual(saved.replicationScope, "test-scope")
        XCTAssertEqual(saved.routingHint, "test-route")
        XCTAssertEqual(saved.countryCode, "US")
        XCTAssertEqual(saved.dosPreventer, "updated-test-dos")
        XCTAssertEqual(sas.state.snapshot.calls, [
            .notificationEndpoint, .authentication(guid, token, nil, nil, endpoint), .notificationEndpoint
        ])
    }

    func testHandlePushNotification_whenGuidCaseDiffers_shouldReuseSessionAndPreserveWireValues() async throws {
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

            let first = try await sut.handlePushNotification(payload: sas.notificationPayload())
            let repeated = try await sut.handlePushNotification(payload: sas.notificationPayload())
            sas.state.withValue { $0.notification = .success(.authentication(guid: responseGuid, endpoint: endpoint)) }
            let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
            let polled = try await sut.pullPendingNotifications()

            let session = try XCTUnwrap(first.first)
            XCTAssertEqual(session.guid, responseGuid)
            XCTAssertTrue(session === repeated.first)
            XCTAssertTrue(session === duplicate.first)
            XCTAssertTrue(session === polled.first)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)
            XCTAssertEqual(sas.state.snapshot.calls, [
                .notificationEndpoint, .authentication(requestGuid, token, nil, nil, endpoint),
                .notificationEndpoint, .notificationEndpoint, .discover(account.phoneAppDetailId, nil, endpoint),
                .authentication("", token, account.phoneAppDetailId, 7, endpoint)
            ])
        }
    }

    func testEnhancedPush_whenGuidCaseDiffersDuringFetch_shouldReconcileWithOriginalSession() async throws {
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

        let fetchedSessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
        sas.state.withValue { $0.notification = .success(.authentication(guid: upper, endpoint: endpoint)) }
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())

        let session = try XCTUnwrap(nestedSession.snapshot)
        XCTAssertEqual(session.guid, lower)
        XCTAssertTrue(session === fetchedSessions.first)
        XCTAssertTrue(session === duplicate.first)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .notificationEndpoint, .authentication(upper, token, nil, nil, endpoint),
            .notificationEndpoint, .enhancedAuthentication(lower, token, endpoint), .notificationEndpoint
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
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        var third = account
        third.phoneAppDetailId = "registration-three"
        third.endpoint = try XCTUnwrap(URL(string: "https://other.example.test/validation"))
        storage.state.withValue { $0.stored.accounts = [account, second, third] }
        for shared in [true, false] {
            sas.state.withValue {
                $0.calls = []
                $0.sharePendingQueries = shared
                $0.discoveries = [.success(nil), .success(nil), .success(nil)]
            }
            let sut = try makeManager()
            let sessions = try await sut.pullPendingNotifications()
            XCTAssertTrue(sessions.isEmpty)
            let discoveries = sas.state.snapshot.calls.filter { if case .discover = $0 { return true }; return false }
            var expected: [MSALNativeAuthMFASASClientMock.Call] = [.discover(account.phoneAppDetailId, nil, account.endpoint)]
            if !shared { expected.append(.discover(second.phoneAppDetailId, nil, second.endpoint)) }
            expected.append(.discover(third.phoneAppDetailId, nil, third.endpoint))
            XCTAssertEqual(discoveries, expected)
        }
    }

    func testPullPendingNotifications_whenRecognizedDetailsUnavailable_shouldFinishEmptyWithoutCheckingNextAccount() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let pending = try makePendingAuthentication()
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        let expired = Failure.serviceFailure(operation: "PhoneAppAuthentication", code: "Expired")
        let unsupported = try makeChallenge(policySupported: false)
        let outcomes: [Result<MSALNativeAuthSASAuthenticationResult, Error>] = [.failure(expired), .success(unsupported)]
        for outcome in outcomes {
            sas.state.withValue {
                $0.calls = []
                $0.suppressedPendingError = expired
                $0.discoveries = [.success(pending), .failure(Failure.transportFailure)]
                $0.authentications = [outcome, outcome]
                $0.notification = .success(.authentication(guid: pending.guid, endpoint: pending.endpoint))
            }
            let sut = try makeManager()
            let sessions = try await sut.pullPendingNotifications()
            XCTAssertTrue(sessions.isEmpty)
            XCTAssertEqual(sas.state.snapshot.discoveries.count, 1)
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
            let pushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            XCTAssertNotNil(pushError, "Polling suppression must not change push handling")
        }
    }

    func testPullPendingNotifications_whenOtherDetailsFail_shouldPropagateWithoutCheckingNextAccount() async throws {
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
                $0.suppressedPendingError = .serviceFailure(operation: "PhoneAppAuthentication", code: "Expired")
            }
            let sut = try makeManager()
            let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }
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
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let pending = try makePendingAuthentication()
        let challenge = try makeChallenge()
        var second = account
        second.phoneAppDetailId = "registration-two"
        storage.state.withValue { $0.stored.accounts.append(second) }
        sas.state.withValue {
            $0.discoveries = [.success(nil), .success(pending)]
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()
        let sessions = try await sut.pullPendingNotifications()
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
            let failure = await captureMFAOperationError {
                try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)
            }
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
        let operation = Task { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let sessions = try await operation.value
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
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let pending = try makePendingAuthentication()
        let challenge = try makeChallenge()
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -50) }
        sas.state.withValue {
            $0.discoveries = [.success(pending)]
            $0.authentications = [.success(challenge)]
            $0.suppressedPendingError = .serviceFailure(operation: "PhoneAppAuthentication", code: "Expired")
        }
        let sut = try makeManager()
        let sessions = try await sut.pullPendingNotifications()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.replicationScope, "")
        sas.state.withValue { $0.discoveries = [.success(nil)] }
        _ = try await sut.pullPendingNotifications()
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts.last?.replicationScope, "test-scope")
    }

    func testChallengeMetadata_whenBlankAndUnchanged_shouldPreserveAccountWithoutSaving() async throws {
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
        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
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
            .notificationEndpoint, .authentication(guid, token, nil, nil, endpoint),
            .pin(guid, "42", serverContext)
        ])
    }

    func testRespond_whenNumberRejected_shouldReturnDeniedAndCompleteWithoutAdditionalRequest() async throws {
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

        let decision = try await sut.respond(authSession: session, action: .approve(number: "42"))
        let retry = await captureMFAOperationError {
            try await sut.respond(authSession: session, action: .approve(number: "43"))
        }
        let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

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

            let error = await captureMFAOperationError {
                try await sut.respond(authSession: session, action: .approve(number: "42"))
            }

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

            sas.state.withValue { $0.pin = .success(.approved) }
            if expected == .completedSession {
                let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                let retry = await captureMFAOperationError {
                    try await sut.respond(authSession: session, action: .approve(number: "43"))
                }
                XCTAssertTrue((duplicate as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
                XCTAssertTrue((retry as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
                XCTAssertEqual(sas.state.snapshot.calls.filter {
                    if case .pin = $0 { return true }
                    return false
                }.count, 1)
            } else {
                let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
                XCTAssertTrue(duplicate.first === session)
                let retry = try await sut.respond(authSession: session, action: .approve(number: "43"))
                XCTAssertEqual(retry, .approved)
            }
        }
    }

    func testRespond_whenRegistrationReplacedDuringAcknowledgment_shouldPreserveReservationAndReplacement() async throws {
        try await assertDecisionPreservesReplacement(serviceReportsCompletion: false)
    }

    func testRespond_whenDecisionSettlesBeforeReplacement_shouldClearOnlyReplacedRegistrationHistory() async throws {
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
                    let error = await captureMFAOperationError { try await sut.respond(authSession: original, action: action) }
                    XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
                } else {
                    let decision = try await sut.respond(authSession: original, action: action)
                    XCTAssertEqual(decision, requiresNumberMatching ? .denied : .approved)
                }
                sas.state.withValue { $0.notification = .success(.authentication(guid: reissuedGUID, endpoint: endpoint)) }
                let completed = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                XCTAssertEqual((completed as? MSALNativeAuthMFAError)?.reason, .completedSession)

                let replacementParameters = try configureReplacementEnrollment(sut, account: account)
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
                XCTAssertFalse(replacement === original)
                XCTAssertEqual(replacement.guid, reissuedGUID)
                let stale = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
                XCTAssertEqual((stale as? MSALNativeAuthMFAError)?.reason, .invalidSession)
                let decision = try await sut.respond(authSession: replacement, action: .deny)
                XCTAssertEqual(decision, .denied)

                sas.state.withValue { $0.notification = .success(.authentication(guid: unrelatedGUID, endpoint: endpoint)) }
                let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                XCTAssertEqual((duplicate as? MSALNativeAuthMFAError)?.reason, .completedSession)
                let repeated = await captureMFAOperationError { try await sut.respond(authSession: unrelated, action: .deny) }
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
            XCTAssertTrue(duplicate.first === reissued)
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
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let lower = "abcdefab-cdef-abcd-efab-cdefabcdefab"
        let upper = lower.uppercased()
        let sut = try makeManager()
        let original = try await issueSession(sut, guid: lower)
        sas.state.withValue { $0.notification = .success(.authentication(guid: upper, endpoint: endpoint)) }
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let same = try XCTUnwrap(duplicate.first)
        XCTAssertTrue(same === original)
        let blockedPush = MSALNativeAuthMFAMockState<Error?>(nil)
        let blockedDecision = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = {
                sas.state.withValue { $0.onDecision = nil }
                let pushError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                let decisionError = await captureMFAOperationError { try await sut.respond(authSession: same, action: .deny) }
                blockedPush.withValue { $0 = pushError }
                blockedDecision.withValue { $0 = decisionError }
            }
        }
        let decision = try await sut.respond(authSession: original, action: .deny)
        XCTAssertEqual(decision, .denied)
        XCTAssertTrue((blockedPush.snapshot as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertTrue((blockedDecision.snapshot as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        for spelling in [lower, upper] {
            sas.state.withValue { $0.notification = .success(.authentication(guid: spelling, endpoint: endpoint)) }
            let completed = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            XCTAssertTrue((completed as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        }
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .decision = $0 { return true }
            return false
        }, [.decision(lower, false, serverContext)])
        XCTAssertEqual(original.guid, lower)
    }

    func testRespond_whenExpiredContextPruned_shouldRecognizeOnlyOriginalWithoutRetainingIt() async throws {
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
            XCTAssertTrue((expired as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            XCTAssertEqual((foreign as? MSALNativeAuthMFAError)?.reason, .invalidSession)
            XCTAssertEqual(sas.state.snapshot.calls, callsBeforeResponse)
            XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeCleanup)
            original = nil
            XCTAssertNil(retainedOriginal)
        }
    }

    func testRespond_whenFirstOperationAfterExpiry_shouldReleaseContextWithoutDiscovery() async throws {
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
                let expired = await captureMFAOperationError { [original] in
                    try await sut.respond(authSession: XCTUnwrap(original), action: action)
                }
                XCTAssertTrue((expired as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            }
            XCTAssertEqual(sas.state.snapshot.calls, callsBeforeExpiry)
            XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeExpiry)
            original = nil
            XCTAssertNil(retainedOriginal)
        }
    }

    func testRespond_whenExpiryCleanupRunsDuringSubmission_shouldRetainTerminalReconciliation() async throws {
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
                let error = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
                XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            } else {
                let decision = try await sut.respond(authSession: original, action: .deny)
                XCTAssertEqual(decision, .denied)
            }

            sas.state.withValue {
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(refreshed)]
            }
            let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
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

        sas.state.withValue { $0.decision = .success(()) }
        let result = try await sut.respond(authSession: original, action: .deny)
        XCTAssertEqual(result, .denied)
        let callsAfterCompletion = sas.state.snapshot.calls.count
        let completed = await captureMFAOperationError { try await sut.respond(authSession: original, action: .deny) }
        let reconstructedAfterCompletion = await captureMFAOperationError {
            try await sut.respond(authSession: reconstructed, action: .deny)
        }
        XCTAssertTrue((completed as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertEqual((reconstructedAfterCompletion as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(sas.state.snapshot.calls.count, callsAfterCompletion)
    }

    func testRespond_whenCompletedOriginalReleased_shouldKeepDiscoverySuppressionWithoutRetainingObject() async throws {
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
            let decision = try await sut.respond(
                authSession: XCTUnwrap(original), action: requiresNumberMatching ? .approve(number: "42") : .deny
            )
            XCTAssertEqual(decision, .denied)
            original = nil
            XCTAssertNil(retainedOriginal)
            let callsBeforeDuplicate = sas.state.snapshot.calls.count
            let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            XCTAssertTrue((duplicate as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            XCTAssertEqual(sas.state.snapshot.calls.count, callsBeforeDuplicate + 1)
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
        XCTAssertEqual(callsAfterFailure, 3)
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
        let duplicate = try await issueSession(sut, guid: guid)
        XCTAssertTrue(duplicate === first)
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

        _ = try await sut.respond(authSession: first, action: .approve(number: nil))
        let refetched = try await issueSession(sut, guid: guid)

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

    func testDeleteAuthMethod_whenCancelledBeforeSuccessCallback_shouldRetainLocalState() async throws {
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
            XCTAssertTrue(error is CancellationError)
            XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [registrationId])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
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

            let error = await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)
            }

            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .httpFailure(statusCode: statusCode))
            XCTAssertEqual(storage.state.snapshot.stored.accounts.map(\.phoneAppDetailId), [registrationId])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
            XCTAssertEqual(transport.sendCount.snapshot, 1)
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

    func testDeleteAuthMethod_whenCallbackRepeated_shouldCompleteOnce() async throws {
        let transport = try configureSerializedGraph(
            statusCode: 204, cancellationOrder: .none, duplicateCompletion: true
        )
        let storage = try XCTUnwrap(self.storage)
        let provider = try XCTUnwrap(self.provider)
        let registrationId = try XCTUnwrap(self.account).phoneAppDetailId
        let sut = try makeManager()

        try await sut.deleteAuthMethod(registrationId: registrationId, tokenProvider: provider)

        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertEqual(storage.state.snapshot.saveAttempts.count, 1)
        XCTAssertEqual(transport.sendCount.snapshot, 1)
    }

    func testSASHttpSend_whenResponseWins_shouldPreserveBytesAndPreventNextRequestAfterCancellation() async throws {
        let transport = MSALNativeAuthMFAHttpCompletionMock(
            statusCode: 200, cancellationOrder: .afterCompletion, duplicateCompletion: true
        )
        let next = MSALNativeAuthMFAHttpCompletionMock(statusCode: 200, cancellationOrder: .none)
        let operation = Task {
            let data = try await transport.sendSAS()
            XCTAssertEqual(data, Data("response".utf8))
            return await captureMFAOperationError { try await next.sendSAS() }
        }
        let error = try await operation.value

        XCTAssertTrue(operation.isCancelled)
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(transport.sendCount.snapshot, 1)
        XCTAssertEqual(next.sendCount.snapshot, 0)
    }

    func testSASHttpSend_whenCancellationWins_shouldNotReturnLaterResponse() async throws {
        let transport = MSALNativeAuthMFAHttpCompletionMock(statusCode: 200, cancellationOrder: .beforeCompletion)
        let operation = Task {
            await captureMFAOperationError { try await transport.sendSAS() }
        }
        let error = await operation.value

        XCTAssertTrue(operation.isCancelled)
        XCTAssertTrue(error is CancellationError)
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

    func testMFAHttpSend_whenTimeoutRacesCancellation_shouldKeepArbitratedOutcome() async throws {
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
                if order == .beforeCompletion {
                    XCTAssertTrue(error is CancellationError)
                } else {
                    XCTAssertEqual(error as? Failure, .transportTimedOut)
                }
                XCTAssertEqual(transport.sendCount.snapshot, 1)
            }
        }
    }

    func testTokenStorage_whenLastRegistrationDeleted_shouldClearGlobalsButRetainHostObservation() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let parameters = MSALNativeAuthMFARegistrationParameters(activationCode: "activation", activationURL: endpoint.absoluteString)
        let parameters = graph.state.snapshot.parameters
        provider.state.withValue {
            $0.result = .success(MSALTokenProviderResult(
                accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
                scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
                authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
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
        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        XCTAssertNil(storage.state.snapshot.stored.activatedToken)
        XCTAssertNil(storage.state.snapshot.stored.previousToken)
        let restarted = try makeManager()
        let restartError = await captureMFAOperationError {
            try await restarted.registerAuthMethod(registrationParameters: parameters)
        }
        let sameManagerError = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: parameters)
        }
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
        XCTAssertTrue(graph.state.snapshot.tokens.first === tokenResult)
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
            accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .failure(Failure.invalidDeletionToken) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertEqual(failure.reason, .invalidDeletionToken)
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
            scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
            authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
        )
        provider.state.withValue { $0.result = .success(tokenResult) }
        graph.state.withValue { $0.result = .failure(Failure.deletionAccountMismatch) }
        let sut = try makeManager()

        // Act
        let error = await captureMFAOperationError {
            try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
        }

        // Assert
        let failure = try XCTUnwrap(error as? MSALNativeAuthMFAError)
        XCTAssertEqual(failure.reason, .deletionAccountMismatch)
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
                XCTAssertEqual(provider.state.snapshot.requests.count, 2)
                XCTAssertTrue(graph.state.snapshot.tokens.isEmpty)
            }
        }

        let decision = try await sut.respond(authSession: original, action: .deny)

        XCTAssertEqual(decision, .denied)
        XCTAssertEqual(deletionErrors.snapshot.count, 2)
        for error in deletionErrors.snapshot {
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        }
        let reissued = try XCTUnwrap(replacement.snapshot)
        XCTAssertFalse(reissued === original)
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
        XCTAssertTrue(duplicate.first === reissued)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.secret, "replacement-secret")

        try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)

        XCTAssertEqual(provider.state.snapshot.requests.count, 3)
        XCTAssertEqual(graph.state.snapshot.tokens.count, 1)
        XCTAssertTrue(storage.state.snapshot.stored.accounts.isEmpty)
        let staleError = await captureMFAOperationError { try await sut.respond(authSession: reissued, action: .deny) }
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
            .notificationEndpoint, .authentication(guid, token, nil, nil, endpoint)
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

                let error = await captureMFAOperationError {
                    try await sut.registerAuthMethod(registrationParameters: activation)
                }
                let validationCalls: [MSALNativeAuthMFASASClientMock.Call] = [
                    .activationEndpoint, .activate("unit-test-activation", endpoint, token, "Unit Test Device"), .notificationEndpoint,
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
        let expectedToken = "sb-apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        var account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.example.test/validation"))
        let unrelated = try XCTUnwrap(URL(string: "https://unrelated.example.test/validation"))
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
                for notification in notifications {
                    sas.state.withValue { $0.notification = .success(.validation(notification)) }
                    let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                    rejected.withValue { $0.append(error) }
                }
                XCTAssertFalse(sas.state.snapshot.calls.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }

        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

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
        let expectedToken = "sb-apns2-01"
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.example.test/validation"))
        let unrelated = try XCTUnwrap(URL(string: "https://unrelated.example.test/validation"))
        XCTAssertNotEqual(unrelated.host, account.endpoint.host)
        XCTAssertNotEqual(unrelated.host, routed.host)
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
                let beforePush = storage.state.snapshot

                let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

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

                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())
                XCTAssertTrue(sessions.isEmpty)
            }
        }

        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.activatedToken, expectedToken)
        XCTAssertEqual(storage.state.snapshot.stored.previousToken, account.activatedToken)
        XCTAssertEqual(storage.state.snapshot.stored.activatedToken, expectedToken)
        XCTAssertEqual(sas.state.snapshot.resolvedAccounts.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .startTokenChange(account.phoneAppDetailId, expectedToken, .sandbox, routed),
            .notificationEndpoint,
            .notificationEndpoint,
            .completeTokenChange(account.phoneAppDetailId, expectedToken, 7, routed)
        ])
    }

    func testUpdatePushRegistration_whenV2EvidenceMissing_shouldRejectWithoutConsumingAttempt() async throws {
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
                for notification in invalid {
                    sas.state.withValue { $0.notification = .success(.validation(notification)) }
                    let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
                    rejected.withValue { $0.append(error) }
                }
                XCTAssertFalse(sas.state.snapshot.calls.contains {
                    if case .completeTokenChange = $0 { return true }
                    return false
                })
                sas.state.withValue { $0.notification = .success(.validation(matching)) }
                _ = try await sut.handlePushNotification(payload: sas.notificationPayload())
            }
        }

        try await sut.updatePushRegistration(deviceToken: Data([1]), apnsEnvironment: .sandbox)

        XCTAssertEqual(rejected.snapshot.count, invalid.count)
        XCTAssertTrue(rejected.snapshot.allSatisfy { ($0 as? MSALNativeAuthMFAError)?.reason == .unexpectedNotification })
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .completeTokenChange = $0 { return true }
            return false
        }.count, 1)
    }

    func testValidationRouting_whenOnlySomeStoredFieldsAreEmpty_shouldRequireTheNonemptyFields() throws {
        var account = try XCTUnwrap(self.account)
        account.replicationScope = ""
        account.routingHint = "route"
        account.countryCode = ""
        let endpoint = try XCTUnwrap(self.endpoint)
        let omitted = MSALNativeAuthSASValidationNotification(
            guid: guid, endpoint: endpoint, scenario: .tokenChange, counter: 7, tenantId: account.tenantId
        )
        XCTAssertThrowsError(try omitted.validateTokenChange(for: account)) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }

        var partial = omitted
        partial.routingHint = "route"
        XCTAssertNoThrow(try partial.validateTokenChange(for: account))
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
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        var account = try XCTUnwrap(self.account)
        let routed = try XCTUnwrap(URL(string: "https://routed.example.test/validation"))
        let updated = try XCTUnwrap(URL(string: "https://updated.example.test/validation"))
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
            let first = try await sut.pullPendingNotifications()
            sas.state.withValue { $0.resolvedEndpoint = .success(updated) }
            let second = try await sut.pullPendingNotifications()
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
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let challenge = try makeChallenge()
        let updated = try XCTUnwrap(URL(string: "https://updated.example.test/validation"))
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
        _ = try await sut.pullPendingNotifications()
        _ = try await sut.respond(authSession: session, action: .deny)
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
        XCTAssertEqual(sas.state.snapshot.calls, [.activationEndpoint])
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
            let response = legacyNumberMatchingFixture(resultElements: "<validationResult>\(code)</validationResult>")
            let requests = MSALNativeAuthMFAMockState<Int>(0)
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in
                requests.withValue { $0 += 1 }
                withUnsafeCurrentTask { $0?.cancel() }
                return response
            })
            let operation = Task {
                try await client.submitNumberMatchingResponse(
                    challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
                )
            }
            let decision = try await operation.value
            XCTAssertEqual(decision, expected)
            XCTAssertEqual(requests.snapshot, 1)
        }
    }

    func testLegacyAcceptedResponse_whenCancelledAfterMalformedDelivery_shouldStillValidateBytes() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let token = self.token
        let response = legacyNumberMatchingFixture(resultElements: "<validationResult>invalid</validationResult>")
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return response
        })
        let operation = Task {
            try await client.submitNumberMatchingResponse(
                challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
            )
        }
        do {
            _ = try await operation.value
            XCTFail("Accepted transport bytes still require valid SAS results")
        } catch {
            XCTAssertEqual(error as? Failure, .invalidResponse)
        }
    }

    func testLegacyAcceptedResponse_whenAlreadyCancelled_shouldNotSendNewRequest() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let token = self.token
        let response = legacyNumberMatchingFixture(resultElements: "<validationResult>6</validationResult>")
        let requests = MSALNativeAuthMFAMockState<Int>(0)
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in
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

    func testLegacyPendingTokenProjection_whenGlobalTokenPresent_shouldUseGlobalPairOnWireWithoutChangingAccount() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let response = legacyPendingFixture(code: "101", account: account)
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
            requests.withValue { $0.append(request) }
            return response
        })
        let query = client.pendingAuthenticationAccount(account, activatedToken: "global-activated-token")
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
        let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(request.httpBody))
        let fields = try xml.child("request").child("phoneAppCheckForAuthenticationRequest")
        XCTAssertEqual(try fields.value("deviceToken"), "global-activated-token")
        XCTAssertEqual(try fields.value("previousDeviceToken"), "global-previous-token")
        XCTAssertEqual(try fields.value("dosPreventer"), account.dosPreventer)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-client-tenant-id"), account.tenantId)
    }

    func testLegacyPendingTokenProjection_whenMissingOrEmpty_shouldKeepAccountTokenAndEquivalentWireQueries() throws {
        let account = try XCTUnwrap(self.account)
        let client = MSALNativeAuthSASLegacyClient()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let globalTokens: [String?] = [nil, ""]
        for globalToken in globalTokens {
            let projected = client.pendingAuthenticationAccount(account, activatedToken: globalToken)
            XCTAssertEqual(try encoder.encode(projected), try encoder.encode(account))
        }
        var other = account
        other.activatedToken = "other-account-token"
        XCTAssertFalse(client.canSharePendingAuthenticationQuery(account, with: other))
        let first = client.pendingAuthenticationAccount(account, activatedToken: "global-token")
        let second = client.pendingAuthenticationAccount(other, activatedToken: "global-token")
        XCTAssertTrue(client.canSharePendingAuthenticationQuery(first, with: second))
        other.dosPreventer = "distinct-dos"
        let distinct = client.pendingAuthenticationAccount(other, activatedToken: "global-token")
        XCTAssertFalse(client.canSharePendingAuthenticationQuery(first, with: distinct))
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
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in response })
            let challenge = try await client.fetchAuthenticationChallenge(
                guid: guid, token: token, account: account, counter: nil, endpoint: endpoint
            )
            XCTAssertEqual(challenge.accountName, expected)
            XCTAssertEqual(challenge.registrationId, account.phoneAppDetailId)
            XCTAssertEqual(challenge.tenantId, account.tenantId)
            XCTAssertEqual(challenge.objectId, account.objectId)
            XCTAssertEqual(challenge.dosPreventer, "server-dos")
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
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in response })
            do {
                _ = try await client.fetchAuthenticationChallenge(
                    guid: guid, token: token, account: account, counter: nil, endpoint: endpoint
                )
                XCTFail("Malformed display metadata must not bypass scalar validation")
            } catch {
                XCTAssertEqual(error as? Failure, .invalidResponse)
            }
        }
    }

    func testLegacyChallengeGuid_whenCaseDiffersOrPolling_shouldAcceptAndPreserveWireSpelling() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let lower = "abcdef01-2345-6789-abcd-ef0123456789"
        let mixed = "AbCdEf01-2345-6789-aBcD-eF0123456789"
        for (requestGuid, responseGuid) in [(lower, lower.uppercased()), (mixed, lower), ("", mixed)] {
            let response = legacyChallengeMetadataFixture(account: account, nameElement: "", responseGuid: responseGuid)
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
                requests.withValue { $0.append(request) }
                return response
            })
            let challenge = try await client.fetchAuthenticationChallenge(
                guid: requestGuid, token: token, account: account, counter: nil, endpoint: endpoint
            )
            XCTAssertEqual(challenge.guid, responseGuid)
            XCTAssertEqual(challenge.registrationId, account.phoneAppDetailId)
            XCTAssertEqual(requests.snapshot.count, 1)
            let request = try XCTUnwrap(requests.snapshot.first)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppAuthentication")
            let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(request.httpBody))
            let context = try xml.child("request").child("phoneAppAuthenticationRequest").child("phoneAppContext")
            XCTAssertEqual(try context.value("guid"), requestGuid)
        }
    }

    func testLegacyChallengeGuid_whenMismatchedOrMalformed_shouldRejectResponse() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let valid = "abcdef01-2345-6789-abcd-ef0123456789"
        let cases = [
            (valid, "abcdef01-2345-6789-abcd-ef0123456780"),
            ("not-a-uuid", valid),
            (valid, "not-a-uuid"),
            ("not-a-uuid", "not-a-uuid"),
            ("", "not-a-uuid"),
            ("", "")
        ]
        for (requestGuid, responseGuid) in cases {
            let response = legacyChallengeMetadataFixture(account: account, nameElement: "", responseGuid: responseGuid)
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in response })
            do {
                _ = try await client.fetchAuthenticationChallenge(
                    guid: requestGuid, token: token, account: account, counter: nil, endpoint: endpoint
                )
                XCTFail("Only valid, matching UUIDs or the empty polling request may be accepted")
            } catch {
                XCTAssertEqual(error as? Failure, .invalidResponse)
            }
        }
    }

    private func legacyChallengeMetadataFixture(
        account: MSALNativeAuthMFAAccountRecord, nameElement: String, responseGuid: String? = nil
    ) -> Data {
        Data("""
        <pfpMessage><response><status disposition="success"/><phoneAppAuthenticationResponse>
        <guid>\(responseGuid ?? guid)</guid><dosPreventer>server-dos</dosPreventer><phoneAppInfo mode="standard">
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><username>different@example.test</username>
        <groupKey>\(account.groupKey)</groupKey>\(nameElement)
        <firstEntropyChallenge></firstEntropyChallenge><returnLocationData>no</returnLocationData><isSilent>no</isSilent>
        <tenantId>\(account.tenantId)</tenantId><azureObjectId>\(account.objectId)</azureObjectId><replicationScope></replicationScope>
        </phoneAppInfo></phoneAppAuthenticationResponse></response></pfpMessage>
        """.utf8)
    }

    func testLegacyEndpointResolution_whenScoped_shouldCacheByExactURLAndInvalidateOnlyThatKey() async throws {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let response = legacyEndpointsFixture()
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in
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
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in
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
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
        let client = MSALNativeAuthSASLegacyClient()
        let account = try XCTUnwrap(self.account)
        var equivalent = account
        equivalent.phoneAppDetailId = "other-registration"
        equivalent.objectId = "other-object"
        XCTAssertTrue(client.canSharePendingAuthenticationQuery(account, with: equivalent))
        let fields: [WritableKeyPath<MSALNativeAuthMFAAccountRecord, String>] = [
            \.tenantId, \.replicationScope, \.routingHint, \.countryCode, \.activatedToken, \.dosPreventer
        ]
        for field in fields {
            var distinct = account
            distinct[keyPath: field] += "-different"
            XCTAssertFalse(client.canSharePendingAuthenticationQuery(account, with: distinct))
        }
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
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
                .serviceFailure(operation: "PhoneAppAuthentication", code: "Expired")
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
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
            let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(request.httpBody))
            let fields = try xml.child("request").child("phoneAppCheckForAuthenticationRequest")
            XCTAssertEqual(try fields.value("deviceToken"), token)
            XCTAssertEqual(try fields.value("previousDeviceToken"), "global-previous")
        }
        XCTAssertEqual(storage.state.snapshot.stored.accounts, [account, equivalent, distinct])
    }

    func testLegacyPendingDiscovery_whenClassifyingErrors_shouldOnlySuppressExactDetailsExpiry() throws {
        let client = MSALNativeAuthSASLegacyClient()
        XCTAssertTrue(client.shouldSuppressPendingAuthenticationError(
            Failure.serviceFailure(operation: "PhoneAppAuthentication", code: "Expired")
        ))
        let errors: [Error] = [
            Failure.serviceFailure(operation: "CheckForAuthentication", code: "Expired"),
            Failure.serviceFailure(operation: "PhoneAppAuthentication", code: "Rejected"),
            Failure.invalidResponse, Failure.unknownAccount, Failure.transportFailure,
            Failure.completedSession, Failure.unsupportedPolicy, CancellationError()
        ]
        for error in errors {
            XCTAssertFalse(client.shouldSuppressPendingAuthenticationError(error))
        }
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
        let response = legacyNumberMatchingFixture(resultElements: "<validationResult>6</validationResult>")
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
        XCTAssertTrue(repeated.first === session)
        XCTAssertTrue(requests.snapshot.isEmpty)
        let decision = try await manager.respond(authSession: session, action: .approve(number: "42"))

        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(requests.snapshot.count, 1)
        let request = try XCTUnwrap(requests.snapshot.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppPinValidation")
        XCTAssertEqual(request.url?.absoluteString, "https://sas.microsoft.com/pad")
        let body = try MSALNativeAuthMFAXml.parse(XCTUnwrap(request.httpBody))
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
        <returnLocationData>no</returnLocationData><isSilent>no</isSilent>
        <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><tenantId>\(account.tenantId)</tenantId>
        <azureObjectId>\(account.objectId)</azureObjectId><replicationScope>scope</replicationScope>
        </phoneAppInfo></phoneAppAuthenticationResponse></response></pfpMessage>
        """.utf8)
        for payload in [incomplete, unmatched] {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
            ("returnLocationData", "true", .unsupportedPolicy), ("isAppLockRequired", "unknown", .unsupportedPolicy),
            ("userCredentialPolicy", "not-json", .unsupportedPolicy), ("userObjectId", "not-a-hash", .invalidResponse),
            ("url", "https://untrusted.example/pad", .untrustedEndpoint)
        ]
        for (key, value, expected) in invalidFields {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
        let parsed = try XCTUnwrap(MSALNativeAuthMFANotification.parse(payload, validateEndpoint: client.notificationEndpoint))
        guard case .authentication(let guid, let endpoint, let fields) = parsed else {
            throw Failure.unexpectedNotification
        }
        return try client.authenticationChallenge(from: fields, guid: guid, token: token, accounts: accounts, endpoint: endpoint)
    }

    func testLegacyNumberMatching_whenRecognizedResult_shouldReturnDecisionWithOneRequest() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        for (code, expected) in [("6", MSALNativeAuthMFADecision.approved), ("7", .denied)] {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let response = legacyNumberMatchingFixture(resultElements: "<validationResult>\(code)</validationResult>")
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
            let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(request.httpBody))
            let operation = try xml.child("request").child("phoneAppPinValidationRequest")
            XCTAssertEqual(try xml.child("request").children.count, 1)
            XCTAssertEqual(try operation.value("authenticate"), "yes")
            XCTAssertEqual(try operation.value("selectedEntropyNumber"), "42")
            XCTAssertEqual(try operation.value("completedInteractively"), "yes")
            XCTAssertEqual(try operation.value("isAppLockUsed"), "no")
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
            (legacyNumberMatchingFixture(resultElements: "<validationResult>5</validationResult>"), .completedSession),
            (legacyNumberMatchingFixture(resultElements: "<validationResult>8</validationResult>"),
             .serviceFailure(operation: "PhoneAppPinValidation", code: "8")),
            (legacyNumberMatchingFixture(resultElements: "<validationResult>06</validationResult>"),
             .serviceFailure(operation: "PhoneAppPinValidation", code: "06")),
            (legacyNumberMatchingFixture(resultElements: "<validationResult>wrong</validationResult>"), .invalidResponse),
            (legacyNumberMatchingFixture(resultElements: "<validationResult></validationResult>"), .invalidResponse),
            (legacyNumberMatchingFixture(resultElements: "<validationResult>12345678901</validationResult>"), .invalidResponse),
            (legacyNumberMatchingFixture(resultElements: ""), .invalidResponse),
            (legacyNumberMatchingFixture(
                resultElements: "<validationResult>6</validationResult><validationResult>7</validationResult>"
            ), .invalidResponse),
            (legacyNumberMatchingFixture(resultElements: "<validationResult>7</validationResult>", disposition: "failure"),
             .serviceFailure(operation: "PhoneAppPinValidation", code: "Rejected")),
            (legacyNumberMatchingFixture(
                resultElements: "<validationResult>7</validationResult>", responseName: "phoneAppAuthenticationResultResponse"
            ), .invalidResponse),
            (Data("<pfpMessage>".utf8), .invalidResponse)
        ]
        for (response, expected) in fixtures {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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

    func testLegacyNumberMatching_whenTransportOrCancellationFails_shouldPropagateWithoutFallback() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge(requiresNumberMatching: true)
        let failures: [Error] = [Failure.transportFailure, CancellationError()]
        for failure in failures {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
                requests.withValue { $0.append(request) }
                throw failure
            })
            do {
                let decision = try await client.submitNumberMatchingResponse(
                    challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint
                )
                XCTFail("Expected an error, received \(decision)")
            } catch {
                if failure is CancellationError {
                    XCTAssertTrue(error is CancellationError)
                } else {
                    XCTAssertEqual(error as? Failure, .transportFailure)
                }
            }
            XCTAssertEqual(requests.snapshot.count, 1)
            XCTAssertEqual(requests.snapshot.first?.value(forHTTPHeaderField: "x-ms-mac-action"), "PhoneAppPinValidation")
        }
    }

    private func legacyNumberMatchingFixture(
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
        let account = try legacyValidationAccount()
        let scenarios: [String?] = [nil, ""]
        let markers: [String?] = [nil, "", "V1", "unknown", "V2", "v2", "v2 "]
        for scenario in scenarios {
            for marker in markers {
                var payload = try legacyValidationPayload()
                payload["validationScenario"] = scenario
                payload["deviceTokenChangeVersion"] = marker
                let notification = try legacyValidation(payload)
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
        for (scenario, expected) in [
            ("qRrEgIsTrAtIoN", MSALNativeAuthSASValidationScenario.enrollment),
            ("dEvIcEtOkEnChAnGeV2", .tokenChange)
        ] {
            for marker in ["V1", "V2"] {
                var payload = try legacyValidationPayload()
                payload["validationScenario"] = scenario
                payload["deviceTokenChangeVersion"] = marker
                XCTAssertEqual(try legacyValidation(payload).scenario, expected)
            }
        }
        for scenario in ["DeviceTokenChange", "DeviceTokenChangeV1", "SignIn", "unknown"] {
            var payload = try legacyValidationPayload()
            payload["validationScenario"] = scenario
            payload["deviceTokenChangeVersion"] = "V2"
            XCTAssertThrowsError(try legacyValidation(payload)) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
    }

    func testValidationNotification_whenTenantUUIDCasingDiffers_shouldStillRequireSameTenantAndCounter() throws {
        let account = try legacyValidationAccount()
        var payload = try legacyValidationPayload()
        payload["tenantId"] = account.tenantId.uppercased()
        XCTAssertNoThrow(try legacyValidation(payload).validateTokenChange(for: account))

        payload["oathCounter"] = "invalid"
        XCTAssertThrowsError(try legacyValidation(payload).validateTokenChange(for: account)) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
        payload["oathCounter"] = "7"
        payload["tenantId"] = "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"
        XCTAssertThrowsError(try legacyValidation(payload).validateTokenChange(for: account)) {
            XCTAssertEqual($0 as? Failure, .unexpectedNotification)
        }
    }

    func testLegacyNotification_whenRoutingPresent_shouldRequireExactCapturedTuple() throws {
        var account = try legacyValidationAccount()
        account.replicationScope = "scope"
        account.routingHint = "route"
        account.countryCode = "US"
        var payload = try legacyValidationPayload()
        payload["replicationScope"] = account.replicationScope
        payload["routingHint"] = account.routingHint
        payload["countryCode"] = account.countryCode

        let notification = try legacyValidation(["data": payload])
        XCTAssertEqual(notification.replicationScope, account.replicationScope)
        XCTAssertEqual(notification.routingHint, account.routingHint)
        XCTAssertEqual(notification.countryCode, account.countryCode)
        XCTAssertNoThrow(try notification.validateTokenChange(for: account))

        for key in ["replicationScope", "routingHint", "countryCode"] {
            let exact = try XCTUnwrap(payload[key] as? String)
            let changedCase = key == "countryCode" ? exact.lowercased() : exact.uppercased()
            let values: [String?] = [nil, "", "other", changedCase]
            for value in values {
                var mismatched = payload
                mismatched[key] = value
                let rejected = try legacyValidation(mismatched)
                XCTAssertThrowsError(try rejected.validateTokenChange(for: account)) {
                    XCTAssertEqual($0 as? Failure, .unexpectedNotification)
                }
            }
        }
    }

    func testLegacyNotification_whenCapturedRoutingEmpty_shouldAcceptOnlyOmittedOrEmptyRouting() throws {
        let account = try legacyValidationAccount()
        let payload = try legacyValidationPayload()
        XCTAssertNoThrow(try legacyValidation(payload).validateTokenChange(for: account))
        for key in ["replicationScope", "routingHint", "countryCode"] {
            var empty = payload
            empty[key] = ""
            XCTAssertNoThrow(try legacyValidation(empty).validateTokenChange(for: account))
            empty[key] = "unexpected"
            let rejected = try legacyValidation(empty)
            XCTAssertThrowsError(try rejected.validateTokenChange(for: account)) {
                XCTAssertEqual($0 as? Failure, .unexpectedNotification)
            }
        }
    }

    func testLegacyNotification_whenTokenChangeMetadataInvalid_shouldRejectValidation() throws {
        let account = try legacyValidationAccount()
        let invalidFields: [(String, String?)] = [
            ("tenantId", nil), ("tenantId", "different-tenant"),
            ("oathCounter", nil), ("oathCounter", "invalid"), ("oathCounter", "-1"),
            ("validationScenario", "QrRegistration")
        ]
        for (key, value) in invalidFields {
            var payload = try legacyValidationPayload()
            payload[key] = value
            let notification = try legacyValidation(payload)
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
        let client = MSALNativeAuthSASLegacyClient()
        let parsed = try XCTUnwrap(MSALNativeAuthMFANotification.parse(payload, validateEndpoint: client.notificationEndpoint))
        guard case .validation(let notification) = parsed else {
            throw Failure.unexpectedNotification
        }
        return notification
    }

    func testLegacyValidationXML_whenGroupKeyPresentAbsentOrEmpty_shouldPreserveServerValue() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        for (element, expected) in [("<groupKey>server-group</groupKey>", "server-group"), ("", ""), ("<groupKey/>", "")] {
            let response = legacyValidationXMLFixture(groupElement: element)
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in response })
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
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in response })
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
            let xml = try MSALNativeAuthMFAXml.parse(Data("""
            <activationInfo><Username>user@example.test</Username><OathTokenSecretKey>test-secret</OathTokenSecretKey>
            <ConfirmationCode>confirmation</ConfirmationCode><TenantId>tenant</TenantId><AzureObjectId>object</AzureObjectId>
            \(routing)</activationInfo>
            """.utf8))
            let result = try MSALNativeAuthSASActivationResult(xml: xml)
            XCTAssertEqual(result.username, "user@example.test")
            XCTAssertEqual(result.secret, "test-secret")
            XCTAssertEqual(result.confirmationCode, "confirmation")
            XCTAssertEqual(result.tenantId, "tenant")
            XCTAssertEqual(result.objectId, "object")
            let hasRouting = routing.contains(">scope<")
            XCTAssertEqual(result.replicationScope, hasRouting ? "scope" : nil)
            XCTAssertEqual(result.routingHint, hasRouting ? "hint" : nil)
            XCTAssertEqual(result.countryCode, hasRouting ? "US" : nil)
        }
    }

    func testLegacyActivationXML_whenRequiredFieldMissingOrEmpty_shouldRejectResponse() throws {
        let fields = ["Username", "OathTokenSecretKey", "ConfirmationCode", "TenantId", "AzureObjectId"]
        for missing in fields {
            for omit in [false, true] {
                let children = fields.compactMap { field -> MSALNativeAuthMFAXml? in
                    if field == missing && omit { return nil }
                    return MSALNativeAuthMFAXml(name: field, text: field == missing ? "" : "value")
                }
                let xml = MSALNativeAuthMFAXml(name: "activationInfo", children: children)
                XCTAssertThrowsError(try MSALNativeAuthSASActivationResult(xml: xml)) {
                    XCTAssertEqual($0 as? Failure, .invalidResponse)
                }
            }
        }
    }

    // swiftlint:disable:next function_body_length
    func testLegacyEnrollment_whenGroupKeyMissingOrEmpty_shouldPersistAndAllowPendingDiscovery() async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let activation = MSALNativeAuthMFARegistrationParameters(activationCode: "test-activation", activationURL: endpoint.absoluteString)
        let activationXML = try MSALNativeAuthMFAXml.parse(Data("""
        <activationInfo><Username>\(account.username)</Username><OathTokenSecretKey>\(account.secret)</OathTokenSecretKey>
        <ConfirmationCode>confirmation</ConfirmationCode><TenantId>\(account.tenantId)</TenantId>
        <AzureObjectId>\(account.objectId)</AzureObjectId></activationInfo>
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
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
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
            _ = try await sut.registerAuthMethod(registrationParameters: activation)
            let stored = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
            XCTAssertEqual(stored.groupKey, "")
            XCTAssertEqual(stored.username, account.username)
            XCTAssertEqual(stored.name, "Server account")
            XCTAssertEqual(stored.dosPreventer, "server-dos")
            let pending = try await client.checkForAuthentication(account: stored, previousToken: nil, endpoint: endpoint)
            XCTAssertEqual(pending?.groupKey, stored.groupKey)
            XCTAssertEqual(pending?.registrationId, stored.phoneAppDetailId)
            XCTAssertEqual(pending?.username, stored.username)
            XCTAssertEqual(requests.snapshot.map { $0.value(forHTTPHeaderField: "x-ms-mac-action") },
                           ["PhoneAppValidateDeviceToken", "PhoneAppCheckForAuthentication"])
            let request = try XCTUnwrap(requests.snapshot.last)
            let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(request.httpBody))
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
        duplicateCompletion: Bool = false
    ) throws -> MSALNativeAuthMFAHttpCompletionMock {
        var account = try XCTUnwrap(self.account)
        account.endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        self.account = account
        self.endpoint = account.endpoint
        let storage = try XCTUnwrap(self.storage)
        storage.state.withValue { $0.stored.accounts = [account] }
        let transport = MSALNativeAuthMFAHttpCompletionMock(
            statusCode: statusCode, cancellationOrder: cancellationOrder, duplicateCompletion: duplicateCompletion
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

    func testEnhancedPush_whenComplete_shouldReuseSessionAndRespondWithoutFetchingDetails() async throws {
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

        let first = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let session = try XCTUnwrap(first.first)
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
        let decision = try await sut.respond(authSession: session, action: .approve(number: "42"))

        XCTAssertTrue(duplicate.first === session)
        XCTAssertEqual(decision, .approved)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .notificationEndpoint, .enhancedAuthentication(guid, token, endpoint), .notificationEndpoint, .pin(guid, "42", serverContext)
        ])
    }

    func testEnhancedPush_whenIncomplete_shouldFetchDetails() async throws {
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let challenge = try makeChallenge()
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
            $0.enhancedChallenge = .success(nil)
            $0.authentications = [.success(challenge)]
        }
        let sut = try makeManager()

        let sessions = try await sut.handlePushNotification(payload: sas.notificationPayload())

        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sas.state.snapshot.calls, [
            .notificationEndpoint, .enhancedAuthentication(guid, token, endpoint), .authentication(guid, token, nil, nil, endpoint)
        ])
    }

    func testEnhancedPush_whenExpiredAtOrBeforeNow_shouldNotFetchOrPersist() async throws {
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

            let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            XCTAssertTrue((error as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
            XCTAssertEqual(sas.state.snapshot.calls, [.notificationEndpoint, .enhancedAuthentication(guid, token, endpoint)])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        }
    }

    func testEnhancedPush_whenCachedSessionExpires_shouldRejectReuseAndDecisionWithoutSending() async throws {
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

        let duplicate = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let decision = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }

        XCTAssertTrue((duplicate as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertTrue((decision as? MSALNativeAuthMFAError)?.isInvalidChallenge == true)
        XCTAssertEqual(sas.state.snapshot.calls, [.notificationEndpoint, .enhancedAuthentication(guid, token, endpoint), .notificationEndpoint])
    }

    func testEnhancedPush_whenPolicyOrIdentityRejected_shouldNotDowngradeToFetch() async throws {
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

            let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }

            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, expected)
            XCTAssertEqual(sas.state.snapshot.calls, [.notificationEndpoint, .enhancedAuthentication(guid, token, endpoint)])
            XCTAssertTrue(storage.state.snapshot.saveAttempts.isEmpty)
        }
    }

    func testEnhancedPush_whenFetchRacesPush_shouldRejectConflictingPolicyAndPreserveIssuedContext() async throws {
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

        let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertTrue(duplicate.first === nestedSession.snapshot)
        XCTAssertFalse(try XCTUnwrap(duplicate.first).requiresNumberMatching)
    }

    func testEnhancedPush_whenManagerRecreated_shouldReprojectRatherThanReuseOldObject() async throws {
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
        let second = try await secondManager.handlePushNotification(payload: sas.notificationPayload())

        let error = await captureMFAOperationError { try await secondManager.respond(authSession: oldSession, action: .deny) }

        XCTAssertFalse(second.first === oldSession)
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual(sas.state.snapshot.calls.filter {
            if case .enhancedAuthentication = $0 { return true }
            return false
        }.count, 2)
    }

    func testEnhancedPush_whenRegistrationReplaced_shouldDiscardPreviouslyIssuedSession() async throws {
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
        _ = try await sut.registerAuthMethod(registrationParameters: parameters)

        let error = await captureMFAOperationError { try await sut.respond(authSession: oldSession, action: .deny) }
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint, fields: ["expiration": "200"]))
        }
        let replacement = try await sut.handlePushNotification(payload: sas.notificationPayload())

        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertFalse(replacement.first === oldSession)
        XCTAssertFalse(sas.state.snapshot.calls.contains { if case .decision = $0 { return true }; return false })
    }

    private struct AppLockVerifier: MSALNativeAuthMFAAppLockVerifying {
        let verify: @Sendable (MSALNativeAuthMFAAuthSession) async throws -> Void

        func verifyAppLock(for session: MSALNativeAuthMFAAuthSession) async throws {
            try await verify(session)
        }
    }

    func testAppLock_whenLocalOrServerRequired_shouldVerifyExactSessionAndSubmitBoundEvidence() async throws {
        let sas = try XCTUnwrap(self.sas)
        for serverRequired in [false, true] {
            for numberMatching in [false, true] {
                let sut = try makeManager()
                let session = try await issueAppLockSession(sut, required: serverRequired, numberMatching: numberMatching)
                let verified = MSALNativeAuthMFAMockState<[MSALNativeAuthMFAAuthSession]>([])
                sas.state.withValue {
                    $0.appLockEvidence = []
                    $0.decision = .success(())
                    $0.pin = .success(.approved)
                }
                let configuration = MSALNativeAuthMFAAppLockConfiguration(
                    requiresAppLock: !serverRequired,
                    verifier: AppLockVerifier { issued in verified.withValue { $0.append(issued) } }
                )

                let result = try await sut.respond(authSession: session, action: .approve(number: "42"), appLock: configuration)

                XCTAssertEqual(result, .approved)
                XCTAssertEqual(session.requiresAppLock, serverRequired)
                XCTAssertEqual(verified.snapshot.count, 1)
                XCTAssertTrue(verified.snapshot.first === session)
                XCTAssertEqual(sas.state.snapshot.appLockEvidence, [.verified(guid: session.guid, registrationId: session.registrationId)])
            }
        }
    }

    func testAppLock_whenVerifierMissingOrFails_shouldNotSubmitOrCompleteAndAllowExplicitDenial() async throws {
        let sas = try XCTUnwrap(self.sas)
        for serverRequired in [false, true] {
            for missing in [false, true] {
                let sut = try makeManager()
                let session = try await issueAppLockSession(sut, required: serverRequired)
                sas.state.withValue {
                    $0.calls = []
                    $0.appLockEvidence = []
                    $0.decision = .success(())
                }
                let verifier: (any MSALNativeAuthMFAAppLockVerifying)? = missing ? nil : AppLockVerifier { _ in
                    throw NSError(domain: "private-verifier-data", code: 1)
                }
                let configuration = MSALNativeAuthMFAAppLockConfiguration(requiresAppLock: !serverRequired, verifier: verifier)
                let error = await captureMFAOperationError {
                    try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
                }
                XCTAssertEqual(
                    (error as? MSALNativeAuthMFAError)?.reason,
                    missing ? .appLockVerificationRequired : .appLockVerificationFailed
                )
                XCTAssertFalse((error as? MSALNativeAuthMFAError)?.errorDescription?.contains("private-verifier-data") == true)
                XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
                let denied = try await sut.respond(authSession: session, action: .deny, appLock: configuration)
                XCTAssertEqual(denied, .denied)
                XCTAssertEqual(sas.state.snapshot.appLockEvidence, [.notUsed])
            }
        }
    }

    func testAppLock_whenNotRequired_shouldSkipSuppliedVerifierAndReportNotUsed() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let session = try await issueSession(sut, guid: guid)
        sas.state.withValue { $0.decision = .success(()) }
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in
            XCTFail("An optional verifier must not prompt without a requirement")
            throw Failure.appLockVerificationFailed
        })
        let result = try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        XCTAssertEqual(result, .approved)
        XCTAssertEqual(sas.state.snapshot.appLockEvidence, [.notUsed])
    }

    func testAppLock_whenVerifierReenters_shouldReserveSessionBeforeAwaitingHost() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let session = try await issueAppLockSession(sut, required: true)
        let nestedError = MSALNativeAuthMFAMockState<Error?>(nil)
        sas.state.withValue { $0.decision = .success(()) }
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { issued in
            let error = await captureMFAOperationError { try await sut.respond(authSession: issued, action: .deny) }
            nestedError.withValue { $0 = error }
            XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
        })
        let result = try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        XCTAssertEqual(result, .approved)
        XCTAssertEqual((nestedError.snapshot as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual(sas.state.snapshot.appLockEvidence.count, 1)
    }

    func testAppLock_whenSessionExpiresDuringVerification_shouldNotSubmit() async throws {
        let sas = try XCTUnwrap(self.sas)
        let clock = MSALNativeAuthMFAMockState(Date(timeIntervalSince1970: 99))
        let sut = try makeManager(now: { clock.snapshot })
        let session = try await issueAppLockSession(sut, required: true, expiresAt: Date(timeIntervalSince1970: 100))
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in
            clock.withValue { $0 = Date(timeIntervalSince1970: 100) }
        })
        let error = await captureMFAOperationError {
            try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
    }

    func testAppLock_whenCancelledDuringVerification_shouldNotSubmitOrCompleteSession() async throws {
        let sas = try XCTUnwrap(self.sas)
        for throwsCancellation in [false, true] {
            let sut = try makeManager()
            let session = try await issueAppLockSession(sut, required: true)
            sas.state.withValue {
                $0.appLockEvidence = []
                $0.decision = .success(())
            }
            let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in
                if throwsCancellation { throw CancellationError() }
                withUnsafeCurrentTask { $0?.cancel() }
            })
            let task = Task {
                try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
            }
            let error = await captureMFAOperationError { try await task.value }
            XCTAssertTrue(error is CancellationError)
            XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
            let result = try await sut.respond(authSession: session, action: .deny)
            XCTAssertEqual(result, .denied)
        }
    }

    func testAppLock_whenValidatedResponseWinsCancellation_shouldCompleteSession() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let session = try await issueAppLockSession(sut, required: true)
        sas.state.withValue {
            $0.decision = .success(())
            $0.onDecision = { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in })
        let task = Task {
            try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        }
        let result = try await task.value
        XCTAssertEqual(result, .approved)
        let error = await captureMFAOperationError { try await sut.respond(authSession: session, action: .deny) }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual(sas.state.snapshot.appLockEvidence.count, 1)
    }

    func testAppLock_whenGateDisabled_shouldRejectServerPolicyAndLocalVerificationWithoutPrompting() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager(appLockEnabled: false)
        do {
            _ = try await issueAppLockSession(sut, required: true)
            XCTFail("Required server policy must fail closed")
        } catch {
            XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unsupportedPolicy)
        }
        let session = try await issueSession(sut, guid: guid)
        let configuration = MSALNativeAuthMFAAppLockConfiguration(
            requiresAppLock: true, verifier: AppLockVerifier { _ in XCTFail("Gate disabled") }
        )
        let error = await captureMFAOperationError {
            try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .unsupportedPolicy)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
    }

    func testAppLock_whenRegistrationReplacedDuringVerification_shouldNotSubmitOldSession() async throws {
        let sas = try XCTUnwrap(self.sas)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let parameters = MSALNativeAuthMFARegistrationParameters(activationCode: "unit-test-activation", activationURL: endpoint.absoluteString)
        let guid = self.guid
        let sut = try makeManager()
        let session = try await issueAppLockSession(sut, required: true)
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
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in
            _ = try await sut.registerAuthMethod(registrationParameters: parameters)
        })
        let error = await captureMFAOperationError {
            try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
    }

    func testAppLock_whenReplacementIssuedDuringVerification_shouldPreserveReservationAndReplacement() async throws {
        let sas = try XCTUnwrap(self.sas)
        let graph = try XCTUnwrap(self.graph)
        let provider = try XCTUnwrap(self.provider)
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let parameters = graph.state.snapshot.parameters
        provider.state.withValue {
            $0.result = .success(MSALTokenProviderResult(
                accessToken: "unit-test-access-token", expiresOn: Date(timeIntervalSince1970: 4_000_000_000),
                scopes: parameters.scopes, tenantId: account.tenantId, objectId: account.objectId,
                authorityURL: parameters.authorityURL, authenticationScheme: "Bearer"
            ))
        }
        let sut = try makeManager()
        let session = try await issueAppLockSession(sut, required: true)
        var replacementChallenge = try makeChallenge()
        replacementChallenge.requiresAppLock = true
        let replacementChallengeSnapshot = replacementChallenge
        let replacementParameters = try configureReplacementEnrollment(sut, account: account)
        let replacement = MSALNativeAuthMFAMockState<MSALNativeAuthMFAAuthSession?>(nil)
        let nestedRespondError = MSALNativeAuthMFAMockState<Error?>(nil)
        let nestedDeleteError = MSALNativeAuthMFAMockState<Error?>(nil)
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in
            _ = try await sut.registerAuthMethod(
                registrationParameters: replacementParameters
            )
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
                $0.authentications = [.success(replacementChallengeSnapshot)]
            }
            let reissued = try XCTUnwrap(try await sut.handlePushNotification(payload: sas.notificationPayload()).first)
            replacement.withValue { $0 = reissued }
            let respondError = await captureMFAOperationError {
                try await sut.respond(authSession: reissued, action: .deny)
            }
            nestedRespondError.withValue { $0 = respondError }
            let deleteError = await captureMFAOperationError {
                try await sut.deleteAuthMethod(registrationId: account.phoneAppDetailId, tokenProvider: provider)
            }
            nestedDeleteError.withValue { $0 = deleteError }
        })

        let oldError = await captureMFAOperationError {
            try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        }
        XCTAssertEqual((oldError as? MSALNativeAuthMFAError)?.reason, .invalidSession)
        XCTAssertEqual((nestedRespondError.snapshot as? MSALNativeAuthMFAError)?.reason, .completedSession)
        XCTAssertEqual((nestedDeleteError.snapshot as? MSALNativeAuthMFAError)?.reason, .operationInProgress)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)

        let reissued = try XCTUnwrap(replacement.snapshot)
        XCTAssertTrue(reissued !== session)
        sas.state.withValue { $0.decision = .success(()) }
        let approved = try await sut.respond(
            authSession: reissued, action: .approve(number: nil),
            appLock: MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in })
        )
        XCTAssertEqual(approved, .approved)
        XCTAssertEqual(sas.state.snapshot.appLockEvidence, [.verified(guid: reissued.guid, registrationId: reissued.registrationId)])
    }

    func testAppLock_whenNumberInvalid_shouldNotPromptOrSubmit() async throws {
        let sas = try XCTUnwrap(self.sas)
        let sut = try makeManager()
        let session = try await issueAppLockSession(sut, required: true, numberMatching: true)
        let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { _ in XCTFail("Invalid input") })
        let error = await captureMFAOperationError {
            try await sut.respond(authSession: session, action: .approve(number: nil), appLock: configuration)
        }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidNumber)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
    }

    func testAppLock_whenFetchRacesStrongerPushPolicy_shouldRejectConflictWithoutReplacingSession() async throws {
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        let guid = self.guid
        let fetched = try makeChallenge()
        var enhanced = try makeChallenge()
        enhanced.requiresAppLock = true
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
        let error = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
        XCTAssertEqual((error as? MSALNativeAuthMFAError)?.reason, .invalidResponse)
        XCTAssertTrue(try XCTUnwrap(nestedSession.snapshot).requiresAppLock)
        XCTAssertTrue(sas.state.snapshot.appLockEvidence.isEmpty)
    }

    func testLegacyAppLock_whenDetailsRequiredOptionalOrMalformed_shouldProjectPolicyWithoutWeakeningOtherRequirements() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        for gate in [false, true] {
            for value in ["yes", "no", "unknown", ""] {
                let appLockElement = value.isEmpty ? "" : "<isAppLockRequired>\(value)</isAppLockRequired>"
                let response = Data("""
                <pfpMessage><response><status disposition="success"/><phoneAppAuthenticationResponse>
                <guid>\(guid)</guid><dosPreventer>server-dos</dosPreventer>
                <phoneAppInfo mode="standard"><firstEntropyChallenge></firstEntropyChallenge>
                <returnLocationData>no</returnLocationData><isSilent>no</isSilent>\(appLockElement)
                <phoneAppDetailId>\(account.phoneAppDetailId)</phoneAppDetailId><tenantId>\(account.tenantId)</tenantId>
                <azureObjectId>\(account.objectId)</azureObjectId><replicationScope>scope</replicationScope>
                </phoneAppInfo></phoneAppAuthenticationResponse></response></pfpMessage>
                """.utf8)
                let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { _ in response }, appLockEnabled: gate)
                let result = try await client.fetchAuthenticationChallenge(
                    guid: guid, token: token, account: account, counter: nil, endpoint: endpoint
                )
                XCTAssertEqual(result.requiresAppLock, value == "yes")
                XCTAssertEqual(result.policySupported, value.isEmpty || value == "no" || (value == "yes" && gate))
            }
        }
    }

    func testLegacyAppLock_whenEnhancedRequired_shouldVerifyAndSerializeTruthfulEvidence() async throws {
        let account = try XCTUnwrap(self.account)
        var payload = try legacyEnhancedPayload()
        payload["isAppLockRequired"] = "true"
        let disabled = MSALNativeAuthSASLegacyClient(appLockEnabled: false)
        XCTAssertThrowsError(try legacyEnhancedChallenge(client: disabled, payload: payload, accounts: [account])) {
            XCTAssertEqual($0 as? Failure, .unsupportedPolicy)
        }
        for approve in [false, true] {
            let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
            let response = legacyNumberMatchingFixture(
                resultElements: approve ? "<validationResult>6</validationResult>" : "<authenticationResultResult>1</authenticationResultResult>",
                responseName: approve ? "phoneAppPinValidationResponse" : "phoneAppAuthenticationResultResponse"
            )
            let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
                requests.withValue { $0.append(request) }
                return response
            })
            let storage = MSALNativeAuthMFAStorageMock(MSALNativeAuthMFAStoredState(accounts: [account], activatedToken: token))
            let manager = MSALNativeAuthMFAManager(
                sasClient: client, storage: storage, now: { Date(timeIntervalSince1970: 2_000_000_000) }
            )
            let sessions = try await manager.handlePushNotification(payload: payload)
            let session = try XCTUnwrap(sessions.first)
            XCTAssertTrue(session.requiresAppLock)
            let configuration = MSALNativeAuthMFAAppLockConfiguration(verifier: AppLockVerifier { issued in
                XCTAssertTrue(approve, "Denial must not invoke the verifier")
                XCTAssertTrue(issued === session)
            })
            let result = try await manager.respond(
                authSession: session, action: approve ? .approve(number: "42") : .deny, appLock: configuration
            )
            XCTAssertEqual(result, approve ? .approved : .denied)
            XCTAssertEqual(requests.snapshot.count, 1)
            let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(requests.snapshot.first?.httpBody))
            let operation = try xml.child("request").child(approve ? "phoneAppPinValidationRequest" : "phoneAppAuthenticationResultRequest")
            XCTAssertEqual(try operation.value("isAppLockUsed"), approve ? "yes" : "no")
            if approve {
                XCTAssertEqual(try operation.value("authenticate"), "yes")
                XCTAssertEqual(try operation.value("selectedEntropyNumber"), "42")
            } else {
                XCTAssertEqual(try operation.value("authenticationResult"), "2")
            }
        }
    }

    func testLegacyAppLock_whenOrdinaryApprovalVerified_shouldSerializeYesWithoutNumberMatching() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        var challenge = try makeChallenge()
        challenge.requiresAppLock = true
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let response = legacyNumberMatchingFixture(
            resultElements: "<authenticationResultResult>1</authenticationResultResult>",
            responseName: "phoneAppAuthenticationResultResponse"
        )
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
            requests.withValue { $0.append(request) }
            return response
        })
        try await client.authenticationResult(
            challenge: challenge, token: token, account: account, approved: true, endpoint: endpoint,
            appLockEvidence: .verified(guid: challenge.guid, registrationId: challenge.registrationId)
        )
        XCTAssertEqual(requests.snapshot.count, 1)
        let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(requests.snapshot.first?.httpBody))
        let operation = try xml.child("request").child("phoneAppAuthenticationResultRequest")
        XCTAssertEqual(try operation.value("isAppLockUsed"), "yes")
        XCTAssertEqual(try operation.value("authenticationResult"), "1")
        XCTAssertNil(try operation.optionalValue("selectedEntropyNumber"))
    }

    func testLegacyAppLock_whenEvidenceMissingMismatchedOrAttachedToDenial_shouldRejectBeforeDispatch() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        var challenge = try makeChallenge()
        challenge.requiresAppLock = true
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
            requests.withValue { $0.append(request) }
            throw Failure.transportFailure
        })
        let cases: [(MSALNativeAuthMFAAppLockEvidence, Bool, Failure)] = [
            (.notUsed, true, .appLockVerificationRequired),
            (.verified(guid: "another-session", registrationId: challenge.registrationId), true, .invalidSession),
            (.verified(guid: challenge.guid, registrationId: "another-registration"), true, .invalidSession),
            (.verified(guid: challenge.guid, registrationId: challenge.registrationId), false, .invalidSession)
        ]
        for (evidence, approved, expected) in cases {
            do {
                try await client.authenticationResult(
                    challenge: challenge, token: token, account: account, approved: approved, endpoint: endpoint,
                    appLockEvidence: evidence
                )
                XCTFail("Invalid evidence must not dispatch")
            } catch {
                XCTAssertEqual(error as? Failure, expected)
            }
            if approved {
                do {
                    _ = try await client.submitNumberMatchingResponse(
                        challenge: challenge, token: token, account: account, number: "42", endpoint: endpoint,
                        appLockEvidence: evidence
                    )
                    XCTFail("Invalid evidence must not dispatch")
                } catch {
                    XCTAssertEqual(error as? Failure, expected)
                }
            }
        }
        XCTAssertTrue(requests.snapshot.isEmpty)
    }

    func testLegacyAppLock_whenGateDisabled_shouldOmitEvidenceAndRejectVerifiedApproval() async throws {
        let account = try XCTUnwrap(self.account)
        let endpoint = try XCTUnwrap(URL(string: "https://sas.microsoft.com/pad"))
        let challenge = try makeChallenge()
        let requests = MSALNativeAuthMFAMockState<[URLRequest]>([])
        let response = legacyNumberMatchingFixture(
            resultElements: "<authenticationResultResult>1</authenticationResultResult>",
            responseName: "phoneAppAuthenticationResultResponse"
        )
        let client = MSALNativeAuthSASLegacyClient(sendPhoneAppRequest: { request in
            requests.withValue { $0.append(request) }
            return response
        }, appLockEnabled: false)
        try await client.authenticationResult(
            challenge: challenge, token: token, account: account, approved: true, endpoint: endpoint
        )
        let xml = try MSALNativeAuthMFAXml.parse(XCTUnwrap(requests.snapshot.first?.httpBody))
        let operation = try xml.child("request").child("phoneAppAuthenticationResultRequest")
        XCTAssertNil(try operation.optionalValue("isAppLockUsed"))
        do {
            try await client.authenticationResult(
                challenge: challenge, token: token, account: account, approved: true, endpoint: endpoint,
                appLockEvidence: .verified(guid: challenge.guid, registrationId: challenge.registrationId)
            )
            XCTFail("Disabled App Lock must not submit verified approval")
        } catch {
            XCTAssertEqual(error as? Failure, .unsupportedPolicy)
        }
        XCTAssertEqual(requests.snapshot.count, 1)
    }

    private func issueAppLockSession(
        _ manager: MSALNativeAuthMFAManager,
        required: Bool,
        numberMatching: Bool = false,
        expiresAt: Date? = nil
    ) async throws -> MSALNativeAuthMFAAuthSession {
        let sas = try XCTUnwrap(self.sas)
        let endpoint = try XCTUnwrap(self.endpoint)
        var challenge = try makeChallenge(requiresNumberMatching: numberMatching)
        challenge.requiresAppLock = required
        challenge.expiresAt = expiresAt
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let sessions = try await manager.handlePushNotification(payload: sas.notificationPayload())
        return try XCTUnwrap(sessions.first)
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

            let error = await captureMFAOperationError { try await sut.pullPendingNotifications() }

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
            XCTAssertNotNil(retainedPast)
            XCTAssertNotNil(retainedBoundary)
            XCTAssertNotNil(retainedFuture)
            XCTAssertNotNil(retainedUnknown)
            let savesBeforeCleanup = storage.state.snapshot.saveAttempts.count

            clock.withValue { $0 = Date(timeIntervalSince1970: 100) }
            sas.state.withValue {
                $0.calls = []
                $0.notification = .success(nil)
                $0.discoveries = [.success(nil)]
            }
            let result: [MSALNativeAuthMFAAuthSession]
            if cleanupViaPolling {
                result = try await sut.pullPendingNotifications()
                XCTAssertEqual(sas.state.snapshot.calls, [.discover(account.phoneAppDetailId, nil, endpoint)])
            } else {
                result = try await sut.handlePushNotification(payload: sas.notificationPayload())
                XCTAssertTrue(sas.state.snapshot.calls.isEmpty)
            }

            XCTAssertTrue(result.isEmpty)
            XCTAssertNil(retainedPast)
            XCTAssertNil(retainedBoundary)
            XCTAssertNotNil(retainedFuture)
            XCTAssertNotNil(retainedUnknown)
            XCTAssertEqual(storage.state.snapshot.saveAttempts.count, savesBeforeCleanup)
            sas.state.withValue { $0.notification = .success(.authentication(guid: guid, endpoint: endpoint)) }
            let duplicate = try await sut.handlePushNotification(payload: sas.notificationPayload())
            XCTAssertTrue(duplicate.first === retainedUnknown)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)

            var refreshed = past
            refreshed.expiresAt = Date(timeIntervalSince1970: 200)
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: pastId, endpoint: endpoint))
                $0.authentications = [.success(refreshed)]
            }
            let fetchedAgain = try await sut.handlePushNotification(payload: sas.notificationPayload())
            XCTAssertEqual(fetchedAgain.first?.guid, pastId)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)
        }
    }

    func testRegisterAuthMethod_whenReplacementSaveFails_shouldInvalidateIssuedSessionAndRejectOldAccountLookups() async throws {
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
        var issued = try await sut.handlePushNotification(payload: sas.notificationPayload()).first
        weak var retainedSession = issued
        issued = nil
        XCTAssertNotNil(retainedSession)
        let originalAccount = try XCTUnwrap(storage.state.snapshot.stored.accounts.first)
        let replacementParameters = try configureReplacementEnrollment(sut, account: account)
        storage.state.withValue { $0.saveError = Failure.storageFailure(status: -1) }

        let enrollmentError = await captureMFAOperationError {
            try await sut.registerAuthMethod(registrationParameters: replacementParameters)
        }

        XCTAssertEqual((enrollmentError as? MSALNativeAuthMFAError)?.reason, .storageFailure(status: -1))
        XCTAssertNil(retainedSession)
        XCTAssertEqual(storage.state.snapshot.stored.accounts, [originalAccount])
        XCTAssertEqual(storage.state.snapshot.saveAttempts.last?.accounts.first?.secret, "replacement-secret")
        let registrations = try await sut.registeredAuthMethods()
        XCTAssertTrue(registrations.isEmpty)

        for lookupId in [guid, "44444444-2222-3333-4444-555555555555"] {
            let staleChallenge = try makeChallenge(guid: lookupId)
            sas.state.withValue {
                $0.notification = .success(.authentication(guid: lookupId, endpoint: endpoint))
                $0.authentications = [.success(staleChallenge)]
            }
            let lookupError = await captureMFAOperationError { try await sut.handlePushNotification(payload: sas.notificationPayload()) }
            XCTAssertEqual((lookupError as? MSALNativeAuthMFAError)?.reason, .unknownAccount)
            XCTAssertTrue(sas.state.snapshot.authentications.isEmpty)
        }
        sas.state.withValue { $0.calls = [] }
        let pending = try await sut.pullPendingNotifications()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertTrue(sas.state.snapshot.calls.isEmpty)

        storage.state.withValue { $0.saveError = nil }
        let retryParameters = try configureReplacementEnrollment(sut, account: account)
        let replacement = try await sut.registerAuthMethod(
            registrationParameters: retryParameters
        )
        XCTAssertEqual(replacement.registrationId, account.phoneAppDetailId)
        sas.state.withValue {
            $0.notification = .success(.authentication(guid: guid, endpoint: endpoint))
            $0.authentications = [.success(challenge)]
        }
        let recovered = try await sut.handlePushNotification(payload: sas.notificationPayload())
        XCTAssertEqual(recovered.first?.registrationId, account.phoneAppDetailId)
        XCTAssertEqual(storage.state.snapshot.stored.accounts.first?.secret, "replacement-secret")
    }

    private func assertPollingRejectsReplacement(duringFirstResolution: Bool) async throws {
        let sas = try XCTUnwrap(self.sas)
        let storage = try XCTUnwrap(self.storage)
        let account = try XCTUnwrap(self.account)
        var second = account
        second.phoneAppDetailId = "registration-two"
        let replacedAccount = second
        let suspendedId = duringFirstResolution ? account.phoneAppDetailId : replacedAccount.phoneAppDetailId
        defer {
            sas.state.withValue {
                $0.onResolveEndpoint = nil
                $0.onActivate = nil
            }
        }

        for shareQueries in [false, true] {
            storage.state.withValue { $0.stored.accounts = [account, replacedAccount] }
            let sut = try makeManager()
            let replacementParameters = try configureReplacementEnrollment(sut, account: replacedAccount)
            sas.state.withValue {
                $0.calls = []
                $0.resolvedAccounts = []
                $0.pendingQueryAccounts = []
                $0.sharePendingQueries = shareQueries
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
        appLockEnabled: Bool = true,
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
            graphRequestFactory: { try graph.request(account: $0) },
            appLockEnabled: appLockEnabled,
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
